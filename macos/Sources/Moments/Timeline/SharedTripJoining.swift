import Foundation
import MomentsCore
import SwiftData

/// The trips the other person shared with this Mac, and this person's own
/// photos of the same days.
///
/// A received trip holds the other person's photos (they arrive from iCloud
/// with the "shared" source) and is not one this Mac shares out. Each photo
/// stays its owner's: edits here move only this person's photos, and only
/// the owner deletes the trip. The sync layer (`SyncCoordinator`) puts back
/// anything else; these rules keep the app from offering it at all.
///
/// Which of her photos belong in which received trip is
/// `SharedTripJoinPlanner`'s call. Photos both of them have join too: the
/// app's stacks show near-identical shots as one, on both Macs.
enum SharedTripJoining {
    /// The photos turned down per received trip, as JSON. A library
    /// decision, like the trip locks.
    static let declinedKey = "moments.trip.joinDeclined"
    static let planner = SharedTripJoinPlanner()

    /// A photo that came from the other person's Mac.
    static func isOthers(_ item: MediaItem) -> Bool {
        item.sourceRaw == SyncModelCoding.sharedSourceRaw
    }

    static func photo(_ item: MediaItem) -> JoinPhoto? {
        guard let date = item.effectiveCaptureDate else { return nil }
        var location: GeoPoint?
        if let latitude = item.latitude, let longitude = item.longitude {
            location = GeoPoint(latitude: latitude, longitude: longitude)
        }
        return JoinPhoto(
            id: item.id,
            captureDate: date,
            dayKey: TripEdits.dayKey(item),
            location: location,
            tripID: item.trip?.id ?? item.tripID,
            pixelWidth: item.width,
            pixelHeight: item.height,
            isVideo: item.kind == .video,
            duration: item.duration,
            perceptualHash: item.perceptualHash,
            fileChecksum: item.originalContentHash
        )
    }

    /// The trips holding the other person's photos that this Mac does not
    /// share out, found from the photos in one pass.
    static func receivedTripIDs(items: [MediaItem], trips: [Trip], sharedOut: Set<String>) -> Set<String> {
        var holding = Set<String>()
        for item in items where isOthers(item) {
            if let tripID = item.trip?.id ?? item.tripID { holding.insert(tripID) }
        }
        guard !holding.isEmpty else { return [] }
        let known = Set(trips.map(\.id))
        return holding.intersection(known).subtracting(sharedOut)
    }

    /// Neither deleted nor an old screenshot: a photo that may be shown,
    /// and so shared.
    static func isLive(_ item: MediaItem) -> Bool {
        item.deletedAt == nil && !item.isScreenshot
    }

    /// Her photos this far before or after his are looked at; the planner
    /// decides by day, so this only has to be wide enough for any time zone.
    static let candidateMargin: TimeInterval = 2 * 86_400

    /// What the planner needs: each received trip with the other person's
    /// photos in it, and this person's own photos around those days, with
    /// every photo of each of her trips they are in. `items` are the live
    /// photos without screenshots. Her photos already in a received trip are
    /// in neither: they say nothing about where he was, and are not offered
    /// again.
    static func inputs(items: [MediaItem], trips: [Trip], received: Set<String>) -> (shared: [SharedTripPhotos], mine: [JoinPhoto]) {
        let tripByID = Dictionary(trips.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shared: [SharedTripPhotos] = []
        var windows: [(start: Date, end: Date)] = []
        for id in received.sorted() {
            guard let trip = tripByID[id] else { continue }
            let his = trip.items.filter { isOthers($0) && isLive($0) }.compactMap(photo)
            shared.append(SharedTripPhotos(tripID: id, photos: his))
            let dates = his.map(\.captureDate)
            if let first = dates.min(), let last = dates.max() {
                windows.append((first.addingTimeInterval(-candidateMargin), last.addingTimeInterval(candidateMargin)))
            }
        }
        guard !windows.isEmpty else { return (shared, []) }
        let spans = merged(windows)

        var mine: [JoinPhoto] = []
        var taken = Set<String>()
        var herTrips = Set<String>()
        for item in items {
            // One date read for most photos: the rest are far from his days.
            guard let date = item.effectiveCaptureDate, isInside(date, spans), !isOthers(item) else { continue }
            let tripID = item.trip?.id ?? item.tripID
            if let tripID, received.contains(tripID) { continue }
            guard let photo = photo(item) else { continue }
            mine.append(photo)
            taken.insert(item.id)
            if let tripID { herTrips.insert(tripID) }
        }
        // A trip of hers counts whole, or it looks smaller than it is.
        for id in herTrips.sorted() {
            guard let trip = tripByID[id] else { continue }
            for item in trip.items where !taken.contains(item.id) && !isOthers(item) && isLive(item) {
                guard let photo = photo(item) else { continue }
                mine.append(photo)
                taken.insert(item.id)
            }
        }
        return (shared, mine)
    }

    /// Overlapping windows joined, oldest first.
    static func merged(_ windows: [(start: Date, end: Date)]) -> [(start: Date, end: Date)] {
        var result: [(start: Date, end: Date)] = []
        for window in windows.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, window.start < last.end {
                if last.end < window.end { result[result.count - 1].end = window.end }
            } else {
                result.append(window)
            }
        }
        return result
    }

    static func isInside(_ date: Date, _ spans: [(start: Date, end: Date)]) -> Bool {
        // The last span starting before the date.
        var low = 0
        var high = spans.count
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].start < date { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return false }
        return date < spans[low - 1].end
    }

    /// The received trips, and her photos that belong in each, by trip id.
    struct Found: Equatable, Sendable {
        var received: Set<String> = []
        var offers: [String: JoinSuggestion] = [:]
    }

    /// Works out `Found` entirely off the main actor, in a context of its
    /// own: the library is read from what is saved, so the page never
    /// stalls on it, however many photos there are. Nil when the caller's
    /// task is cancelled meanwhile.
    static func find(in container: ModelContainer, sharedOut: Set<String>, declined: [String: Set<String>]) async -> Found? {
        let planner = Self.planner
        let work = Task.detached(priority: .utility) { () -> Found? in
            let context = ModelContext(container)
            let live = #Predicate<MediaItem> { $0.deletedAt == nil && $0.isScreenshot == false }
            guard let items = try? context.fetch(FetchDescriptor<MediaItem>(predicate: live)),
                  let trips = try? context.fetch(FetchDescriptor<Trip>()),
                  !Task.isCancelled else { return nil }
            let received = receivedTripIDs(items: items, trips: trips, sharedOut: sharedOut)
            guard !received.isEmpty else { return Found() }
            let gathered = inputs(items: items, trips: trips, received: received)
            guard !Task.isCancelled else { return nil }
            let suggestions = planner.suggestions(shared: gathered.shared, mine: gathered.mine, declined: declined)
            guard !Task.isCancelled else { return nil }
            let offers = Dictionary(suggestions.map { ($0.tripID, $0) }, uniquingKeysWith: { first, _ in first })
            return Found(received: received, offers: offers)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    // MARK: Turned down

    static func declined(defaults: any DecisionStore = TripAssignmentLocks.store) -> [String: Set<String>] {
        guard let text = defaults.string(forKey: declinedKey),
              let value = try? JSONDecoder().decode([String: [String]].self, from: Data(text.utf8)) else { return [:] }
        return value.mapValues { Set($0) }
    }

    /// These photos are not offered for this trip again; photos imported
    /// later are.
    static func decline(_ suggestion: JoinSuggestion, defaults: any DecisionStore = TripAssignmentLocks.store) {
        decline(suggestion.photoIDs, for: suggestion.tripID, defaults: defaults)
    }

    static func decline(_ photoIDs: [String], for tripID: String, defaults: any DecisionStore = TripAssignmentLocks.store) {
        guard !photoIDs.isEmpty else { return }
        var all = declined(defaults: defaults)
        all[tripID, default: []].formUnion(photoIDs)
        guard let data = try? JSONEncoder().encode(all.mapValues { $0.sorted() }) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: declinedKey)
    }

    // MARK: Changes

    /// The offered photos join the received trip. A trip of hers left with
    /// nothing else merges into it, its name gone and its words with the
    /// received trip; her other photos are added one by one. The received
    /// trip's dates and name stay the other person's. Returns how many
    /// joined.
    @MainActor
    @discardableResult
    static func join(_ suggestion: JoinSuggestion, into trip: Trip, session: TripEdits.Session) -> Int {
        let offered = Set(suggestion.photoIDs)
        // Only photos that are still hers, live and not yet in the trip.
        let joining = Set(session.allItems.filter { (item: MediaItem) -> Bool in
            offered.contains(item.id) && !isOthers(item) && isLive(item) && (item.trip?.id ?? item.tripID) != trip.id
        }.map(\.id))
        let emptied = Set(suggestion.emptiedTripIDs)
        for other in session.allTrips where emptied.contains(other.id) && other.id != trip.id {
            // A photo added to her trip since the offer keeps it.
            let staying = other.items.contains { isLive($0) && !joining.contains($0.id) }
            guard !staying else { continue }
            merge(other, into: trip, session: session)
        }
        let rest = suggestion.photoIDs.filter { joining.contains($0) && session.undo.items[$0] == nil }
        TripEdits.add(rest, to: trip, session: session, keepsTarget: true)
        return joining.filter { session.undo.items[$0] != nil }.count
    }

    /// Her trip merges into the received trip. Her deleted photos and old
    /// screenshots in it go to no trip first: they are never shared.
    @MainActor
    static func merge(_ other: Trip, into trip: Trip, session: TripEdits.Session) {
        let hidden = other.items.filter { !isLive($0) && !isOthers($0) }
        if !hidden.isEmpty {
            for item in hidden { session.move(item, to: nil) }
            // Saved, so the merge below sees her trip without them.
            session.save()
        }
        TripEdits.merge(other, into: trip, session: session, keepsTarget: true)
    }

    /// Her photos leave the received trip and become a trip of her own
    /// again; the other person's stay. They are not offered for it again.
    /// Returns the new trip.
    @MainActor
    @discardableResult
    static func takeOutOwnPhotos(from trip: Trip, session: TripEdits.Session, defaults: any DecisionStore = TripAssignmentLocks.store) -> Trip? {
        let own = trip.items.filter { !isOthers($0) }
        guard !own.isEmpty else { return nil }
        let made = TripEdits.takeOut(own, from: trip, session: session)
        decline(own.map(\.id), for: trip.id, defaults: defaults)
        return made
    }

    /// One day of her photos leaves the received trip; the other person's
    /// photos and the trip's dates stay. They are not offered for it again.
    @MainActor
    static func removeDay(_ key: String, from trip: Trip, session: TripEdits.Session, defaults: any DecisionStore = TripAssignmentLocks.store) {
        let leaving = trip.items.filter { TripEdits.dayKey($0) == key && !isOthers($0) }.map(\.id)
        TripEdits.removeDay(key, from: trip, session: session, keepsTarget: true)
        decline(leaving.filter { session.undo.items[$0] != nil }, for: trip.id, defaults: defaults)
    }

    /// The days of the trip that hold this person's own photos, and the last
    /// day holding the other person's.
    @MainActor
    static func days(of trip: Trip) -> (own: Set<String>, othersLast: String?) {
        var own = Set<String>()
        var othersLast: String?
        for item in trip.items {
            guard let key = TripEdits.dayKey(item) else { continue }
            if isOthers(item) {
                if othersLast.map({ $0 < key }) ?? true { othersLast = key }
            } else {
                own.insert(key)
            }
        }
        return (own, othersLast)
    }
}

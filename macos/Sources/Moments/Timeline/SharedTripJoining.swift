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
    @MainActor
    static func receivedTripIDs(items: [MediaItem], trips: [Trip], sharedOut: Set<String>) -> Set<String> {
        var holding = Set<String>()
        for item in items where isOthers(item) {
            if let tripID = item.trip?.id ?? item.tripID { holding.insert(tripID) }
        }
        guard !holding.isEmpty else { return [] }
        let known = Set(trips.map(\.id))
        return holding.intersection(known).subtracting(sharedOut)
    }

    /// What the planner needs, gathered on the main actor: each received
    /// trip with its photos, and this person's own photos. `items` are the
    /// live photos without screenshots.
    @MainActor
    static func inputs(items: [MediaItem], received: Set<String>) -> (shared: [SharedTripPhotos], mine: [JoinPhoto]) {
        var byTrip: [String: [JoinPhoto]] = [:]
        var mine: [JoinPhoto] = []
        for item in items {
            guard let photo = photo(item) else { continue }
            if let tripID = photo.tripID, received.contains(tripID) {
                byTrip[tripID, default: []].append(photo)
            } else if !isOthers(item) {
                mine.append(photo)
            }
        }
        let shared = received.sorted().map { SharedTripPhotos(tripID: $0, photos: byTrip[$0] ?? []) }
        return (shared, mine)
    }

    /// Her photos that belong in each received trip, by trip id. The rules
    /// run off the main actor.
    @MainActor
    static func offers(items: [MediaItem], received: Set<String>, defaults: any DecisionStore = TripAssignmentLocks.store) async -> [String: JoinSuggestion] {
        guard !received.isEmpty else { return [:] }
        let inputs = inputs(items: items, received: received)
        let declined = declined(defaults: defaults)
        let planner = Self.planner
        let suggestions = await Task.detached(priority: .utility) {
            planner.suggestions(shared: inputs.shared, mine: inputs.mine, declined: declined)
        }.value
        return Dictionary(suggestions.map { ($0.tripID, $0) }, uniquingKeysWith: { first, _ in first })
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
        var all = declined(defaults: defaults)
        all[suggestion.tripID, default: []].formUnion(suggestion.photoIDs)
        guard let data = try? JSONEncoder().encode(all.mapValues { $0.sorted() }) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: declinedKey)
    }

    // MARK: Changes

    /// Her photos join the received trip. A trip of hers that joins whole
    /// merges into it, its name gone and its words with the received trip;
    /// her other photos are added one by one. Returns how many joined.
    @MainActor
    @discardableResult
    static func join(_ suggestion: JoinSuggestion, into trip: Trip, session: TripEdits.Session) -> Int {
        let emptied = Set(suggestion.emptiedTripIDs)
        for other in session.allTrips where emptied.contains(other.id) && other.id != trip.id {
            TripEdits.merge(other, into: trip, session: session)
        }
        let rest = suggestion.photoIDs.filter { session.undo.items[$0] == nil }
        TripEdits.add(rest, to: trip, session: session)
        return session.undo.items.count
    }

    /// Her photos leave the received trip and become a trip of her own
    /// again; the other person's stay. Returns the new trip.
    @MainActor
    @discardableResult
    static func takeOutOwnPhotos(from trip: Trip, session: TripEdits.Session) -> Trip? {
        let own = trip.items.filter { !isOthers($0) }
        guard !own.isEmpty else { return nil }
        return TripEdits.takeOut(own, from: trip, session: session)
    }
}

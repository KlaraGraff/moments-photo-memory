import Foundation
import MomentsCore
import SwiftData

/// Regroups a library imported before trips meant time away from the usual
/// places (`TripSegmenter`): imports then put every photo in a trip, so daily
/// life became hundreds of small chapters. Runs once per rules version
/// (`TripSegmenter.rulesVersion`), not once per Mac, so a later rule change
/// reaches a library grouped by older rules.
///
/// Only photos still in a trip the import suggested and nobody touched are
/// grouped again. A trip that was renamed, confirmed, edited, merged, split,
/// given a cover or a trip memory keeps its photos; photos placed by hand
/// (`TripAssignmentLocks`) never move; and a photo in no trip was taken out
/// by hand (imports used to put every photo in one), so it stays out. The
/// partner's photos are theirs to group: they never move, and a trip that
/// holds one is kept whole, so a regroup on one Mac never sends a change to
/// the other person's trips. An old trip that keeps most of its photos keeps
/// its id, and empty old trips go away. It runs on the main context before importing can start, so it
/// never races an import or an edit.
enum TripRegrouping {
    static let versionKey = "moments.trip.groupingVersion"
    static let currentVersion = TripSegmenter.rulesVersion

    struct Outcome: Equatable {
        var trips = 0
        var removed = 0
        var leftTrips = 0
    }

    /// Regroups once per rules version; later calls with the same version do nothing.
    @MainActor
    @discardableResult
    static func runOnce(context: ModelContext, defaults: any DecisionStore = TripAssignmentLocks.store) throws -> Outcome? {
        guard defaults.integer(forKey: versionKey) < currentVersion else { return nil }
        let covered = Set(TripCoverChoice.decode(defaults.string(forKey: TripCoverChoice.defaultsKey) ?? "").keys)
        let outcome = try regroup(context: context, locked: TripAssignmentLocks.lockedIDs(defaults: defaults), covered: covered)
        defaults.set(currentVersion, forKey: versionKey)
        return outcome
    }

    /// A person did something with the trip: named, confirmed, merged or
    /// split it, wrote about it, chose its cover or placed a photo in it.
    /// Imports and the chapter judge never change such a trip.
    static func isTouched(_ trip: Trip, remembered: Set<String>, covered: Set<String>, locked: Set<String>) -> Bool {
        // Every hand edit sets `updatedBy`; imports never do.
        trip.overrideName != nil || !trip.isSuggestion || trip.updatedBy != nil
            || trip.mergeOverrideID != nil || trip.splitOverrideDayKeys != nil
            || remembered.contains(trip.id) || covered.contains(trip.id)
            || trip.items.contains { locked.contains($0.id) }
    }

    /// A photo this Mac's person added; the partner's photos arrive through
    /// sharing with their own account.
    static func isMine(_ item: MediaItem) -> Bool {
        (item.ownerAccountID ?? MomentsAccount.localID) == MomentsAccount.localID
    }

    /// The trips with a memory written about them.
    @MainActor
    static func rememberedTripIDs(context: ModelContext) -> Set<String> {
        let tripScope = NoteMemoryScope.trip.rawValue
        let memories = (try? context.fetch(FetchDescriptor<CollectionMemory>(predicate: #Predicate { $0.scopeRaw == tripScope }))) ?? []
        return Set(memories.map(\.scopeKey))
    }

    static func regroup(
        context: ModelContext,
        locked: Set<String>,
        covered: Set<String> = [],
        configuration: ImportConfiguration = ImportConfiguration(),
        calendar: Calendar = .current
    ) throws -> Outcome {
        let items = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { $0.deletedAt == nil }))
        let trips = try context.fetch(FetchDescriptor<Trip>())
        let tripScope = NoteMemoryScope.trip.rawValue
        let remembered = Set(try context.fetch(FetchDescriptor<CollectionMemory>(
            predicate: #Predicate { $0.scopeRaw == tripScope }
        )).map(\.scopeKey))
        // A partner's photo can point at its trip by id alone, when it
        // synced before the trip did.
        let partnerTripIDs: Set<String> = Set(items.compactMap { (item: MediaItem) -> String? in
            isMine(item) ? nil : (item.trip?.id ?? item.tripID)
        })
        let kept: Set<String> = Set(trips.filter { (trip: Trip) -> Bool in
            isTouched(trip, remembered: remembered, covered: covered, locked: locked)
                || partnerTripIDs.contains(trip.id)
                || trip.items.contains { (item: MediaItem) -> Bool in !isMine(item) }
        }.map(\.id))

        let tripIDs = Set(trips.map(\.id))
        let undated = ImportCaptureDateSource.fileDateFallback.rawValue
        let free = items.filter { item in
            guard isMine(item), !locked.contains(item.id), item.effectiveCaptureDate != nil,
                  item.captureDateSourceRaw != undated else { return false }
            guard let tripID = item.trip?.id ?? item.tripID else { return false }
            return !kept.contains(tripID) && tripIDs.contains(tripID)
        }
        guard !free.isEmpty else {
            // Nothing moves, but a trip left without photos still goes away.
            var outcome = Outcome()
            outcome.removed = removeTripsWithoutPhotos(trips, remembered: remembered, covered: covered, locked: locked, partnerTripIDs: partnerTripIDs, context: context)
            try context.save()
            return outcome
        }
        let freeIDs = Set(free.map(\.id))

        var segmenter = TripSegmenter()
        segmenter.maximumTimeGap = configuration.maximumTimeGap
        segmenter.maximumTripDistanceMeters = configuration.maximumTripDistanceMeters
        segmenter.fixedUsualPlace = configuration.homeCoordinate
        (configuration.knownPlaces ?? KnownPlaceStore.book()).apply(to: &segmenter)
        let stops = free.map { item in
            PhotoStop(id: item.id, date: item.effectiveCaptureDate ?? .distantPast, coordinate: coordinate(of: item))
        }
        let library = ImportOrganizer.libraryStops(items.filter { !freeIDs.contains($0.id) })
        let result = segmenter.segment(stops, context: library)

        let byID = Dictionary(free.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let oldTripIDs = Dictionary(free.compactMap { item in (item.trip?.id ?? item.tripID).map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let replaceable = Dictionary(trips.filter { !kept.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var reused = Set<String>()
        var outcome = Outcome()

        for (index, ids) in result.trips.enumerated() {
            let members = ids.compactMap { byID[$0] }
            guard !members.isEmpty else { continue }
            // The old trip holding most of these photos carries on.
            let counts = Dictionary(ids.compactMap { oldTripIDs[$0] }.filter { replaceable[$0] != nil && !reused.contains($0) }.map { ($0, 1) }, uniquingKeysWith: +)
            let previous = counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
                .flatMap { replaceable[$0.key] }
            let dates = members.compactMap(\.effectiveCaptureDate)
            let trip: Trip
            if let previous {
                trip = previous
                reused.insert(previous.id)
            } else {
                trip = Trip(id: stableID(ids), name: "", suggestionStatusRaw: "suggestion")
                context.insert(trip)
            }
            trip.startDate = dates.min()
            trip.endDate = dates.max()
            for item in members where item.trip?.id != trip.id {
                item.trip = trip
                item.tripID = trip.id
                item.updatedAt = .now
            }
            trip.name = name(for: members, start: trip.startDate, index: index + 1, calendar: calendar)
            trip.updatedAt = .now
            outcome.trips += 1
        }
        for id in result.atUsualPlaceIDs {
            guard let item = byID[id], item.trip != nil || item.tripID != nil else { continue }
            item.trip = nil
            item.tripID = nil
            item.updatedAt = .now
            outcome.leftTrips += 1
        }
        // Saved before the deletes, so they cannot take photos along.
        try context.save()
        var replaced = Set<String>()
        for trip in replaceable.values where !reused.contains(trip.id) {
            replaced.insert(trip.id)
            // What is left is in Recently Deleted or dated by file only.
            let left = trip.items
            if left.allSatisfy({ $0.deletedAt != nil }) {
                for item in left {
                    item.trip = nil
                    item.tripID = nil
                }
                context.delete(trip)
                outcome.removed += 1
            } else {
                let dates = left.filter { $0.deletedAt == nil }.compactMap(\.effectiveCaptureDate)
                trip.startDate = dates.min()
                trip.endDate = dates.max()
            }
        }
        // A trip nothing is left in goes, whatever its status says.
        let remaining = trips.filter { !replaced.contains($0.id) && !reused.contains($0.id) }
        outcome.removed += removeTripsWithoutPhotos(remaining, remembered: remembered, covered: covered, locked: locked, partnerTripIDs: partnerTripIDs, context: context)
        try context.save()
        return outcome
    }

    /// Deletes a trip only when no person touched it and it has no photo left
    /// outside Recently Deleted. Only trips with no hand edits are removed:
    /// status `nil`, `""` or `"suggestion"`, `updatedBy == nil`,
    /// `confirmedAt == nil`, no `overrideName`, no trip memory, no cover and no
    /// locked photo. A trip a person made or confirmed stays even when it is
    /// empty, and its Recently Deleted photos keep pointing at it, so Recover
    /// puts them back in their trips. The sweep only clears leftovers no person
    /// touched: empty suggestions and trips left by an old import. When such a
    /// leftover goes, its Recently Deleted photos lose the trip first.
    private static func removeTripsWithoutPhotos(
        _ trips: [Trip],
        remembered: Set<String>,
        covered: Set<String>,
        locked: Set<String>,
        partnerTripIDs: Set<String>,
        context: ModelContext
    ) -> Int {
        var removed = 0
        for trip in trips where !trip.isDeleted {
            let status: String? = trip.suggestionStatusRaw
            let untouchedStatus: Bool = status == nil || status == "" || status == "suggestion"
            let hasLockedPhoto: Bool = trip.items.contains { (item: MediaItem) -> Bool in locked.contains(item.id) }
            let hasPartnerPhoto: Bool = partnerTripIDs.contains(trip.id)
                || trip.items.contains { (item: MediaItem) -> Bool in !isMine(item) }
            let onlyDeletedPhotos: Bool = trip.items.allSatisfy { (item: MediaItem) -> Bool in item.deletedAt != nil }
            guard untouchedStatus,
                  trip.updatedBy == nil,
                  trip.confirmedAt == nil,
                  trip.overrideName == nil,
                  !remembered.contains(trip.id),
                  !covered.contains(trip.id),
                  !hasLockedPhoto,
                  !hasPartnerPhoto,
                  onlyDeletedPhotos else { continue }
            for item in trip.items {
                item.trip = nil
                item.tripID = nil
            }
            context.delete(trip)
            removed += 1
        }
        return removed
    }

    /// Place and month for up to three named cities. A longer trip, or one
    /// whose cities are not named yet, gets the month alone, which
    /// `TripNameBackfill` turns into place and month later.
    private static func name(for members: [MediaItem], start: Date?, index: Int, calendar: Calendar) -> String {
        let cities = TripNameBackfill.orderedCities(of: members).map(\.name)
        let place = Set(cities).count <= 3 ? cities : []
        return TripNaming.name(cities: place, countries: [], start: start, index: index, calendar: calendar)
    }

    private static func coordinate(of item: MediaItem) -> GeoPoint? {
        guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    private static func stableID(_ ids: [String]) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in ("trip\u{0}" + ids.sorted().joined(separator: "\u{0}")).utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "trip-\(String(hash, radix: 16))"
    }
}

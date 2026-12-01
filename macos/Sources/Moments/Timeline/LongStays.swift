import Foundation
import MomentsCore

/// A trip made while living somewhere else for a while, listed on the
/// long stay's card and between its days.
struct LongStayOuting: Identifiable, Sendable {
    let id: String
    let name: String
    let startDate: Date?
    let endDate: Date?
    let photoCount: Int
}

/// A long stay away from home (`TripSegmenter.Stay`) as a chapter of its
/// own: an exchange term or a work posting that ended with coming back.
/// It has no stored trip; it is found again whenever the photos change.
struct LongStayChapter: Identifiable, Sendable {
    /// `stay.` and the stay's key (`LongStayLayout.key(of:)`).
    let id: String
    /// The stay's own photos (those in no trip), built like a chapter.
    let trip: TimelineTrip
    /// The city most of its photos were taken in.
    let placeName: String
    /// The trips made from it, newest first.
    let outings: [LongStayOuting]
    let weeks: [LongStayLayout.Week]
    /// Photographed on most days with many photos a day: it may have been
    /// one long trip, so the card asks once.
    let looksLikeTravel: Bool
    let firstDate: Date
    let lastDate: Date

    static let idPrefix = "stay."

    static func isStay(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// "Berlin · 4 months": the place, and how long the stay lasted.
    static func name(place: String, first: Date, last: Date, calendar: Calendar) -> String {
        let months: Int = LongStayLayout.months(from: first, to: last, calendar: calendar)
        return "\(place) · \(String(localized: "\(months) months"))"
    }
}

/// Finds the long stays in this Mac's own photos and lays them out as
/// chapters.
enum LongStayFinder {
    /// The stays last found, under the photos and places they were found with.
    @MainActor private static var lastFound: (key: Int, stays: [TripSegmenter.Stay])?

    @MainActor
    static func key(revision: Int, book: KnownPlaceBook) -> Int {
        var hasher = Hasher()
        hasher.combine(revision)
        hasher.combine(book.encoded())
        return hasher.finalize()
    }

    /// The stays found for this key before, if any.
    @MainActor
    static func cached(key: Int) -> [TripSegmenter.Stay]? {
        guard let lastFound, lastFound.key == key else { return nil }
        return lastFound.stays
    }

    /// The long stays in the photos taken on this Mac: the other person's
    /// photos tell about their days, not about where this person lived.
    @MainActor
    static func find(items: [MediaItem], key: Int, book: KnownPlaceBook) async -> [TripSegmenter.Stay] {
        if let stays = cached(key: key) { return stays }
        let received: String = SyncModelCoding.sharedSourceRaw
        let own: [MediaItem] = items.filter { (item: MediaItem) -> Bool in item.sourceRaw != received }
        let stops: [PhotoStop] = ImportOrganizer.libraryStops(own)
        var segmenter = TripSegmenter()
        book.apply(to: &segmenter)
        let finder: TripSegmenter = segmenter
        let stays: [TripSegmenter.Stay] = stops.isEmpty ? [] : await Task.detached(priority: .utility) {
            () -> [TripSegmenter.Stay] in
            finder.segment(stops).stays
        }.value
        lastFound = (key: key, stays: stays)
        return stays
    }

    /// The stays as chapters, from the shelf's document. A stay holds the
    /// photos of its days that are still in no trip and were taken near it
    /// (or without a place, on this Mac); the trips within its days are its
    /// outings. A stay whose photos someone put in a trip of their own is
    /// left to that trip.
    nonisolated static func chapters(
        stays: [TripSegmenter.Stay],
        names: [String],
        document: TimelineDocument,
        receivedIDs: Set<String>,
        radiusMeters: Double,
        calendar: Calendar
    ) -> [LongStayChapter] {
        let unsorted: [TimelineItemSnapshot] = document.trips.first { (trip: TimelineTrip) -> Bool in trip.isUnsorted }?.orderedItems ?? []
        let trips: [TimelineTrip] = document.trips.filter { (trip: TimelineTrip) -> Bool in !trip.isUnsorted && trip.itemCount > 0 }
        var inTrips: Set<String> = []
        for trip in trips {
            for item in trip.orderedItems { inTrips.insert(item.id) }
        }
        let builder = TimelineBuilder(calendar: calendar)
        var chapters: [LongStayChapter] = []
        for (index, stay) in stays.enumerated() where LongStayLayout.isShown(stay, tripPhotoIDs: inTrips) {
            let start: Date = calendar.startOfDay(for: stay.firstDate)
            guard let end: Date = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: stay.lastDate)) else { continue }
            let members: [TimelineItemSnapshot] = unsorted.filter { (item: TimelineItemSnapshot) -> Bool in
                guard let date = item.date, !(date < start), date < end else { return false }
                guard let coordinate = item.coordinate else { return !receivedIDs.contains(item.id) }
                return coordinate.distance(to: stay.centre) <= radiusMeters
            }
            guard !members.isEmpty else { continue }
            let id: String = LongStayChapter.idPrefix + LongStayLayout.key(of: stay)
            let place: String = index < names.count ? names[index] : ""
            let name: String = LongStayChapter.name(place: place, first: stay.firstDate, last: stay.lastDate, calendar: calendar)
            let source = TimelineSourceTrip(
                id: id,
                name: name,
                itemIDs: members.map(\.id),
                startDate: stay.firstDate,
                endDate: stay.lastDate
            )
            guard let built = builder.build(items: members, trips: [source]).trips.first(where: { (trip: TimelineTrip) -> Bool in trip.id == id }) else { continue }
            let spans: [(id: String, start: Date, end: Date)] = trips.compactMap { (trip: TimelineTrip) -> (id: String, start: Date, end: Date)? in
                guard let first = trip.startDate ?? trip.orderedItems.compactMap(\.date).min() else { return nil }
                return (id: trip.id, start: first, end: max(first, trip.endDate ?? first))
            }
            let outingIDs: [String] = LongStayLayout.outings(from: stay.firstDate, to: stay.lastDate, among: spans, calendar: calendar)
            let byID: [String: TimelineTrip] = Dictionary(trips.map { (trip: TimelineTrip) -> (String, TimelineTrip) in (trip.id, trip) }, uniquingKeysWith: { (first: TimelineTrip, _: TimelineTrip) -> TimelineTrip in first })
            let outings: [LongStayOuting] = outingIDs.compactMap { (outingID: String) -> LongStayOuting? in
                guard let trip = byID[outingID] else { return nil }
                return LongStayOuting(
                    id: trip.id,
                    name: trip.name,
                    startDate: trip.startDate ?? trip.orderedItems.compactMap(\.date).min(),
                    endDate: trip.endDate,
                    photoCount: trip.itemCount
                )
            }
            .sorted { (left: LongStayOuting, right: LongStayOuting) -> Bool in
                (left.startDate ?? .distantPast) > (right.startDate ?? .distantPast)
            }
            let outingSpans: [(start: Date, end: Date)] = outings.compactMap { (outing: LongStayOuting) -> (start: Date, end: Date)? in
                guard let first = outing.startDate else { return nil }
                return (start: first, end: max(first, outing.endDate ?? first))
            }
            let weeks: [LongStayLayout.Week] = LongStayLayout.weeks(
                photoDates: members.compactMap(\.date),
                outings: outingSpans,
                from: stay.firstDate,
                to: stay.lastDate,
                calendar: calendar
            )
            chapters.append(LongStayChapter(
                id: id,
                trip: built,
                placeName: place,
                outings: outings,
                weeks: weeks,
                looksLikeTravel: stay.looksLikeTravel,
                firstDate: stay.firstDate,
                lastDate: stay.lastDate
            ))
        }
        return chapters
    }
}

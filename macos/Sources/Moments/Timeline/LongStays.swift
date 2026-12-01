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

/// The places visited again and again (`TripSegmenter.Result.frequentPlaces`)
/// as one chapter each: "Frequent place" or the name the person gave it,
/// with each visit (a trip of its own) listed in it.
struct FrequentPlaceChapter: Identifiable, Sendable {
    /// `often.` and the place's rounded centre.
    let id: String
    /// Every visit's photos, built like a chapter.
    let trip: TimelineTrip
    let centre: GeoPoint
    let placeName: String
    /// The visits, newest first.
    let visits: [LongStayOuting]
    /// How far the place is from home, in whole kilometres.
    let distanceKilometres: Int?
    /// The days of all visits together.
    let dayCount: Int
    /// The newest visit's start: where the chapter sits on the shelf.
    let latestDate: Date?

    static let idPrefix = "often."

    static func isFrequentPlace(_ id: String) -> Bool { id.hasPrefix(idPrefix) }
}

/// What the finder reads from this Mac's own photos.
struct PlaceChapterFinds: Sendable {
    var stays: [TripSegmenter.Stay] = []
    /// Per frequent place, the photo ids of its visits.
    var frequentPlaceIDs: [[String]] = []
    var home: GeoPoint?
}

/// Finds the long stays and frequent places in this Mac's own photos and
/// lays them out as chapters.
enum LongStayFinder {
    /// What was last found, under the photos and places it was found with.
    @MainActor private static var lastFound: (key: Int, finds: PlaceChapterFinds)?

    @MainActor
    static func key(revision: Int, book: KnownPlaceBook) -> Int {
        var hasher = Hasher()
        hasher.combine(revision)
        hasher.combine(book.encoded())
        return hasher.finalize()
    }

    /// What was found for this key before, if anything.
    @MainActor
    static func cached(key: Int) -> PlaceChapterFinds? {
        guard let lastFound, lastFound.key == key else { return nil }
        return lastFound.finds
    }

    /// The long stays and frequent places in the photos taken on this Mac:
    /// the other person's photos tell about their days, not about where
    /// this person lived or went.
    @MainActor
    static func find(items: [MediaItem], key: Int, book: KnownPlaceBook) async -> PlaceChapterFinds {
        if let finds = cached(key: key) { return finds }
        let received: String = SyncModelCoding.sharedSourceRaw
        // Read in slices with a yield between them, so a large library never
        // means one long pass on the main actor.
        var stops: [PhotoStop] = []
        var start = 0
        while start < items.count {
            let end: Int = min(items.count, start + PagePrebuildSliceRule.sliceSize)
            let own: [MediaItem] = items[start..<end].filter { (item: MediaItem) -> Bool in item.sourceRaw != received }
            stops += ImportOrganizer.libraryStops(own)
            start = end
            await Task.yield()
            if Task.isCancelled { return PlaceChapterFinds() }
        }
        var segmenter = TripSegmenter()
        book.apply(to: &segmenter)
        let finder: TripSegmenter = segmenter
        var finds = PlaceChapterFinds()
        if !stops.isEmpty {
            finds = await Task.detached(priority: .utility) { () -> PlaceChapterFinds in
                let result: TripSegmenter.Result = finder.segment(stops)
                return PlaceChapterFinds(stays: result.stays, frequentPlaceIDs: result.frequentPlaceIDs, home: result.home)
            }.value
        }
        lastFound = (key: key, finds: finds)
        return finds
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

    /// The frequent places as chapters, from the shelf's document. A visit
    /// is a trip at least half of whose photos are the place's; trips listed
    /// under a long stay, and visits the person made a chapter of their own,
    /// stay out. A place left with fewer than two visits is no chapter.
    nonisolated static func frequentChapters(
        groups: [[String]],
        names: [String],
        home: GeoPoint?,
        document: TimelineDocument,
        leftOut: Set<String>,
        calendar: Calendar
    ) -> [FrequentPlaceChapter] {
        let trips: [TimelineTrip] = document.trips.filter { (trip: TimelineTrip) -> Bool in
            !trip.isUnsorted && trip.itemCount > 0 && !leftOut.contains(trip.id)
        }
        let builder = TimelineBuilder(calendar: calendar)
        var claimed: Set<String> = []
        var chapters: [FrequentPlaceChapter] = []
        for (index, group) in groups.enumerated() {
            let ids: Set<String> = Set(group)
            let visits: [TimelineTrip] = trips.filter { (trip: TimelineTrip) -> Bool in
                guard !claimed.contains(trip.id) else { return false }
                let inside: Int = trip.orderedItems.filter { (item: TimelineItemSnapshot) -> Bool in ids.contains(item.id) }.count
                return 2 * inside >= trip.itemCount
            }
            guard visits.count >= 2 else { continue }
            claimed.formUnion(visits.map(\.id))
            let members: [TimelineItemSnapshot] = visits.flatMap(\.orderedItems)
            let located: [GeoPoint] = members.filter { (item: TimelineItemSnapshot) -> Bool in ids.contains(item.id) }.compactMap(\.coordinate)
            guard let centre: GeoPoint = Self.middle(of: located) else { continue }
            let id: String = FrequentPlaceChapter.idPrefix
                + "\(Int((centre.latitude * 10).rounded())).\(Int((centre.longitude * 10).rounded()))"
            let place: String = index < names.count ? names[index] : ""
            let starts: [Date] = visits.compactMap { (trip: TimelineTrip) -> Date? in trip.startDate ?? trip.orderedItems.compactMap(\.date).min() }
            let ends: [Date] = visits.compactMap(\.endDate)
            let source = TimelineSourceTrip(
                id: id,
                name: place,
                itemIDs: members.map(\.id),
                startDate: starts.min(),
                endDate: ends.max()
            )
            guard let built = builder.build(items: members, trips: [source]).trips.first(where: { (trip: TimelineTrip) -> Bool in trip.id == id }) else { continue }
            let rows: [LongStayOuting] = visits.map { (trip: TimelineTrip) -> LongStayOuting in
                LongStayOuting(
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
            let days: Int = rows.reduce(0) { (sum: Int, visit: LongStayOuting) -> Int in
                guard let start = visit.startDate else { return sum }
                return sum + LongStayLayout.dayCount(from: start, to: max(start, visit.endDate ?? start), calendar: calendar)
            }
            chapters.append(FrequentPlaceChapter(
                id: id,
                trip: built,
                centre: centre,
                placeName: place,
                visits: rows,
                distanceKilometres: home.map { (point: GeoPoint) -> Int in Int((point.distance(to: centre) / 1_000).rounded()) },
                dayCount: days,
                latestDate: starts.max()
            ))
        }
        return chapters
    }

    /// The middle of the points, by the middle latitude and longitude.
    nonisolated static func middle(of points: [GeoPoint]) -> GeoPoint? {
        guard !points.isEmpty else { return nil }
        let latitudes: [Double] = points.map(\.latitude).sorted()
        let longitudes: [Double] = points.map(\.longitude).sorted()
        return GeoPoint(latitude: latitudes[latitudes.count / 2], longitude: longitudes[longitudes.count / 2])
    }
}

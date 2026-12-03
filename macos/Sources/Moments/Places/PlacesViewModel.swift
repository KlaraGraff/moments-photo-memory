import Foundation
import MapKit
import MomentsCore
import QuartzCore

/// Pure data preparation for the Places screen. Keeping clustering and selection
/// decisions here makes them deterministic and testable without rendering a map.
extension MapPhotoFacts {
    /// From the photo's model: the fallback while its record waits to be read.
    init(item: MediaItem) {
        self.init(id: item.id, date: item.effectiveCaptureDate, latitude: item.latitude, longitude: item.longitude)
    }

    /// From the photo's record, which any thread can read.
    init(record: PhotoRecord) {
        self.init(id: record.id, date: record.effectiveCaptureDate, latitude: record.latitude, longitude: record.longitude)
    }
}

struct PlacesViewModel {
    struct SpanThresholds: Equatable, Sendable {
        var city: Double = 2.0
        var area: Double = 0.35

        init(city: Double = 2.0, area: Double = 0.35) {
            self.city = max(area, city)
            self.area = max(0, area)
        }
    }

    struct Snapshot {
        let level: PlaceLevel
        let stops: [PhotoStop]
        let clusters: [PlaceCluster]
        let routeSegments: [RouteSegment]
        let coordinateByID: [String: GeoPoint]
        var twoWayRouteIDs: Set<String> = []

        var isEmpty: Bool { clusters.isEmpty }

        func cluster(containing itemID: String) -> PlaceCluster? {
            clusters.first { $0.stopIDs.contains(itemID) }
        }
    }

    var clusterer: PlaceClusterer
    var thresholds: SpanThresholds

    init(clusterer: PlaceClusterer = PlaceClusterer(), thresholds: SpanThresholds = SpanThresholds()) {
        self.clusterer = clusterer
        self.thresholds = thresholds
    }

    /// MapKit reports a latitude span in degrees. A wide viewport uses city
    /// clusters and overview routes; a close viewport uses spots and local
    /// routes, with an area level between them for a smooth transition.
    func level(for latitudeDelta: Double) -> PlaceLevel {
        guard latitudeDelta.isFinite else { return .spot }
        if latitudeDelta >= thresholds.city { return .city }
        if latitudeDelta >= thresholds.area { return .area }
        return .spot
    }

    /// `manualCoordinates` are the hand-set locations
    /// (`ManualLocationIndex.coordinates`); they win over the camera's.
    /// Library owns the filter result: Places only applies it and never
    /// reconstructs trip, date, or favorite predicates independently.
    func photoStops(from items: [MediaItem], visibleItemIDs: Set<String>?, manualCoordinates: [String: GeoPoint] = [:]) -> [PhotoStop] {
        // Each model is read once; the order is worked out on the values.
        let ordered: [MapPhotoFacts] = MapPhotoStops.ordered(items.map(MapPhotoFacts.init(item:)), visibleIDs: visibleItemIDs)
        return MapPhotoStops.stops(ordered, manualCoordinates: manualCoordinates)
    }

    func snapshot(
        items: [MediaItem],
        visibleItemIDs: Set<String>?,
        latitudeDelta: Double
    ) -> Snapshot {
        snapshot(
            stops: photoStops(from: items, visibleItemIDs: visibleItemIDs),
            latitudeDelta: latitudeDelta
        )
    }

    /// Clusters and routes from stops alone, safe to run off the main thread.
    /// Stops dated `.distantPast` (photos without a date) are clustered but
    /// left out of the routes, as `snapshot(items:…)` does.
    func snapshot(stops: [PhotoStop], latitudeDelta: Double) -> Snapshot {
        let level = level(for: latitudeDelta)
        let clusters = clusterer.clusters(for: stops, level: level)
        // Undated photos are still clustered, but have no place in the route order.
        let routeStops = stops.filter { $0.date != .distantPast }
        let routeSegments: [RouteSegment]
        switch level {
        case .city:
            routeSegments = RouteBuilder(stops: routeStops, clusterer: clusterer).overview(level: .city)
        case .area:
            routeSegments = RouteBuilder(stops: routeStops, clusterer: clusterer).local(level: .area)
        case .spot:
            routeSegments = RouteBuilder(stops: routeStops, clusterer: clusterer).local(level: .spot)
        }
        // Only the city overview is capped: a wide view has thousands of pairs,
        // while a close view keeps every segment and the screen picks the
        // visible ones.
        let routes = MapRoutes(segments: routeSegments, limit: level == .city ? 400 : .max)
        let coordinateByID: [String: GeoPoint] = Dictionary(
            uniqueKeysWithValues: stops.compactMap { stop in
                guard let coordinate = stop.coordinate else { return nil }
                return (stop.id, coordinate)
            }
        )
        return Snapshot(
            level: level,
            stops: stops,
            clusters: clusters,
            routeSegments: routes.segments,
            coordinateByID: coordinateByID,
            twoWayRouteIDs: routes.twoWayIDs
        )
    }

    func selectedCluster(in snapshot: Snapshot, selectedItemIDs: Set<String>, focusedItemID: String?) -> PlaceCluster? {
        if let focusedItemID, let cluster = snapshot.cluster(containing: focusedItemID) {
            return cluster
        }
        return snapshot.clusters.first { cluster in
            !selectedItemIDs.isDisjoint(with: cluster.stopIDs)
        }
    }

    func selectionIDs(for cluster: PlaceCluster) -> Set<String> {
        Set(cluster.stopIDs)
    }

    func coordinate(for item: MediaItem) -> GeoPoint? {
        guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    func initialRegion(for stops: [PhotoStop]) -> MKCoordinateRegion {
        let points = stops.compactMap(\.coordinate)
        guard let centre = GeoPoint.centre(of: points) else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 0, longitude: 0),
                span: MKCoordinateSpan(latitudeDelta: 30, longitudeDelta: 30)
            )
        }
        let latitudes = points.map(\.latitude)
        let longitudes = points.map(\.longitude)
        let south = latitudes.min() ?? centre.latitude
        let north = latitudes.max() ?? centre.latitude
        let west = longitudes.min() ?? centre.longitude
        let east = longitudes.max() ?? centre.longitude
        let latitudeSpan = boundedSpan(north - south)
        let longitudeSpan = boundedSpan(east - west)
        // The middle of the photos' extent, so every photo is in the region
        // the span was sized for. The average leans to where most photos
        // are and cut a lone photo off at the edge. A group across the date
        // line keeps the average, as before.
        let middle = east - west > 180
            ? centre
            : GeoPoint(latitude: (south + north) / 2, longitude: (west + east) / 2)
        return MKCoordinateRegion(
            center: middle.coordinate,
            span: MKCoordinateSpan(latitudeDelta: latitudeSpan, longitudeDelta: longitudeSpan)
        )
    }

    func focusRegion(for coordinate: GeoPoint, latitudeDelta: Double? = nil) -> MKCoordinateRegion {
        let span = max(0.03, min(30, latitudeDelta ?? thresholds.area / 2))
        return MKCoordinateRegion(
            center: coordinate.coordinate,
            span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
        )
    }

    private func boundedSpan(_ rawSpan: Double) -> Double {
        max(0.03, min(170, rawSpan * 1.45))
    }
}

/// Where the map reads its photos from.
@MainActor
enum MapPhotoSource {
    /// What the map reads of every photo, in the store's order (`ids` and
    /// `models` are the store's two parallel lists), or nil when the task
    /// was cancelled meanwhile. When every record is current, they come
    /// from the replica's snapshot, read off the main thread; otherwise each
    /// photo from its record when that is current, else from its model.
    /// Either way each photo is read once, and the order is worked out on
    /// the values, not by reading models in a sort's comparisons.
    static func facts(ids: [String], models: [MediaItem], replica: PhotoReplica) async -> [MapPhotoFacts]? {
        // The probe counts the main thread's part only, not the wait.
        #if DEBUG
        var started: CFTimeInterval = CACurrentMediaTime()
        defer { PageProbe.job("map: photo facts", since: started) }
        #endif
        // The two lists are kept in step; if they ever are not, the models.
        guard ids.count == models.count, replica.isReady else { return models.map(MapPhotoFacts.init(item:)) }
        // Into a box straight away, so the background task drops the last
        // reference to it (a copy of every record), not the main thread.
        guard let handOff: SnapshotHandOff = replica.snapshot().map(SnapshotHandOff.init) else {
            return ids.indices.map { (index: Int) -> MapPhotoFacts in
                replica.record(for: ids[index]).map(MapPhotoFacts.init(record:)) ?? MapPhotoFacts(item: models[index])
            }
        }
        #if DEBUG
        PageProbe.job("map: photo facts", since: started)
        #endif
        let read: [MapPhotoFacts?] = await Task.detached(priority: .userInitiated) { () -> [MapPhotoFacts?] in
            guard let snapshot: ReplicaSnapshot = handOff.take() else { return ids.map { (_: String) -> MapPhotoFacts? in nil } }
            return ids.map { (id: String) -> MapPhotoFacts? in snapshot.tables.record(for: id).map(MapPhotoFacts.init(record:)) }
        }.value
        #if DEBUG
        started = CACurrentMediaTime()
        #endif
        guard !Task.isCancelled else { return nil }
        // A photo the snapshot has no record for (none expected): its model.
        return read.indices.map { (index: Int) -> MapPhotoFacts in read[index] ?? MapPhotoFacts(item: models[index]) }
    }

    /// Hands the snapshot to the background task that reads it. Only that
    /// task touches it after it is handed over.
    private final class SnapshotHandOff: @unchecked Sendable {
        private var snapshot: ReplicaSnapshot?

        init(_ snapshot: ReplicaSnapshot) { self.snapshot = snapshot }

        func take() -> ReplicaSnapshot? {
            defer { snapshot = nil }
            return snapshot
        }
    }
}

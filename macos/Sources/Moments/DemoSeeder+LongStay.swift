#if DEBUG
import Foundation
import MomentsCore
import SwiftData

extension DemoSeeder {
    /// UI tests, `-MomentsUITestLongStay`: a made-up year around a home town
    /// with a three-month stay in another town (two weekend trips made from
    /// it) and four short visits to a town nearby, so Chapters shows a long
    /// stay and a frequent place. Every place, name, date and photo is made
    /// up, near 0,0 like the demo library.
    public static func addSyntheticLongStayYear(context: ModelContext) throws {
        let items = try context.fetch(FetchDescriptor<MediaItem>())
        guard !items.contains(where: { $0.id.hasPrefix("demo-year-") }) else { return }
        let home = (name: "Harbourtown", latitude: 0.3, longitude: 0.3)
        let stay = (name: "Eastvale", latitude: 0.3, longitude: 4.3)
        let town = (name: "Hillcrest", latitude: 1.5, longitude: 0.6)
        let outings: [(name: String, latitude: Double, longitude: Double, days: Range<Int>)] = [
            (name: "Lakeside", latitude: 1.4, longitude: 5.0, days: 98..<101),
            (name: "Riverton", latitude: -0.9, longitude: 5.4, days: 140..<143)
        ]
        let visits: [Range<Int>] = [185..<187, 227..<229, 276..<278, 325..<327]
        let stayDays: Range<Int> = 60..<165
        // 2025-01-01 00:00 UTC.
        let start = Date(timeIntervalSince1970: 1_735_689_600)

        typealias Spot = (place: Place, latitude: Double, longitude: Double)
        func spot(_ name: String, _ latitude: Double, _ longitude: Double) -> Spot {
            let place = Place(id: "demo-year-place-\(name)", name: name, kind: .city, latitude: latitude, longitude: longitude)
            context.insert(place)
            return (place: place, latitude: latitude, longitude: longitude)
        }
        let homeSpot: Spot = spot(home.name, home.latitude, home.longitude)
        let staySpot: Spot = spot(stay.name, stay.latitude, stay.longitude)
        let townSpot: Spot = spot(town.name, town.latitude, town.longitude)

        var count = 0
        func photo(day: Int, hour: Int, at spot: Spot, trip: Trip? = nil) {
            let item = MediaItem(
                id: "demo-year-\(count)",
                captureDate: start.addingTimeInterval(Double(day) * 86_400 + Double(hour) * 3_600),
                latitude: spot.latitude + Double(count % 7) * 0.002,
                longitude: spot.longitude + Double(count % 5) * 0.002,
                kind: .photo,
                width: 1_600,
                height: 1_200,
                source: .demo,
                title: "Synthetic year photo \(count + 1)",
                tripID: trip?.id,
                trip: trip
            )
            item.place = spot.place
            context.insert(item)
            trip?.items.append(item)
            count += 1
        }
        func trip(_ name: String, _ days: Range<Int>) -> Trip {
            let trip = Trip(
                id: "demo-year-trip-\(name)-\(days.lowerBound)",
                name: name,
                startDate: start.addingTimeInterval(Double(days.lowerBound) * 86_400),
                endDate: start.addingTimeInterval(Double(days.upperBound) * 86_400 - 1)
            )
            context.insert(trip)
            return trip
        }

        for day in 0..<365 {
            if let outing = outings.first(where: { (entry: (name: String, latitude: Double, longitude: Double, days: Range<Int>)) -> Bool in entry.days.contains(day) }) {
                if day == outing.days.lowerBound {
                    let made: Trip = trip(outing.name, outing.days)
                    let outingSpot: Spot = spot(outing.name, outing.latitude, outing.longitude)
                    for offset in outing.days {
                        for hour in [10, 12, 15, 18] { photo(day: offset, hour: hour, at: outingSpot, trip: made) }
                    }
                }
            } else if let visit = visits.first(where: { (range: Range<Int>) -> Bool in range.contains(day) }) {
                if day == visit.lowerBound {
                    let made: Trip = trip(town.name, visit)
                    for offset in visit {
                        for hour in [10, 13, 16] { photo(day: offset, hour: hour, at: townSpot, trip: made) }
                    }
                }
            } else if stayDays.contains(day) {
                // Weekdays now and then, weekends more.
                let weekend: Bool = day % 7 == 3 || day % 7 == 4
                if weekend {
                    for hour in [11, 14, 17] { photo(day: day, hour: hour, at: staySpot) }
                } else if day % 3 == 0 {
                    photo(day: day, hour: 19, at: staySpot)
                }
            } else if day % 2 == 0 {
                photo(day: day, hour: 12, at: homeSpot)
            }
        }
        try context.save()
    }
}
#endif

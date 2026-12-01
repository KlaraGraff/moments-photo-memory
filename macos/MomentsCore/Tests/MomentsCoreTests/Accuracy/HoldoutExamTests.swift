import Foundation
import XCTest
@testable import MomentsCore

/// The hold-out exam (E5, see `HoldoutExam`): checks the answer key and
/// prints a scoreboard for both seed sets. Rule changes are compared on it;
/// a change that lowers any of the three totals does not ship.
final class HoldoutExamTests: XCTestCase {
    // MARK: - Answer key

    func testHoldoutAnswerKeyIsWellFormed() {
        let seeds: [UInt64] = HoldoutExam.examSeeds + HoldoutExam.checkSeeds
        var counts: [HoldoutIngredient: Int] = [:]
        var quiet = 0
        for seed in seeds {
            let libraries: [HoldoutExamLibrary] = HoldoutExam.libraries(seed: seed)
            XCTAssertEqual(libraries.count, HoldoutExam.librariesPerSeed)
            for library in libraries {
                check(library)
                for ingredient in library.ingredients { counts[ingredient, default: 0] += 1 }
                if library.isQuiet { quiet += 1 }
            }
        }
        for ingredient in HoldoutIngredient.allCases {
            print("HOLDOUT ingredient \(ingredient.rawValue) libraries=\(counts[ingredient] ?? 0) of \(seeds.count * HoldoutExam.librariesPerSeed)")
        }
        print("HOLDOUT quiet libraries=\(quiet)")
    }

    private func check(_ library: HoldoutExamLibrary) {
        let scenario: SyntheticScenario = library.scenario
        let name: String = scenario.name
        XCTAssertFalse(scenario.photos.isEmpty, "\(name) has no photos")
        let ids: [String] = scenario.photos.map { (photo: SyntheticPhoto) -> String in photo.id }
        XCTAssertEqual(Set(ids).count, ids.count, "\(name) duplicate photo id")
        let times: [Double] = scenario.photos.map { (photo: SyntheticPhoto) -> Double in photo.date.timeIntervalSince1970 }
        XCTAssertEqual(times, times.sorted(), "\(name) photos are not in date order")

        // No two truth trips overlap in time.
        var spans: [(trip: String, first: Int, last: Int)] = []
        for trip in scenario.truthTrips {
            let days: [Int] = trip.compactMap { (id: String) -> Int? in
                guard let photo = scenario.photos.first(where: { (photo: SyntheticPhoto) -> Bool in photo.id == id }) else { return nil }
                return Self.day(of: photo.date)
            }
            guard let first: Int = days.min(), let last: Int = days.max(), let id: String = trip.first else { continue }
            let tripName: String = scenario.photos.first { (photo: SyntheticPhoto) -> Bool in photo.id == id }?.truthTrip ?? "?"
            spans.append((trip: tripName, first: first, last: last))
        }
        for (index, left) in spans.enumerated() {
            for right in spans[(index + 1)...] {
                let overlaps: Bool = left.first <= right.last && right.first <= left.last
                XCTAssertFalse(overlaps, "\(name) \(left.trip) overlaps \(right.trip)")
            }
        }

        // Frequent groups: three or more existing trips, each in one group.
        let names: Set<String> = Set(spans.map { (span: (trip: String, first: Int, last: Int)) -> String in span.trip })
        var grouped: [String] = []
        for group in library.place.frequentGroups {
            XCTAssertGreaterThanOrEqual(group.count, 3, "\(name) a frequent group needs three visits")
            XCTAssertTrue(names.isSuperset(of: group), "\(name) a frequent group names a missing trip")
            grouped += group
        }
        XCTAssertEqual(Set(grouped).count, grouped.count, "\(name) a trip is in two frequent groups")

        // Every located trip photo is more than 50 km from every home.
        for photo in scenario.photos where photo.truthTrip != nil {
            guard let coordinate: GeoPoint = photo.coordinate else { continue }
            let nearHome: Bool = library.homes.contains { (home: GeoPoint) -> Bool in coordinate.distance(to: home) <= 50_000 }
            XCTAssertFalse(nearHome, "\(name) \(photo.id) is a trip photo near a home")
        }
    }

    // MARK: - Scoreboard

    /// Prints, per seed and for each seed set, the mean trip pair F1, the
    /// mean trip-or-daily-life agreement and the mean frequent-place F1, the
    /// worst libraries and the agreement per ingredient. The floors sit a
    /// little under the rules version 6 scores, so a change that makes the
    /// exam worse fails here.
    func testHoldoutScoreboard() {
        let exam: HoldoutTotals = Self.score(seeds: HoldoutExam.examSeeds, label: "exam", segmenter: TripSegmenter())
        let check: HoldoutTotals = Self.score(seeds: HoldoutExam.checkSeeds, label: "check", segmenter: TripSegmenter())
        print(exam.line(label: "exam"))
        print(check.line(label: "check"))
        // A little room for the last bits of floating point, which differ
        // between the Linux and macOS math libraries.
        XCTAssertGreaterThanOrEqual(exam.meanTrips, 0.955)
        XCTAssertGreaterThanOrEqual(exam.meanAgreement, 0.988)
        XCTAssertGreaterThanOrEqual(exam.meanFrequent, 0.905)
        XCTAssertGreaterThanOrEqual(check.meanTrips, 0.94)
        XCTAssertGreaterThanOrEqual(check.meanAgreement, 0.975)
        XCTAssertGreaterThanOrEqual(check.meanFrequent, 0.88)
    }

    /// Scores `segmenter` on the libraries of `seeds` and prints the details.
    static func score(seeds: [UInt64], label: String, segmenter: TripSegmenter) -> HoldoutTotals {
        var totals = HoldoutTotals()
        var byIngredient: [HoldoutIngredient: [Double]] = [:]
        for seed in seeds {
            var seedTotals = HoldoutTotals()
            var worst: [(name: String, agreement: Double, trips: Double)] = []
            for library in HoldoutExam.libraries(seed: seed) {
                let scores: (trips: Double, agreement: Double, frequent: Double) = score(library, segmenter: segmenter)
                seedTotals.add(scores)
                totals.add(scores)
                worst.append((name: library.scenario.name, agreement: scores.agreement, trips: scores.trips))
                for ingredient in library.ingredients { byIngredient[ingredient, default: []].append(scores.agreement) }
            }
            print(seedTotals.line(label: label + "-" + String(seed)))
            let ordered = worst.sorted { (left: (name: String, agreement: Double, trips: Double), right: (name: String, agreement: Double, trips: Double)) -> Bool in
                left.agreement == right.agreement ? left.name < right.name : left.agreement < right.agreement
            }
            for entry in ordered.prefix(3) {
                print(String(format: "HOLDOUT worst %@ agreement=%.4f trips=%.4f", entry.name, entry.agreement, entry.trips))
            }
        }
        for ingredient in HoldoutIngredient.allCases {
            let values: [Double] = byIngredient[ingredient] ?? []
            guard !values.isEmpty else { continue }
            let mean: Double = values.reduce(0, +) / Double(values.count)
            print(String(format: "HOLDOUT %@ ingredient %@ agreement=%.4f libraries=%d", label, ingredient.rawValue, mean, values.count))
        }
        return totals
    }

    static func score(_ library: HoldoutExamLibrary, segmenter: TripSegmenter) -> (trips: Double, agreement: Double, frequent: Double) {
        let scenario: SyntheticScenario = library.scenario
        let ids: [String] = scenario.photos.map { (photo: SyntheticPhoto) -> String in photo.id }
        let stops: [PhotoStop] = scenario.photos.map { (photo: SyntheticPhoto) -> PhotoStop in photo.stop }
        let result: TripSegmenter.Result = segmenter.segment(stops)
        let trips: Double = AccuracyScoring.pairwise(predicted: result.trips, truth: scenario.truthTrips, universe: ids).f1
        let agreement: Double = AccuracyScoring.membershipAgreement(predicted: result.trips, truth: scenario.truthTrips, universe: ids)
        // `frequentPlaces` holds indices into the photos in date order, the
        // order the scenario's photos already have.
        let predicted: [[String]] = result.frequentPlaces.map { (group: [Int]) -> [String] in
            group.compactMap { (index: Int) -> String? in ids.indices.contains(index) ? ids[index] : nil }
        }
        let frequent: Double = AccuracyScoring.pairwise(
            predicted: predicted,
            truth: library.place.truthFrequentPhotoGroups(),
            universe: ids
        ).f1
        return (trips: trips, agreement: agreement, frequent: frequent)
    }

    private static func day(of date: Date) -> Int {
        Int((date.timeIntervalSince(SyntheticLibrary.baseDate) / 86_400).rounded(.down))
    }
}

/// Running means of the three exam scores.
struct HoldoutTotals {
    private(set) var trips: Double = 0
    private(set) var agreement: Double = 0
    private(set) var frequent: Double = 0
    private(set) var count: Int = 0

    mutating func add(_ scores: (trips: Double, agreement: Double, frequent: Double)) {
        trips += scores.trips
        agreement += scores.agreement
        frequent += scores.frequent
        count += 1
    }

    var meanTrips: Double { count == 0 ? 0 : trips / Double(count) }
    var meanAgreement: Double { count == 0 ? 0 : agreement / Double(count) }
    var meanFrequent: Double { count == 0 ? 0 : frequent / Double(count) }

    func line(label: String) -> String {
        String(format: "SCORE holdout %@ trips=%.4f agreement=%.4f frequent=%.4f", label, meanTrips, meanAgreement, meanFrequent)
    }
}

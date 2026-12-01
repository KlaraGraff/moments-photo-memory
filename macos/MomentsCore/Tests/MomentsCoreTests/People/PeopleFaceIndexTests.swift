import Foundation
import XCTest
@testable import MomentsCore

final class PeopleFaceIndexTests: XCTestCase {
    private func face(_ id: String, _ photo: String, person: String? = nil, cluster: String? = nil, quality: Double = 0.5, user: Bool = false) -> FaceFacts {
        FaceFacts(id: id, mediaID: photo, personID: person, clusterID: cluster, confirmed: user, assignmentSource: user ? "user" : "auto", quality: quality)
    }

    private func photos(_ count: Int, from start: Int = 1) -> [String] {
        (start..<(start + count)).map { (number: Int) -> String in "p\(number)" }
    }

    private func row(_ index: PeopleFaceIndex, names: [String: String], keyFaces: [String: String] = [:]) -> [PeopleFaceEntry] {
        index.row(names: names, keyFaces: keyFaces, minimumGroupFaces: 3, minimumUnnamedPhotos: 5)
    }

    func testRowListsNamedPeopleByPhotoCountThenGroupsLargestFirst() {
        var all: [FaceFacts] = []
        for (offset, photo) in photos(2).enumerated() { all.append(face("a\(offset)", photo, person: "anna")) }
        for (offset, photo) in photos(3).enumerated() { all.append(face("b\(offset)", photo, person: "ben")) }
        for (offset, photo) in photos(6).enumerated() { all.append(face("g\(offset)", photo, cluster: "g")) }
        for (offset, photo) in photos(7).enumerated() { all.append(face("h\(offset)", photo, cluster: "h")) }
        let shown: Set<String> = Set(photos(10))
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: shown)
        let entries: [PeopleFaceEntry] = row(index, names: ["anna": "Anna", "ben": "Ben"])
        let ids: [String] = entries.map { (entry: PeopleFaceEntry) -> String in entry.id }
        XCTAssertEqual(ids, ["person.ben", "person.anna", "cluster.h", "cluster.g"])
        let counts: [Int] = entries.map { (entry: PeopleFaceEntry) -> Int in entry.photoCount }
        XCTAssertEqual(counts, [3, 2, 7, 6])
    }

    func testSameCountNamesSortAsFinderDoes() {
        let all: [FaceFacts] = [face("1", "p1", person: "x"), face("2", "p1", person: "y")]
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: ["p1"])
        let names: [String] = row(index, names: ["x": "Photo 10", "y": "Photo 9"]).compactMap { (entry: PeopleFaceEntry) -> String? in entry.name }
        XCTAssertEqual(names, ["Photo 9", "Photo 10"])
    }

    func testHiddenOrUnnamedPeopleAndUnshownPhotosDoNotCount() {
        var all: [FaceFacts] = []
        for (offset, photo) in photos(4).enumerated() { all.append(face("a\(offset)", photo, person: "anna")) }
        // A screen image (not shown) adds nothing to Anna.
        all.append(face("a-shot", "shot", person: "anna"))
        // A person without a name in `names` (hidden, or never named).
        all.append(face("c0", "p1", person: "cara"))
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: Set(photos(4)))
        let entries: [PeopleFaceEntry] = row(index, names: ["anna": "Anna"])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.mediaIDs, Set(photos(4)))
        XCTAssertEqual(index.faceIDs(personID: "anna").count, 4)
    }

    func testSmallAndLooseGroupsDoNotAsk() {
        var all: [FaceFacts] = []
        // Five faces in five photos ask for a name.
        for (offset, photo) in photos(5).enumerated() { all.append(face("g\(offset)", photo, cluster: "g")) }
        // Four photos is too few.
        for (offset, photo) in photos(4).enumerated() { all.append(face("s\(offset)", photo, cluster: "small")) }
        // A loose group never asks.
        for (offset, photo) in photos(9).enumerated() { all.append(face("l\(offset)", photo, cluster: "loose-1")) }
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: Set(photos(10)))
        let ids: [String] = row(index, names: [:]).map { (entry: PeopleFaceEntry) -> String in entry.id }
        XCTAssertEqual(ids, ["cluster.g"])
    }

    func testCoverPrefersAUserConfirmedFaceThenTheSharpestThenTheEarlier() {
        let sharp: [FaceFacts] = [face("1", "p1", person: "a", quality: 0.4), face("2", "p2", person: "a", quality: 0.9), face("3", "p3", person: "a", quality: 0.9)]
        let index = PeopleFaceIndex(faces: sharp, shownPhotoIDs: ["p1", "p2", "p3"])
        XCTAssertEqual(index.coverFaceID(personID: "a", keyFaceID: nil), "2")

        let confirmed: [FaceFacts] = sharp + [face("4", "p4", person: "a", quality: 0.1, user: true)]
        let withUser = PeopleFaceIndex(faces: confirmed, shownPhotoIDs: ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(withUser.coverFaceID(personID: "a", keyFaceID: nil), "4")
    }

    func testAPickedKeyFaceStandsForThemOnlyWhileItIsTheirs() {
        let all: [FaceFacts] = [
            face("a1", "p1", person: "anna", quality: 0.9), face("a2", "p2", person: "anna", quality: 0.1),
            face("b1", "p3", person: "ben", quality: 0.5)
        ]
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: ["p1", "p2", "p3"])
        let names: [String: String] = ["anna": "Anna", "ben": "Ben"]
        let picked: [PeopleFaceEntry] = row(index, names: names, keyFaces: ["anna": "a2"])
        XCTAssertEqual(picked.first { (entry: PeopleFaceEntry) -> Bool in entry.personID == "anna" }?.coverFaceID, "a2")
        // Ben's face picked for Anna (the face moved to Ben since): ignored.
        let moved: [PeopleFaceEntry] = row(index, names: names, keyFaces: ["anna": "b1"])
        XCTAssertEqual(moved.first { (entry: PeopleFaceEntry) -> Bool in entry.personID == "anna" }?.coverFaceID, "a1")
    }

    func testAPickedKeyFaceStandsForAnUnnamedGroupInTheRow() {
        var all: [FaceFacts] = []
        for (offset, photo) in photos(5).enumerated() { all.append(face("g\(offset)", photo, cluster: "g", quality: Double(offset))) }
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: Set(photos(5)))
        XCTAssertEqual(row(index, names: [:]).first?.coverFaceID, "g4")
        XCTAssertEqual(row(index, names: [:], keyFaces: ["cluster.g": "g1"]).first?.coverFaceID, "g1")
        XCTAssertEqual(index.coverFaceID(clusterID: "g", keyFaceID: "g1"), "g1")
    }

    func testCompanionsAreNamedPeopleThenAskedGroupsWithTheirFaceFromEverywhere() {
        var all: [FaceFacts] = []
        // Anna's sharpest face is outside the chapter.
        all.append(face("a-best", "p9", person: "anna", quality: 1))
        all.append(face("a1", "p1", person: "anna", quality: 0.2))
        all.append(face("b1", "p1", person: "ben", quality: 0.5))
        all.append(face("b2", "p2", person: "ben", quality: 0.5))
        for (offset, photo) in photos(5, from: 10).enumerated() { all.append(face("g\(offset)", photo, cluster: "g")) }
        for (offset, photo) in photos(2, from: 10).enumerated() { all.append(face("s\(offset)", photo, cluster: "small")) }
        let shown: Set<String> = Set(photos(20))
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: shown)
        let sets: [String: Set<String>] = ["trip": ["p1", "p2", "p10", "p11", "p12"], "empty": ["p19"]]
        let found: [String: [PeopleFaceEntry]] = index.companions(
            in: sets, names: ["anna": "Anna", "ben": "Ben"], keyFaces: [:], limit: 5, minimumGroupFaces: 3, minimumUnnamedPhotos: 5
        )
        let trip: [PeopleFaceEntry] = found["trip"] ?? []
        XCTAssertEqual(trip.map { (entry: PeopleFaceEntry) -> String in entry.id }, ["person.ben", "person.anna", "cluster.g"])
        XCTAssertEqual(trip.map { (entry: PeopleFaceEntry) -> Int in entry.photoCount }, [2, 1, 3])
        XCTAssertEqual(trip[1].coverFaceID, "a-best")
        XCTAssertNil(found["empty"])

        let capped: [String: [PeopleFaceEntry]] = index.companions(
            in: sets, names: ["anna": "Anna", "ben": "Ben"], keyFaces: ["anna": "a1"], limit: 2, minimumGroupFaces: 3, minimumUnnamedPhotos: 5
        )
        XCTAssertEqual(capped["trip"]?.count, 2)
        XCTAssertEqual(capped["trip"]?.last?.coverFaceID, "a1")
    }

    func testChapterFacesKeepAnUnnamedGroupsBestFaceAndCountOnlyShownPhotos() {
        var all: [FaceFacts] = []
        for (offset, photo) in photos(5).enumerated() { all.append(face("g\(offset)", photo, cluster: "g", quality: Double(offset))) }
        all.append(face("a1", "p1", person: "anna", quality: 0.3))
        all.append(face("a2", "p4", person: "anna", quality: 0.9))
        all.append(face("a-shot", "shot", person: "anna", quality: 1))
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: Set(photos(5)))
        let sets: [String: Set<String>] = ["one": ["p1", "p2", "shot"], "two": ["p4", "p5", "shot"]]
        let found: [String: [PeopleFaceEntry]] = index.companions(
            in: sets, names: ["anna": "Anna"], keyFaces: ["cluster.g": "g0"], limit: 5, minimumGroupFaces: 3, minimumUnnamedPhotos: 5
        )
        // The row shows the picked face; chapters keep the group's best face.
        XCTAssertEqual(row(index, names: [:], keyFaces: ["cluster.g": "g0"]).first?.coverFaceID, "g0")
        let one: [PeopleFaceEntry] = found["one"] ?? []
        let two: [PeopleFaceEntry] = found["two"] ?? []
        XCTAssertEqual(one.map { (entry: PeopleFaceEntry) -> String in entry.id }, ["person.anna", "cluster.g"])
        XCTAssertEqual(one.last?.coverFaceID, "g4")
        // A person in several chapters shows the same face in each; the
        // screenshot is in neither count nor cover.
        XCTAssertEqual(one.first?.coverFaceID, "a2")
        XCTAssertEqual(two.first?.coverFaceID, "a2")
        XCTAssertEqual(one.first?.mediaIDs, ["p1"])
        XCTAssertEqual(two.first?.mediaIDs, ["p4"])
    }

    func testFacesOfAGroupAndItsPhotos() {
        let all: [FaceFacts] = [face("g1", "p1", cluster: "g"), face("g2", "p1", cluster: "g"), face("x", "p2", person: "anna")]
        let index = PeopleFaceIndex(faces: all, shownPhotoIDs: ["p1", "p2"])
        XCTAssertEqual(index.faceIDs(clusterID: "g"), ["g1", "g2"])
        XCTAssertEqual(index.photoIDs(clusterID: "g"), ["p1"])
        XCTAssertEqual(index.photoIDs(personID: "anna"), ["p2"])
        XCTAssertTrue(PeopleFaceIndex().faceIDs(personID: "anna").isEmpty)
    }
}

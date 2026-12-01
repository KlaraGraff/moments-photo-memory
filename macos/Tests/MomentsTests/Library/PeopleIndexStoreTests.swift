import Foundation
import SwiftData
import XCTest
@testable import Moments

/// The row of faces and the faces on chapters come from the store's people
/// index, built off the main thread. They must match what the same faces
/// and photos give when grouped directly, and follow a change to a face.
/// Every face, name and photo here is synthetic.
@MainActor
final class PeopleIndexStoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    /// Kept for the length of a test, so its main context stays valid.
    private var container: ModelContainer?

    private func face(_ id: String, photo: String, personID: String? = nil, clusterID: String? = nil, quality: Double) -> FaceObservation {
        FaceObservation(
            id: id,
            mediaID: photo,
            rect: (0.1, 0.1, 0.2, 0.2),
            embedding: Data(repeating: 0, count: 8 * MemoryLayout<Float>.size),
            cropData: Data([1, 2, 3]),
            quality: quality,
            personID: personID,
            clusterID: clusterID,
            confirmed: false,
            assignmentSource: "auto"
        )
    }

    private func describe(_ entries: [PeopleStripEntry]) -> [String] {
        entries.map { (entry: PeopleStripEntry) -> String in
            let photos: String = entry.mediaIDs.sorted().joined(separator: ",")
            return "\(entry.id) \(entry.name ?? "?") [\(photos)] \(entry.cover?.id ?? "none")"
        }
    }

    func testTheRowAndChapterFacesFromTheIndexMatchTheFacesGroupedDirectly() async throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let anna = Person(name: "Anna")
        let ben = Person(name: "Ben")
        let hidden = Person(name: "Hidden")
        hidden.hidden = true
        for person in [anna, ben, hidden] { context.insert(person) }
        for number in 1...12 {
            context.insert(MediaItem(id: "p\(number)", captureDate: base.addingTimeInterval(Double(number))))
        }
        let shot = MediaItem(id: "shot", captureDate: base, isScreenshot: true)
        context.insert(shot)
        let gone = MediaItem(id: "gone", captureDate: base)
        context.insert(gone)
        gone.deletedAt = base.addingTimeInterval(1)
        var faces: [FaceObservation] = []
        for number in 1...4 { faces.append(face("a\(number)", photo: "p\(number)", personID: anna.id, quality: Double(number) / 10)) }
        faces.append(face("a-shot", photo: "shot", personID: anna.id, quality: 1))
        faces.append(face("a-gone", photo: "gone", personID: anna.id, quality: 1))
        for number in 2...3 { faces.append(face("b\(number)", photo: "p\(number)", personID: ben.id, quality: 0.5)) }
        faces.append(face("h1", photo: "p1", personID: hidden.id, quality: 0.5))
        for number in 5...10 { faces.append(face("g\(number)", photo: "p\(number)", clusterID: "g", quality: Double(number) / 100)) }
        for number in 1...9 { faces.append(face("l\(number)", photo: "p\(number)", clusterID: "loose-1", quality: 0.5)) }
        for face in faces { context.insert(face) }
        try context.save()

        let store = LibraryStore()
        store.start(context: context)
        let people: [Person] = [anna, ben, hidden]
        XCTAssertNil(store.currentPeopleIndex)

        let direct: [PeopleStripEntry] = PeopleStrip.entries(faces: store.faces, people: people, itemsByID: store.itemsByID)
        let indexed: [PeopleStripEntry] = await PeopleStrip.row(store: store, people: people)
        XCTAssertEqual(describe(indexed), describe(direct))
        let ids: [String] = indexed.map { (entry: PeopleStripEntry) -> String in entry.id }
        XCTAssertEqual(ids, ["person." + anna.id, "person." + ben.id, "cluster.g"])
        // Anna's sharpest face is in a screenshot and a deleted photo: neither counts.
        XCTAssertEqual(indexed.first?.cover?.id, "a4")
        XCTAssertNotNil(store.currentPeopleIndex)

        let sets: [String: Set<String>] = ["trip": ["p1", "p2", "p5", "p6", "p7"], "nobody": ["p12"]]
        let directChapters: [String: [PeopleStripEntry]] = PeopleStrip.companions(in: sets, faces: store.faces, people: people, itemsByID: store.itemsByID, limit: 6)
        let indexedChapters: [String: [PeopleStripEntry]] = await PeopleStrip.companions(in: sets, store: store, people: people, limit: 6)
        XCTAssertEqual(Set(indexedChapters.keys), Set(directChapters.keys))
        XCTAssertEqual(describe(indexedChapters["trip"] ?? []), describe(directChapters["trip"] ?? []))
        XCTAssertNil(indexedChapters["nobody"])

        // A face moves to Ben: the index is built again and shows it.
        let moved: FaceObservation = try XCTUnwrap(faces.first { (face: FaceObservation) -> Bool in face.id == "a4" })
        moved.personID = ben.id
        try context.save()
        // Saved but not applied yet: no index answers for the faces now, so
        // a click on Ben right after a merge reads the faces themselves.
        XCTAssertNil(store.currentPeopleIndex)
        store.refreshNow()
        XCTAssertNil(store.currentPeopleIndex)
        let after: [PeopleStripEntry] = await PeopleStrip.row(store: store, people: people)
        let benEntry: PeopleStripEntry? = after.first { (entry: PeopleStripEntry) -> Bool in entry.personID == ben.id }
        XCTAssertEqual(benEntry?.mediaIDs, ["p2", "p3", "p4"])
        XCTAssertEqual(describe(after), describe(PeopleStrip.entries(faces: store.faces, people: people, itemsByID: store.itemsByID)))
    }
}

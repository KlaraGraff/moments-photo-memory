import Foundation
import SwiftData
import XCTest
@testable import Moments

/// Rows by id across several queries: every named row once, nothing else.
@MainActor
final class ChunkedFetchTests: XCTestCase {
    /// Held for the whole test: a ModelContext whose container is released crashes.
    private var container: ModelContainer?

    override func tearDown() {
        container = nil
        super.tearDown()
    }

    func testFetchesEveryNamedRowAcrossChunksAndNothingElse() throws {
        let container = try MomentsPersistence.makeContainer(inMemory: true)
        self.container = container
        let context = container.mainContext
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<1_000 {
            context.insert(MediaItem(id: "p\(index)", captureDate: base.addingTimeInterval(Double(index))))
            context.insert(UserGroupItem(id: "m\(index)", groupID: index < 900 ? "g-big" : "g-small", mediaID: "p\(index)"))
        }
        try context.save()

        // More than two chunks, with a repeat and an id that isn't there.
        let wanted: [String] = (0..<950).map { "p\($0)" } + ["p3", "nobody"]
        let items: [MediaItem] = ChunkedFetch.items(withIDs: wanted, context: context)
        XCTAssertEqual(items.count, 950)
        XCTAssertEqual(Set(items.map(\.id)), Set((0..<950).map { "p\($0)" }))
        XCTAssertEqual(try ChunkedFetch.itemsOrThrow(withIDs: Set(wanted), context: context).count, 950)
        XCTAssertTrue(ChunkedFetch.items(withIDs: [String](), context: context).isEmpty)

        let rows: [UserGroupItem] = ChunkedFetch.memberships(withIDs: ["m1", "m999", "m1"], context: context)
        XCTAssertEqual(Set(rows.map(\.id)), ["m1", "m999"])
        XCTAssertEqual(ChunkedFetch.memberships(inGroups: ["g-small"], context: context).count, 100)
        XCTAssertEqual(ChunkedFetch.memberships(inGroups: ["g-big", "g-small"], context: context).count, 1_000)
    }

    func testChunksKeepTheFirstOfEachIdInOrder() {
        let chunks: [[String]] = ChunkedFetch.chunks((0..<(ChunkedFetch.chunkSize + 5)).map { "x\($0 % (ChunkedFetch.chunkSize + 2))" })
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0].count, ChunkedFetch.chunkSize)
        XCTAssertEqual(chunks[1], ["x\(ChunkedFetch.chunkSize)", "x\(ChunkedFetch.chunkSize + 1)"])
    }
}

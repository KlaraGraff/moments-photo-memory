import XCTest
@testable import MomentsCore

final class FolderImportQueueTests: XCTestCase {
    private typealias Queue = FolderImportQueue<String>

    func testAFolderPickedWhileOneImportsWaitsItsTurn() {
        var queue = Queue()
        let first = queue.add([("big", "Big")])
        XCTAssertEqual(first?.job, "big")
        XCTAssertNil(queue.add([("small", "Small")]), "the running import is not stopped")
        XCTAssertEqual(queue.running?.job, "big")
        XCTAssertEqual(queue.waiting.map(\.job), ["small"])

        let next = queue.finish(count: 6_000, alreadyThere: 0, itemIDs: ["a"])
        XCTAssertEqual(next?.job, "small")
        XCTAssertNil(queue.finish(count: 500, alreadyThere: 0, itemIDs: ["b"]))
        XCTAssertTrue(queue.isIdle)
        XCTAssertEqual(queue.importedCount, 6_500)
        XCTAssertEqual(queue.imported.map(\.entry.name), ["Big", "Small"])
        XCTAssertTrue(queue.stopped.isEmpty)
        XCTAssertTrue(queue.failed.isEmpty)
    }

    func testTheSameFolderIsNotLinedUpTwice() {
        var queue = Queue()
        _ = queue.add([("big", "Big")])
        XCTAssertNil(queue.add([("big", "Big"), ("small", "Small"), ("small", "Small")]))
        XCTAssertEqual(queue.waiting.map(\.job), ["small"])
    }

    func testStoppingOneLetsTheNextGoOnAndResumeRunsTheStoppedOne() {
        var queue = Queue()
        _ = queue.add([("big", "Big")])
        _ = queue.add([("small", "Small")])

        let next = queue.stop(read: 1_564, total: 6_000)
        XCTAssertEqual(next?.job, "small", "the one waiting goes on")
        XCTAssertEqual(queue.stopped.map(\.entry.job), ["big"])
        XCTAssertEqual(queue.stopped.first?.read, 1_564)
        XCTAssertEqual(queue.stopped.first?.total, 6_000)

        // Resume while another runs: it waits at the end.
        let stoppedID = queue.stopped[0].id
        XCTAssertNil(queue.resume(stoppedID))
        XCTAssertTrue(queue.stopped.isEmpty)
        XCTAssertEqual(queue.waiting.map(\.job), ["big"])
        XCTAssertEqual(queue.finish(count: 500, alreadyThere: 0, itemIDs: [])?.job, "big", "Resume runs the stopped one, not the last picked")
        XCTAssertNil(queue.finish(count: 6_000, alreadyThere: 0, itemIDs: []))
        XCTAssertEqual(queue.importedCount, 6_500)
    }

    func testResumeWhenNothingRunsStartsAtOnceAndStartsANewSummary() {
        var queue = Queue()
        _ = queue.add([("small", "Small")])
        _ = queue.finish(count: 40, alreadyThere: 0, itemIDs: [])
        _ = queue.add([("big", "Big")])
        _ = queue.stop(read: nil, total: nil)
        XCTAssertTrue(queue.isIdle)

        let resumed = queue.resume(queue.stopped[0].id)
        XCTAssertEqual(resumed?.job, "big")
        XCTAssertTrue(queue.imported.isEmpty, "a new start forgets the last summary")
    }

    func testPickingAStoppedFolderAgainRunsItAgain() {
        var queue = Queue()
        _ = queue.add([("big", "Big")])
        _ = queue.stop(read: 10, total: 100)
        XCTAssertEqual(queue.add([("big", "Big")])?.job, "big")
        XCTAssertTrue(queue.stopped.isEmpty)
    }

    func testAFailureDoesNotStopTheOthersAndTryAgainRunsOnlyIt() {
        var queue = Queue()
        _ = queue.add([("shots", "Shots"), ("trip", "Trip"), ("junk", "Junk")])
        XCTAssertEqual(queue.running?.job, "shots")
        XCTAssertEqual(queue.fail(reason: "only screenshots")?.job, "trip")
        XCTAssertEqual(queue.finish(count: 30, alreadyThere: 0, itemIDs: [])?.job, "junk")
        XCTAssertNil(queue.fail(reason: "nothing readable"))
        XCTAssertEqual(queue.failed.map(\.reason), ["only screenshots", "nothing readable"])
        XCTAssertEqual(queue.importedCount, 30)

        let retried = queue.retry(queue.failed[1].id)
        XCTAssertEqual(retried?.job, "junk")
        XCTAssertEqual(queue.failed.map(\.entry?.job), ["shots"])
    }

    func testANoteIsSaidButNeverRunAgain() {
        var queue = Queue()
        queue.note("nothing to import")
        XCTAssertEqual(queue.failed.count, 1)
        XCTAssertNil(queue.failed[0].entry)
        XCTAssertNil(queue.retry(queue.failed[0].id))
        XCTAssertNil(queue.resumeAll())
        queue.dismissFailed(queue.failed[0].id)
        XCTAssertTrue(queue.failed.isEmpty)
    }

    func testResumeAllRunsStoppedAndFailedInTheOrderTheyWereAsked() {
        var queue = Queue()
        _ = queue.add([("a", "A"), ("b", "B"), ("c", "C")])
        _ = queue.stop(read: 1, total: 2)
        _ = queue.fail(reason: "no")
        _ = queue.finish(count: 1, alreadyThere: 0, itemIDs: [])
        XCTAssertEqual(queue.resumeAll()?.job, "a")
        XCTAssertEqual(queue.waiting.map(\.job), ["b"])
        XCTAssertTrue(queue.stopped.isEmpty)
        XCTAssertTrue(queue.failed.isEmpty)
    }

    func testClosingLinesAndTheSummary() {
        var queue = Queue()
        _ = queue.add([("a", "A"), ("b", "B")])
        _ = queue.stop(read: nil, total: nil)
        _ = queue.finish(count: 3, alreadyThere: 2, itemIDs: ["x", "y", "z"])
        XCTAssertEqual(queue.alreadyThereCount, 2)
        queue.dismissStopped(queue.stopped[0].id)
        XCTAssertTrue(queue.stopped.isEmpty)
        queue.dismissSummary()
        XCTAssertEqual(queue.importedCount, 0)
        XCTAssertTrue(queue.isIdle)
    }

    func testEndingWithNothingRunningChangesNothing() {
        var queue = Queue()
        XCTAssertNil(queue.finish(count: 1, alreadyThere: 0, itemIDs: []))
        XCTAssertNil(queue.stop(read: nil, total: nil))
        XCTAssertNil(queue.fail(reason: "x"))
        XCTAssertTrue(queue.imported.isEmpty)
        XCTAssertTrue(queue.stopped.isEmpty)
        XCTAssertTrue(queue.failed.isEmpty)
    }
}

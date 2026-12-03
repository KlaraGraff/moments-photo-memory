import Foundation
import XCTest
@testable import MomentsCore

final class SharingLabMailboxTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "lab-\(UUID().uuidString)", directoryHint: .isDirectory)
        try SharingLabMailbox(folder: folder).prepare()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ name: String, _ text: String) throws {
        let url: URL = folder.appending(path: "inbox").appending(path: name)
        try Data(text.utf8).write(to: url)
    }

    private func readAnswer(_ id: String) throws -> SharingLabAnswer {
        let url: URL = folder.appending(path: "outbox").appending(path: "\(id).json")
        return try JSONDecoder().decode(SharingLabAnswer.self, from: Data(contentsOf: url))
    }

    func testCommandsAreAnsweredInNumberOrderAndRemoved() async throws {
        try write("10.json", #"{"id":"10","op":"second","args":{}}"#)
        try write("2.json", #"{"id":"2","op":"first","args":{"trip":"A"}}"#)
        let mailbox = SharingLabMailbox(folder: folder)
        var seen: [String] = []
        let count: Int = await mailbox.process { (command: SharingLabCommand) -> [String: SharingLabValue] in
            seen.append(command.op)
            return ["trip": .optional(command.args["trip"])]
        }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(seen, ["first", "second"])
        let first: SharingLabAnswer = try readAnswer("2")
        XCTAssertTrue(first.ok)
        XCTAssertEqual(first.result["trip"], .string("A"))
        XCTAssertEqual(try readAnswer("10").result["trip"], .null)
        XCTAssertTrue(mailbox.waiting().isEmpty)
    }

    func testAThrownErrorBecomesAFailedAnswer() async throws {
        try write("1.json", #"{"id":"1","op":"seed","args":{}}"#)
        let mailbox = SharingLabMailbox(folder: folder)
        await mailbox.process { (command: SharingLabCommand) -> [String: SharingLabValue] in
            _ = try command.argument("trips")
            return [:]
        }
        let answer: SharingLabAnswer = try readAnswer("1")
        XCTAssertFalse(answer.ok)
        XCTAssertEqual(answer.error, "missing argument 'trips'")
    }

    func testAHalfWrittenCommandWaitsForTheNextLook() async throws {
        try write("1.json", #"{"id":"1","op":"pi"#)
        let mailbox = SharingLabMailbox(folder: folder)
        let count: Int = await mailbox.process { (_: SharingLabCommand) -> [String: SharingLabValue] in [:] }
        XCTAssertEqual(count, 0)
        try write("1.json", #"{"id":"1","op":"ping","args":{}}"#)
        XCTAssertEqual(mailbox.waiting().map(\.op), ["ping"])
    }

    /// The answer goes under the command file's own name, and that file is
    /// removed, whatever id the command carries: a wrong id is neither run
    /// again nor written somewhere else.
    func testTheFileNameIsTheCommandsID() async throws {
        try write("0003.json", #"{"id":"../elsewhere","op":"ping","args":{}}"#)
        let mailbox = SharingLabMailbox(folder: folder)
        let count: Int = await mailbox.process { (_: SharingLabCommand) -> [String: SharingLabValue] in [:] }
        XCTAssertEqual(count, 1)
        let answer: SharingLabAnswer = try readAnswer("0003")
        XCTAssertEqual(answer.id, "0003")
        XCTAssertTrue(mailbox.waiting().isEmpty)
        let outbox: [String] = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "outbox").path)
        XCTAssertEqual(outbox, ["0003.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().appending(path: "elsewhere.json").path))
    }

    func testValuesRoundTripThroughJSON() throws {
        let value: SharingLabValue = .object([
            "trips": .array([.object(["name": .string("Lab"), "photos": .int(3), "shared": .bool(true)])]),
            "error": .null,
        ])
        let data: Data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(SharingLabValue.self, from: data), value)
    }

    func testHelloIsWritten() throws {
        let mailbox = SharingLabMailbox(folder: folder)
        try mailbox.sayHello(["phase": .string("notShared")])
        let data: Data = try Data(contentsOf: mailbox.hello)
        XCTAssertEqual(try JSONDecoder().decode([String: SharingLabValue].self, from: data)["phase"], .string("notShared"))
    }
}

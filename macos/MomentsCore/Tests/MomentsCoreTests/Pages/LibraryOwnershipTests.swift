import XCTest
@testable import MomentsCore

/// Whose library the iPhone opens, and when it may sync it.
final class LibraryOwnershipTests: XCTestCase {
    func testNoAccountSeenKeepsTheLibrary() {
        XCTAssertEqual(LibraryOwnership.decide(owner: nil, account: nil), .keep)
        XCTAssertEqual(LibraryOwnership.decide(owner: "a", account: nil), .keep)
        XCTAssertEqual(LibraryOwnership.decide(owner: "a", account: ""), .keep)
    }

    func testAnUnmarkedLibraryBecomesTheAccounts() {
        XCTAssertEqual(LibraryOwnership.decide(owner: nil, account: "a"), .adopt("a"))
        XCTAssertEqual(LibraryOwnership.decide(owner: "", account: "a"), .adopt("a"))
    }

    func testTheSameAccountKeepsItsLibrary() {
        XCTAssertEqual(LibraryOwnership.decide(owner: "a", account: "a"), .keep)
    }

    func testAnotherAccountMovesTheLibraryAside() {
        XCTAssertEqual(LibraryOwnership.decide(owner: "a", account: "b"), .moveAside(newOwner: "b"))
    }

    func testSyncWaitsUntilTheLibraryIsTheSignedInAccounts() {
        XCTAssertTrue(LibraryOwnership.maySync(owner: "a", account: "a"))
        XCTAssertFalse(LibraryOwnership.maySync(owner: "a", account: "b"))
        XCTAssertFalse(LibraryOwnership.maySync(owner: nil, account: "a"))
        XCTAssertFalse(LibraryOwnership.maySync(owner: "", account: ""))
    }
}

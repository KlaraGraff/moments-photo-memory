import XCTest
@testable import Moments

/// The People keys are stored data: backups carry them by these exact names,
/// so a renamed key would drop a person's answers on restore.
@MainActor
final class DecisionKeysTests: XCTestCase {
    func testPeopleKeysKeepTheirStoredNamesAndBackupOrder() {
        let expected: [String] = [
            "moments.people.groups",
            "moments.people.groupMembers",
            "moments.people.groupsSeeded",
            "moments.people.keepSeparate",
            "moments.people.keyFaces",
            "moments.people.questions",
            "moments.people.declinedPairs",
            "moments.people.sameCards",
            "moments.people.groupingVersion",
            "moments.people.relations",
            "moments.people.relationsInferred"
        ]
        let people: [String] = LibraryDecisionKeys.all.filter { (key: String) -> Bool in key.hasPrefix("moments.people.") }
        XCTAssertEqual(people, expected)
    }

    func testPeopleScreensReadTheSameKeys() {
        XCTAssertEqual(PeopleGroupStore.groupsKey, PeopleDecisionKeys.groups)
        XCTAssertEqual(PeopleGroupStore.membersKey, PeopleDecisionKeys.groupMembers)
        XCTAssertEqual(PeopleGroupStore.seededKey, PeopleDecisionKeys.groupsSeeded)
        XCTAssertEqual(PeopleStoreActions.keepSeparateKey, PeopleDecisionKeys.keepSeparate)
        XCTAssertEqual(PeopleStoreActions.keyFacesKey, PeopleDecisionKeys.keyFaces)
        XCTAssertEqual(PeopleStoreActions.questionsKey, PeopleDecisionKeys.questions)
        XCTAssertEqual(PeopleStoreActions.declinedPairsKey, PeopleDecisionKeys.declinedPairs)
        XCTAssertEqual(PeopleStoreActions.sameCardsKey, PeopleDecisionKeys.sameCards)
        XCTAssertEqual(PeopleScanStore.groupingVersionKey, PeopleDecisionKeys.groupingVersion)
        XCTAssertEqual(PeopleRelationStore.key, PeopleDecisionKeys.relations)
        XCTAssertEqual(PeopleRelationStore.inferredKey, PeopleDecisionKeys.relationsInferred)
    }

    func testSecurityScopedBookmarksOnTheMac() {
        XCTAssertEqual(OriginalMediaBookmark.securityScopedCreation, .withSecurityScope)
        XCTAssertTrue(OriginalMediaBookmark.securityScopedResolution.contains(.withSecurityScope))
    }
}

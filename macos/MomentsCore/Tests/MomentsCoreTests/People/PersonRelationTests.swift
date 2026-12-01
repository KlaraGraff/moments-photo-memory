import Foundation
import XCTest
@testable import MomentsCore

final class PersonRelationTests: XCTestCase {
    // MARK: - One relation

    func testStoredValuesRoundTripAndTypedWordsStayTyped() {
        let choices: [PersonRelation] = PersonRelation.Kind.allCases.map { (kind: PersonRelation.Kind) -> PersonRelation in .kind(kind) }
        for relation in choices + [.custom("roommate"), .custom("friend")] {
            XCTAssertEqual(PersonRelation(storedValue: relation.storedValue), relation)
        }
        // A typed "friend" is kept as typed words, never read back as the choice.
        XCTAssertEqual(PersonRelation.custom("friend").storedValue, "text:friend")
        XCTAssertNil(PersonRelation(storedValue: "text:   "))
        XCTAssertNil(PersonRelation(storedValue: "somethingNew"))
    }

    func testTypedWordsBecomeAChoiceOnlyWhenTheyNameOne() {
        XCTAssertEqual(PersonRelation(typed: " 妈妈 "), .kind(.mother))
        XCTAssertEqual(PersonRelation(typed: "mom"), .kind(.mother))
        XCTAssertEqual(PersonRelation(typed: "Ｍａｍａ"), .kind(.mother), "Full-width letters match too")
        XCTAssertEqual(PersonRelation(typed: "我"), .kind(.me))
        XCTAssertEqual(PersonRelation(typed: "恋人"), .kind(.partner))
        XCTAssertEqual(PersonRelation(typed: "室友"), .custom("室友"))
        // The person's own word for their sweetheart stays theirs.
        XCTAssertEqual(PersonRelation(typed: "老婆"), .custom("老婆"))
        XCTAssertNil(PersonRelation(typed: "  "))
    }

    func testTypedWordsForMeOrTheSweetheartKeepThatRole() {
        for word in ["对象", "老婆", "老公", "男朋友", "女朋友", "boyfriend", "Wife"] {
            XCTAssertEqual(PersonRelation.custom(word).role, .partner, word)
        }
        XCTAssertEqual(PersonRelation.custom("本人").role, .me)
        XCTAssertEqual(PersonRelation.custom("室友").role, .other)
        XCTAssertEqual(PersonRelation.custom("老妈").role, .other, "Family words are not a role")
        XCTAssertEqual(PersonRelation.kind(.me).role, .me)
        XCTAssertEqual(PersonRelation.kind(.partner).role, .partner)
        XCTAssertEqual(PersonRelation.kind(.bestFriend).role, .other)
    }

    func testANameThatIsARelationWordSaysWhatThePersonIs() {
        XCTAssertEqual(PersonRelation.inferred(fromName: "我"), .kind(.me))
        XCTAssertEqual(PersonRelation.inferred(fromName: "me"), .kind(.me))
        XCTAssertEqual(PersonRelation.inferred(fromName: "妈妈"), .kind(.mother))
        XCTAssertEqual(PersonRelation.inferred(fromName: "老婆"), .kind(.partner))
        XCTAssertEqual(PersonRelation.inferred(fromName: " 弟弟 "), .kind(.youngerBrother))
        XCTAssertNil(PersonRelation.inferred(fromName: "maple"))
        XCTAssertNil(PersonRelation.inferred(fromName: "小雨"))
        XCTAssertNil(PersonRelation.inferred(fromName: "我妈"), "Only a name that is nothing but the word counts")
        XCTAssertNil(PersonRelation.inferred(fromName: "宝宝"), "宝宝 may be a baby, so it says nothing")
    }

    func testSearchWordsAreTheChineseOnesAndTheWiderGroup() {
        let bestFriend = PersonRelation.kind(.bestFriend).searchWords
        XCTAssertTrue(bestFriend.contains("闺蜜"))
        XCTAssertTrue(bestFriend.contains("朋友"), "A best friend is found as a friend too")
        XCTAssertTrue(PersonRelation.kind(.mother).searchWords.contains("家人"))
        XCTAssertFalse(PersonRelation.kind(.friend).searchWords.contains("家人"))
        XCTAssertTrue(PersonRelation.custom("老婆").searchWords.contains("恋人"), "Typed words for the sweetheart are found as the sweetheart")
        XCTAssertEqual(PersonRelation.custom("室友").searchWords, ["室友"])
        let words = PersonRelation.kind(.partner).searchWords
        XCTAssertEqual(words.count, Set(words.map(SearchFolding.fold)).count, "No word twice")
        // Search finds a word inside longer text: no English or German
        // words, which short queries ("in", "her", "ich") would hit.
        let everyWord: [String] = PersonRelation.Kind.allCases.flatMap { (kind: PersonRelation.Kind) -> [String] in PersonRelation.kind(kind).searchWords }
        for query in ["in", "her", "ich", "end", "mum"] {
            XCTAssertFalse(everyWord.contains { (word: String) -> Bool in SearchFolding.fold(word).contains(query) }, query)
        }
    }

    func testSearchingOneRelationDoesNotFindAnother() {
        // "朋友" must not find the sweetheart through "男朋友"; only the
        // deliberate wider groups (a best friend is a friend) may overlap.
        for kind in PersonRelation.Kind.allCases {
            let words: [String] = PersonRelation.kind(kind).searchWords
            for other in PersonRelation.Kind.allCases where other != kind {
                if kind == .bestFriend && other == .friend { continue }
                let label: String = PersonRelation.labels(of: other)[0]
                XCTAssertFalse(words.contains { (word: String) -> Bool in word.contains(label) }, "\(kind) is found by \(label)")
            }
        }
        XCTAssertTrue(PersonRelation.kind(.partner).searchWords.contains("男友"))
        XCTAssertFalse(PersonRelation.kind(.partner).searchWords.contains("男朋友"))
    }

    // MARK: - Everyone's relations

    func testMeAndTheSweetheartAreOnePersonEach() {
        var relations = PersonRelations()
        relations = relations.setting(.kind(.me), for: "a")
        relations = relations.setting(.kind(.partner), for: "b")
        relations = relations.setting(.kind(.friend), for: "c")
        relations = relations.setting(.kind(.friend), for: "d")
        XCTAssertEqual(relations.personID(for: .me), "a")
        XCTAssertEqual(relations.personID(for: .partner), "b")
        XCTAssertNil(relations.personID(for: .other))

        // Giving "me" to someone else takes it from "a".
        relations = relations.setting(.kind(.me), for: "c")
        XCTAssertEqual(relations.personID(for: .me), "c")
        XCTAssertNil(relations.relation(of: "a"))
        XCTAssertEqual(relations.relation(of: "d"), .kind(.friend), "Other relations can be anyone's")

        // Typed words that mean the sweetheart count as the sweetheart.
        relations = relations.setting(.custom("老婆"), for: "e")
        XCTAssertEqual(relations.personID(for: .partner), "e")
        XCTAssertNil(relations.relation(of: "b"))

        relations = relations.setting(nil, for: "e")
        XCTAssertNil(relations.personID(for: .partner))
    }

    func testANameFillsTheRelationOnlyWhenNothingElseHasIt() {
        var relations = PersonRelations()
        relations = relations.inferringIfUnset(personID: "a", name: "我")
        XCTAssertEqual(relations.relation(of: "a"), .kind(.me))
        // Somebody else named "me" does not take it away.
        relations = relations.inferringIfUnset(personID: "b", name: "me")
        XCTAssertNil(relations.relation(of: "b"))
        // A relation already chosen stays.
        relations = relations.setting(.kind(.friend), for: "c")
        relations = relations.inferringIfUnset(personID: "c", name: "妈妈")
        XCTAssertEqual(relations.relation(of: "c"), .kind(.friend))
        relations = relations.inferringIfUnset(personID: "d", name: "妈妈")
        XCTAssertEqual(relations.relation(of: "d"), .kind(.mother))
        relations = relations.inferringIfUnset(personID: "e", name: "妈妈")
        XCTAssertEqual(relations.relation(of: "e"), .kind(.mother), "Two people may both be called mother")
        relations = relations.inferringIfUnset(personID: "f", name: "小王")
        XCTAssertNil(relations.relation(of: "f"))
        relations = relations.inferringIfUnset(personID: "g", name: nil)
        XCTAssertNil(relations.relation(of: "g"))
    }

    func testMergingKeepsTheKeptPersonsRelationOrTakesTheOther() {
        let start = PersonRelations()
            .setting(.kind(.partner), for: "old")
            .setting(.kind(.friend), for: "kept")
        let keptOwn = start.merging(sourceID: "old", into: "kept")
        XCTAssertEqual(keptOwn.relation(of: "kept"), .kind(.friend))
        XCTAssertNil(keptOwn.relation(of: "old"))
        let tookOther = start.merging(sourceID: "old", into: "new")
        XCTAssertEqual(tookOther.relation(of: "new"), .kind(.partner))
        XCTAssertEqual(tookOther.personID(for: .partner), "new")
        XCTAssertEqual(start.merging(sourceID: "kept", into: "kept"), start)
    }

    func testStoredFormRoundTripsAndGonePeopleAreDropped() {
        let relations = PersonRelations()
            .setting(.kind(.me), for: "a")
            .setting(.custom("室友"), for: "b")
        XCTAssertEqual(relations.stored, ["a": "me", "b": "text:室友"])
        XCTAssertEqual(PersonRelations(stored: relations.stored), relations)
        XCTAssertEqual(PersonRelations(stored: ["a": "me", "x": "nonsense"]), PersonRelations().setting(.kind(.me), for: "a"))
        XCTAssertEqual(relations.keeping(only: ["b"]).stored, ["b": "text:室友"])
    }

    func testMeComesFirstThenTheSweetheartThenEveryoneElse() {
        let relations = PersonRelations()
            .setting(.kind(.partner), for: "her")
            .setting(.kind(.me), for: "him")
            .setting(.kind(.mother), for: "mum")
        XCTAssertEqual(relations.rank(of: "him"), 0)
        XCTAssertEqual(relations.rank(of: "her"), 1)
        XCTAssertEqual(relations.rank(of: "mum"), 2)
        XCTAssertEqual(relations.rank(of: "stranger"), 2)
    }

    // MARK: - The name next to what each person writes

    func testTheAuthorNameFollowsTheMarkedPersonAndComesBack() {
        typealias State = AuthorNameMirror.State
        // Nobody marked: the setting is left as it is.
        XCTAssertEqual(AuthorNameMirror.next(State(value: "宝宝", saved: nil), taggedName: nil), State(value: "宝宝", saved: nil))
        // Marked: the person's name, and the typed one put aside.
        var state = AuthorNameMirror.next(State(value: "宝宝", saved: nil), taggedName: " 小雨 ")
        XCTAssertEqual(state, State(value: "小雨", saved: "宝宝", mirrored: "小雨"))
        // Renamed: follows, still remembering what was typed before.
        state = AuthorNameMirror.next(state, taggedName: "宝贝")
        XCTAssertEqual(state, State(value: "宝贝", saved: "宝宝", mirrored: "宝贝"))
        // Unmarked: the typed name comes back.
        state = AuthorNameMirror.next(state, taggedName: nil)
        XCTAssertEqual(state, State(value: "宝宝", saved: nil))
        // Nothing was typed before: nothing comes back.
        state = AuthorNameMirror.next(State(value: nil, saved: nil), taggedName: "maple")
        XCTAssertEqual(state, State(value: "maple", saved: "", mirrored: "maple"))
        XCTAssertEqual(AuthorNameMirror.next(state, taggedName: "  "), State(value: nil, saved: nil))
    }

    func testANameTypedElsewhereWinsUntilThePersonChanges() {
        typealias State = AuthorNameMirror.State
        // A memory book's name field changed the setting while "小雨" is marked.
        var state = State(value: "Rain", saved: "宝宝", mirrored: "小雨")
        state = AuthorNameMirror.next(state, taggedName: "小雨")
        XCTAssertEqual(state.value, "Rain", "Nothing new about the person: the typed name stands")
        // Unmarked: the typed name stays too, it was the last change.
        XCTAssertEqual(AuthorNameMirror.next(state, taggedName: nil), State(value: "Rain", saved: nil))
        // Renamed in the photos: that is the newer change.
        XCTAssertEqual(AuthorNameMirror.next(state, taggedName: "小雨点").value, "小雨点")
    }

    // MARK: - Who a face looks like

    func testTheClosestPeopleComeFirstLeavingOutRejectedOnes() {
        let centres: [String: [Double]] = [
            "anna": FaceSuggestions.centre(of: [[1, 0, 0], [0.9, 0.1, 0]]),
            "ben": FaceSuggestions.centre(of: [[0, 1, 0]]),
            "cleo": FaceSuggestions.centre(of: [[0.6, 0.6, 0.2]]),
            "dan": FaceSuggestions.centre(of: [[0, 0, 1]]),
            "odd": [1, 0],
        ]
        let face: [Float] = [0.95, 0.2, 0.05]
        XCTAssertEqual(FaceSuggestions.closest(to: face, centres: centres, limit: 3), ["anna", "cleo", "ben"])
        XCTAssertEqual(FaceSuggestions.closest(to: face, centres: centres, excluding: ["anna"], limit: 2), ["cleo", "ben"])
        XCTAssertEqual(FaceSuggestions.closest(to: face, centres: centres, limit: 10).count, 4, "A centre of another size is left out")
        XCTAssertEqual(FaceSuggestions.closest(to: face, centres: centres, limit: 0), [])
        XCTAssertEqual(FaceSuggestions.closest(to: [], centres: centres, limit: 3), [])
        XCTAssertEqual(FaceSuggestions.centre(of: []), [])
    }
}

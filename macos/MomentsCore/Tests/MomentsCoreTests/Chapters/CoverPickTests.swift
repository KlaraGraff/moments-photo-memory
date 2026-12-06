import Foundation
import XCTest
@testable import MomentsCore

/// Picking a chapter's cover: which photos are looked at, the short list,
/// what the book remembers, and the question put to the AI. All photos are
/// made up.
final class CoverPickTests: XCTestCase {
    private func wide(_ id: String, favorite: Bool = false, memory: Bool = false, us: Int = 0) -> CoverPhoto {
        CoverPhoto(id: id, width: 4_000, height: 3_000, isFavorite: favorite, hasMemory: memory, ourPeople: us)
    }

    private func tall(_ id: String) -> CoverPhoto {
        CoverPhoto(id: id, width: 3_000, height: 4_000)
    }

    private func look(_ aesthetics: Double?, sharpness: Double? = 500, utility: Bool = false) -> CoverLook {
        CoverLook(aesthetics: aesthetics, isUtility: utility, sharpness: sharpness)
    }

    // MARK: What is looked at

    func testOnlyStillsThatAreNotScreenshotsAreLookedAt() {
        let photos: [CoverPhoto] = [
            wide("a"),
            CoverPhoto(id: "clip", width: 1_920, height: 1_080, isVideo: true),
            CoverPhoto(id: "screen", width: 2_000, height: 1_000, isScreenshot: true),
            wide("b"),
        ]
        XCTAssertEqual(CoverRanking.toLookAt(photos).map(\.id), ["a", "b"])
    }

    func testTallPhotosAreLeftOutOnlyWhenThereAreEnoughWideOnes() {
        let few: [CoverPhoto] = [wide("w1"), tall("t1"), wide("w2")]
        XCTAssertEqual(CoverRanking.toLookAt(few).map(\.id), ["w1", "t1", "w2"])
        let many: [CoverPhoto] = (0..<12).map { (index: Int) -> CoverPhoto in wide("w\(index)") } + [tall("t")]
        XCTAssertFalse(CoverRanking.toLookAt(many).contains { $0.id == "t" })
    }

    func testSquarePhotosCountAsWide() {
        XCTAssertFalse(CoverPhoto(id: "s", width: 3_000, height: 3_000).isTall)
        XCTAssertFalse(CoverPhoto(id: "s", width: 3_000, height: 3_100).isTall)
        XCTAssertTrue(CoverPhoto(id: "t", width: 3_000, height: 3_300).isTall)
        XCTAssertFalse(CoverPhoto(id: "unknown").isTall)
    }

    func testABigChapterIsSampledWithMarkedPhotosFirstAndSpreadOverTime() {
        var photos: [CoverPhoto] = (0..<300).map { (index: Int) -> CoverPhoto in wide("p\(index)") }
        photos[250] = wide("p250", favorite: true)
        photos[7] = wide("p7", memory: true)
        photos[133] = wide("p133", us: 2)
        let looked: [CoverPhoto] = CoverRanking.toLookAt(photos, limit: 40)
        XCTAssertEqual(looked.count, 40)
        let ids: [String] = looked.map(\.id)
        XCTAssertTrue(ids.contains("p250"))
        XCTAssertTrue(ids.contains("p7"))
        XCTAssertTrue(ids.contains("p133"))
        XCTAssertTrue(ids.contains("p0"), "the start of the chapter")
        XCTAssertTrue(ids.contains("p299"), "the end of the chapter")
        // In chapter order.
        let order: [Int] = ids.map { (id: String) -> Int in Int(id.dropFirst())! }
        XCTAssertEqual(order, order.sorted())
    }

    // MARK: The short list

    func testTheBestLookingPhotoComesFirst() {
        let photos: [CoverPhoto] = [wide("plain"), wide("lovely"), wide("ok")]
        let looks: [String: CoverLook] = ["plain": look(-0.2), "lovely": look(0.6), "ok": look(0.1)]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["lovely", "ok", "plain"])
    }

    func testWhatThePersonDidWithAPhotoLiftsIt() {
        let photos: [CoverPhoto] = [wide("pretty"), wide("us", us: 2), wide("written", memory: true), wide("heart", favorite: true)]
        let looks: [String: CoverLook] = ["pretty": look(0.5), "us": look(0.3), "written": look(0.3), "heart": look(0.32)]
        let list: [String] = CoverRanking.shortlist(photos, looks: looks)
        XCTAssertEqual(list.first, "heart")
        XCTAssertEqual(list.last, "pretty")
    }

    func testReceiptsAndBlurryPhotosAreLeftOut() {
        let photos: [CoverPhoto] = [wide("receipt"), wide("blurry"), wide("good"), wide("fine")]
        let looks: [String: CoverLook] = [
            "receipt": look(0.9, utility: true),
            "blurry": look(0.8, sharpness: 4),
            "good": look(0.4, sharpness: 800),
            "fine": look(0.2, sharpness: 600),
        ]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["good", "fine"])
    }

    func testASoftChapterKeepsItsPhotos() {
        // Every photo is soft (a night out): nothing is called blurry
        // against the others, and the best still wins.
        let photos: [CoverPhoto] = [wide("a"), wide("b"), wide("c")]
        let looks: [String: CoverLook] = ["a": look(0.1, sharpness: 9), "b": look(0.3, sharpness: 8), "c": look(0.2, sharpness: 10)]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["b", "c", "a"])
    }

    func testTallPhotosAreLeftOutWhileWideOnesRemain() {
        let photos: [CoverPhoto] = [tall("tall"), wide("wide")]
        let looks: [String: CoverLook] = ["tall": look(0.9), "wide": look(0.1)]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["wide"])
        XCTAssertEqual(CoverRanking.shortlist([tall("tall")], looks: looks), ["tall"])
    }

    func testOnlyUtilityImagesStillGiveACover() {
        let photos: [CoverPhoto] = [wide("ticket"), wide("menu")]
        let looks: [String: CoverLook] = ["ticket": look(0.1, utility: true), "menu": look(0.3, utility: true)]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["menu", "ticket"])
    }

    func testWithoutAestheticsSharpnessDecides() {
        let photos: [CoverPhoto] = [wide("soft"), wide("sharp"), wide("middle")]
        let looks: [String: CoverLook] = ["soft": look(nil, sharpness: 100), "sharp": look(nil, sharpness: 900), "middle": look(nil, sharpness: 400)]
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: looks), ["sharp", "middle", "soft"])
    }

    func testTheShortListHoldsTwelveAndSkipsPhotosWithoutALook() {
        let photos: [CoverPhoto] = (0..<20).map { (index: Int) -> CoverPhoto in wide("p\(index)") }
        var looks: [String: CoverLook] = [:]
        for index in 0..<19 { looks["p\(index)"] = look(Double(index) / 20) }
        let list: [String] = CoverRanking.shortlist(photos, looks: looks)
        XCTAssertEqual(list.count, 12)
        XCTAssertEqual(list.first, "p18")
        XCTAssertFalse(list.contains("p19"))
        XCTAssertEqual(CoverRanking.shortlist(photos, looks: [:]), [])
    }

    // MARK: The book

    func testANewChapterNeedsAPickAndAHandChosenCoverNever() {
        let book = ChapterCoverBook()
        XCTAssertTrue(book.needsPick("trip", photoIDs: ["a", "b"], chosenByHand: false))
        XCTAssertFalse(book.needsPick("trip", photoIDs: ["a", "b"], chosenByHand: true))
        XCTAssertFalse(book.needsPick("trip", photoIDs: [], chosenByHand: false))
    }

    func testOnlyNewPhotosOrAGoneCoverPickAgain() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["b", "a"], for: "trip", photoIDs: ["a", "b", "c"])
        XCTAssertFalse(book.needsPick("trip", photoIDs: ["c", "b", "a"], chosenByHand: false), "same photos in another order")
        XCTAssertTrue(book.needsPick("trip", photoIDs: ["a", "b", "c", "d"], chosenByHand: false), "a new photo")
        XCTAssertTrue(book.needsPick("trip", photoIDs: ["a", "b", "d"], chosenByHand: false), "one in, one out")
        XCTAssertFalse(book.needsPick("trip", photoIDs: ["a", "b"], chosenByHand: false), "only taken out")
        XCTAssertTrue(book.needsPick("trip", photoIDs: ["a", "c"], chosenByHand: false), "the cover itself is gone")
        XCTAssertFalse(book.needsPick("trip", photoIDs: ["a", "b", "c", "d"], chosenByHand: true), "a cover chosen by hand stays")
    }

    func testPhotosComingInAfterSomeWereTakenOutAreStillNew() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a"], for: "trip", photoIDs: ["a", "b", "c", "d"])
        book.settle("trip", photoIDs: ["a", "b"])
        XCTAssertTrue(book.needsPick("trip", photoIDs: ["a", "b", "e"], chosenByHand: false))
    }

    func testTheAIIsAskedOnceAndItsChoiceStaysWhileItIsShortListed() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a", "b", "c"], for: "trip", photoIDs: ["a", "b", "c"])
        XCTAssertTrue(book.needsAI("trip", setup: "model"))
        book.recordAI(choice: "c", for: "trip")
        XCTAssertEqual(book.picks["trip"]?.itemID, "c")
        XCTAssertFalse(book.needsAI("trip", setup: "model"))
        // New photos: the device looks again; the AI's choice is still on
        // the list, so it stays, and the AI is not asked again.
        XCTAssertEqual(book.record(shortlist: ["d", "a", "c"], for: "trip", photoIDs: ["a", "b", "c", "d"]), "c")
        XCTAssertFalse(book.needsAI("trip", setup: "model"))
        // Off the list: the device's first choice.
        XCTAssertEqual(book.record(shortlist: ["d", "a", "e"], for: "trip", photoIDs: ["a", "b", "c", "d", "e"]), "d")
        XCTAssertFalse(book.needsAI("trip", setup: "model"))
    }

    func testAnAnswerOffTheListKeepsTheDevicesChoice() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a", "b"], for: "trip", photoIDs: ["a", "b"])
        book.recordAI(choice: "zzz", for: "trip")
        XCTAssertEqual(book.picks["trip"]?.itemID, "a")
        XCTAssertEqual(book.picks["trip"]?.askedAI, true)
    }

    func testAOnePhotoListAndARefusedSetupAreNotAsked() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a"], for: "one", photoIDs: ["a"])
        XCTAssertFalse(book.needsAI("one", setup: "model"))
        book.record(shortlist: ["a", "b"], for: "two", photoIDs: ["a", "b"])
        book.refusedSetup = "model"
        XCTAssertFalse(book.needsAI("two", setup: "model"))
        XCTAssertTrue(book.needsAI("two", setup: "another model"))
    }

    func testTheBookRoundTripsAndPrunes() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a", "b"], for: "kept", photoIDs: ["a", "b"])
        book.record(shortlist: ["x"], for: "gone", photoIDs: ["x"])
        book.focus["a"] = CoverFocus(x: 0.3, y: 0.7)
        book.focus["x"] = CoverFocus(x: 0.5, y: 0.5)
        book.refusedSetup = "setup"
        XCTAssertEqual(ChapterCoverBook.decode(book.encoded()), book)
        book.markSeen("kept", day: 100)
        book.markSeen("gone", day: 100)
        XCTAssertTrue(book.prune(keeping: ["kept"], covers: ["a"], today: 100 + ChapterCoverBook.keepDays))
        XCTAssertEqual(Array(book.picks.keys), ["kept"])
        XCTAssertEqual(Array(book.focus.keys), ["a"])
        XCTAssertEqual(ChapterCoverBook.decode("not json"), ChapterCoverBook())
        XCTAssertEqual(ChapterCoverBook.decode(nil), ChapterCoverBook())
    }

    func testAChapterMissingFromAShelfStillBeingBuiltKeepsItsPick() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a", "b"], for: "trip", photoIDs: ["a", "b"])
        XCTAssertTrue(book.markSeen("trip", day: 100))
        XCTAssertFalse(book.markSeen("trip", day: 100), "once a day")
        book.recordAI(choice: "b", for: "trip")
        book.focus["b"] = CoverFocus(x: 0.4, y: 0.4)
        // The shelf is empty or half built: the pick, the note that the AI
        // was asked and its cover's crop all stay.
        XCTAssertFalse(book.prune(keeping: [], covers: [], today: 101))
        XCTAssertEqual(book.picks["trip"]?.itemID, "b")
        XCTAssertEqual(book.picks["trip"]?.askedAI, true)
        XCTAssertNotNil(book.focus["b"])
        XCTAssertFalse(book.needsAI("trip", setup: "model"))
        // Re-picking keeps the day it was seen.
        book.record(shortlist: ["b", "c"], for: "trip", photoIDs: ["a", "b", "c"])
        XCTAssertEqual(book.picks["trip"]?.seen, 100)
    }

    func testOnlyACountChangeIsSettled() {
        var book = ChapterCoverBook()
        book.record(shortlist: ["a", "b"], for: "trip", photoIDs: ["a", "b", "c"])
        XCTAssertFalse(book.settle("trip", photoIDs: ["a", "b", "c"]))
        XCTAssertTrue(book.settle("trip", photoIDs: ["a", "b"]))
        XCTAssertEqual(book.picks["trip"]?.photoCount, 2)
    }

    func testFocusStaysInsideThePicture() {
        XCTAssertEqual(CoverFocus(x: -1, y: 2), CoverFocus(x: 0, y: 1))
    }

    func testTheDigestIgnoresOrderAndTellsSetsApart() {
        XCTAssertEqual(ChapterCoverBook.digest(of: ["a", "b"]), ChapterCoverBook.digest(of: ["b", "a"]))
        XCTAssertNotEqual(ChapterCoverBook.digest(of: ["ab"]), ChapterCoverBook.digest(of: ["a", "b"]))
    }

    // MARK: The question

    func testThePromptCarriesTheMemoriesAndNothingElse() {
        let prompt = CoverPrompt.make(photoCount: 3, memories: [
            CoverPrompt.Memory(text: "The day it snowed"),
            CoverPrompt.Memory(text: "Our bench\nby the lake", photo: 2),
        ])
        XCTAssertEqual(prompt.count, 3)
        XCTAssertTrue(prompt.question.contains("- On photo 2: Our bench by the lake"))
        XCTAssertTrue(prompt.question.contains("- The day it snowed"))
        let bench: Range<String.Index>? = prompt.question.range(of: "Our bench")
        let snow: Range<String.Index>? = prompt.question.range(of: "The day it snowed")
        XCTAssertLessThan(bench!.lowerBound, snow!.lowerBound, "memories on short-listed photos come first")
        XCTAssertTrue(prompt.question.contains("from 1 to 3"))
        XCTAssertTrue(CoverPrompt.make(photoCount: 2, memories: []).question.contains("Nothing was written"))
    }

    func testLongMemoriesAreCut() {
        let long = String(repeating: "x", count: 2_000)
        let lines: [String] = CoverPrompt.lines(for: Array(repeating: CoverPrompt.Memory(text: long), count: 1) + (0..<30).map { (index: Int) -> CoverPrompt.Memory in
            CoverPrompt.Memory(text: String(repeating: "y", count: 500) + "\(index)")
        })
        XCTAssertLessThanOrEqual(lines.first!.count, CoverPrompt.memoryLimit + 4)
        XCTAssertLessThanOrEqual(lines.reduce(0) { $0 + $1.count }, CoverPrompt.memoryBudget + lines.count * 4)
    }

    func testTheAnswerIsRead() {
        let prompt = CoverPrompt.make(photoCount: 4, memories: [])
        XCTAssertEqual(prompt.parse("{\"photo\": 3}"), 2)
        XCTAssertEqual(prompt.parse("Sure! {\"photo\": \"1\"}"), 0)
        XCTAssertEqual(prompt.parse("Photo 4 is the one."), 3)
        XCTAssertNil(prompt.parse("{\"photo\": 9}"))
        XCTAssertNil(prompt.parse("{\"photo\": 0}"))
        XCTAssertNil(prompt.parse("none of them"))
    }

    func testTheRequestsCarryNumberedThumbnails() throws {
        let prompt = CoverPrompt.make(photoCount: 2, memories: [CoverPrompt.Memory(text: "hello")])
        let jpegs: [Data] = [Data([0xff, 0xd8, 0x01]), Data([0xff, 0xd8, 0x02])]
        let anthropic: [String: Any] = prompt.anthropicBody(model: "m", jpegs: jpegs, effortLow: true, fallbacks: false)
        let messages = try XCTUnwrap(anthropic["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        let images = content.filter { $0["type"] as? String == "image" }
        XCTAssertEqual(images.count, 2)
        let source = try XCTUnwrap(images[1]["source"] as? [String: Any])
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, jpegs[1].base64EncodedString())
        XCTAssertEqual(content.compactMap { $0["text"] as? String }.filter { $0.hasPrefix("Photo ") }, ["Photo 1:", "Photo 2:"])
        let output = try XCTUnwrap(anthropic["output_config"] as? [String: Any])
        XCTAssertEqual(output["effort"] as? String, "low")
        // Structured outputs turn down number bounds in the schema.
        let schemaText = String(decoding: try JSONSerialization.data(withJSONObject: prompt.responseSchema), as: UTF8.self)
        XCTAssertFalse(schemaText.contains("minimum"))
        XCTAssertFalse(schemaText.contains("maximum"))
        XCTAssertNil(anthropic["fallbacks"])
        XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: anthropic))

        let openAI: [String: Any] = prompt.openAIBody(model: "m", jpegs: jpegs)
        let chat = try XCTUnwrap(openAI["messages"] as? [[String: Any]])
        XCTAssertEqual(chat.first?["role"] as? String, "system")
        let parts = try XCTUnwrap(chat.last?["content"] as? [[String: Any]])
        let urls: [String] = parts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }
        XCTAssertEqual(urls, jpegs.map { "data:image/jpeg;base64," + $0.base64EncodedString() })
        XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: openAI))
    }
}

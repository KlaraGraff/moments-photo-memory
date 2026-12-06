import CoreGraphics
import Foundation
import MomentsCore
import Observation
import SwiftData

// MARK: - Storage

/// The cover picker's book (`ChapterCoverBook`): the cover it picked for
/// each chapter and what it needs to pick again only when it should. Kept
/// with the library's decisions on this Mac, so it travels with backups;
/// never synced (each Mac picks its own).
enum ChapterCoverStore {
    static let key = "moments.chapters.coverPicks"

    static func book(defaults: any DecisionStore = TripAssignmentLocks.store) -> ChapterCoverBook {
        ChapterCoverBook.decode(defaults.string(forKey: key))
    }

    static func save(_ book: ChapterCoverBook, defaults: any DecisionStore = TripAssignmentLocks.store) {
        defaults.set(book.encoded(), forKey: key)
    }

    /// Each chapter's cover by chapter id: the one chosen by hand, else the
    /// one picked. A cover that has left its chapter is dropped where the
    /// covers are shown (`TripShelfView`).
    static func covers(chosen: [String: String], picked: [String: String]) -> [String: String] {
        picked.merging(chosen) { (_: String, hand: String) -> String in hand }
    }
}

// MARK: - Asking the person's AI

/// The cloud model the person set up, asked once per chapter which of the
/// short-listed photos should be its cover (AGENTS.md › Privacy › Chapter
/// covers). Only when AI is on and set to a cloud model: Apple's on-device
/// model reads no pictures, and choosing it means nothing goes out.
enum ChapterCoverAI {
    struct Asker {
        /// Which setup answers, without its key: a setup that turned cover
        /// requests down is not asked again until it changes.
        let setup: String
        let ask: (CoverPrompt, [Data]) async throws -> String
    }

    enum Failure: Error, Equatable {
        /// The setup turned the request down for good: a refused key, a
        /// model that takes no pictures, an address that is not there.
        case refused
        /// Offline, busy or a passing fault: try again on a later pass.
        case later
    }

    static func asker(settings: AISettings = .load(), apiKey: (CloudProvider) -> String? = AIKeychain.key(for:)) -> Asker? {
        guard settings.enabled, settings.engine == .cloud,
              let call = CloudModelCall.make(settings: settings, apiKey: apiKey) else { return nil }
        let setup: String = ChapterCoverBook.digest(of: [call.isAnthropic ? "anthropic" : "openai", call.url.absoluteString, call.model])
        return Asker(setup: setup) { (prompt: CoverPrompt, jpegs: [Data]) async throws -> String in
            try await send(prompt, jpegs: jpegs, call: call)
        }
    }

    /// The request for `call`, carrying the prompt and the thumbnails.
    static func request(_ prompt: CoverPrompt, jpegs: [Data], call: CloudModelCall) throws -> URLRequest {
        var request = URLRequest(url: call.url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        let body: [String: Any]
        if call.isAnthropic {
            let known: ClaudeModel? = ClaudeModel(rawValue: call.model)
            let fallbacks: Bool = known?.supportsServerFallback == true
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.setValue(call.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            if fallbacks { request.setValue(ClaudeOrganizer.fallbackBeta, forHTTPHeaderField: "anthropic-beta") }
            body = prompt.anthropicBody(model: call.model, jpegs: jpegs, effortLow: known != nil, fallbacks: fallbacks)
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(call.apiKey)", forHTTPHeaderField: "Authorization")
            body = prompt.openAIBody(model: call.model, jpegs: jpegs)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func send(_ prompt: CoverPrompt, jpegs: [Data], call: CloudModelCall) async throws -> String {
        let object: [String: Any]
        do {
            object = try await CloudHTTP.send(try request(prompt, jpegs: jpegs, call: call), session: .shared)
        } catch let error as NoteOrganizerError {
            throw failure(error)
        }
        if call.isAnthropic {
            let blocks = object["content"] as? [[String: Any]] ?? []
            return blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        }
        let choices = object["choices"] as? [[String: Any]] ?? []
        return (choices.first?["message"] as? [String: Any])?["content"] as? String ?? ""
    }

    /// A status that will not change by asking again turns the setup down;
    /// anything else waits for a later pass.
    static func failure(_ error: NoteOrganizerError) -> Failure {
        if case let .http(status, _) = error, [400, 401, 403, 404, 413, 415, 422].contains(status) { return .refused }
        return .later
    }
}

// MARK: - Picking

/// Picks the cover of each chapter nobody chose one for (owner,
/// 2026-12-06): the device looks at up to `CoverRanking.lookLimit` of the
/// chapter's photos on thumbnails already here, keeps a short list, and
/// shows its first choice; with AI on and a cloud model set up, that model
/// then chooses from the list, once per chapter. Looks again only when
/// photos come into a chapter. Reads the chapter's photo models on the main
/// thread within the shared turn budget; thumbnails and Vision work off it.
/// Shared by the Mac and the iPhone: each passes its own thumbnails.
@MainActor
@Observable
final class ChapterCoverRunner {
    /// Thumbnails are read at the size of the cards' prints, so the disk
    /// cache often has them already.
    static let lookWidth = 400
    static let lookHeight = 320

    /// UI tests keep the covers they expect, unless a test asks for this.
    static var isOn: Bool {
        let arguments: [String] = ProcessInfo.processInfo.arguments
        guard !UnitTestHostDelegate.isUnitTestHost else { return false }
        return !arguments.contains("-MomentsUITesting") || arguments.contains("-MomentsUITestCoverPicks")
    }

    /// What the runner reads and writes through; tests pass their own.
    struct Tools {
        /// A photo's thumbnail from images already on the device, at about
        /// `lookWidth` × `lookHeight`; never downloaded.
        var thumbnail: (MediaItem) async -> CGImage?
        var decisions: any DecisionStore = TripAssignmentLocks.store
        var look: @Sendable (CGImage) -> CoverLook = { (image: CGImage) -> CoverLook in ChapterCoverLooks.look(at: image) }
        var focus: @Sendable (CGImage) -> CoverFocus? = { (image: CGImage) -> CoverFocus? in ChapterCoverLooks.focus(of: image) }
        var asker: () -> ChapterCoverAI.Asker? = { ChapterCoverAI.asker() }
    }

    private let tools: Tools
    /// Passes started, so a pass that was cancelled leaves the newer one alone.
    private var pass = 0
    /// The book every pass works on, in memory, so a pass cut short (the
    /// chapters changed) and the next one never write over each other.
    private var book: ChapterCoverBook?
    /// What was last written, to notice a book changed elsewhere (a
    /// restored backup) and to save only what changed.
    private var saved: ChapterCoverBook?
    private var lastSave: ContinuousClock.Instant?
    /// Chapters whose question to the AI is on its way.
    private var asking: Set<String> = []

    init(tools: Tools) {
        self.tools = tools
    }

    /// The photos "me" and the sweetheart are in, from the people index.
    nonisolated static func ourPhotos(index: PeopleFaceIndex, relations: PersonRelations) -> (mine: Set<String>, theirs: Set<String>) {
        let mine: Set<String> = relations.personID(for: .me).map { index.photoIDs(personID: $0) } ?? []
        let theirs: Set<String> = relations.personID(for: .partner).map { index.photoIDs(personID: $0) } ?? []
        return (mine, theirs)
    }

    /// Writes the book when it changed: at once with `now`, otherwise at
    /// most every two seconds, so a first pass over many chapters redraws
    /// the cards now and then rather than after every chapter.
    private func save(now: Bool) {
        guard let book, book != saved else { return }
        let clock = ContinuousClock()
        if !now, let lastSave, clock.now - lastSave < .seconds(2) { return }
        ChapterCoverStore.save(book, defaults: tools.decisions)
        saved = book
        lastSave = clock.now
    }

    /// Picks what needs picking among `chapters` and asks the AI what needs
    /// asking. `chosen` are the covers chosen by hand, by chapter id;
    /// `ourPhotos` the photos "me" and the sweetheart are in (`ourPhotos(index:relations:)`);
    /// `askAI` is false while an import is still bringing photos in, so the
    /// one question is asked about the whole chapter.
    func run(
        chapters: [TimelineTrip],
        chosen: [String: String],
        itemByID: [String: MediaItem],
        memories: [CollectionMemory],
        ourPhotos: (mine: Set<String>, theirs: Set<String>) = ([], []),
        context: ModelContext?,
        askAI: Bool
    ) async {
        pass &+= 1
        let current: Int = pass
        let stored: ChapterCoverBook = ChapterCoverStore.book(defaults: tools.decisions)
        if book == nil || stored != saved {
            book = stored
            saved = stored
        }
        defer { save(now: true) }
        let live: [TimelineTrip] = chapters.filter { (trip: TimelineTrip) -> Bool in !trip.isUnsorted && !trip.orderedItems.isEmpty }
        let favorites: Set<String> = context.map(Self.favoriteIDs) ?? []
        let asker: ChapterCoverAI.Asker? = askAI ? tools.asker() : nil
        func stopped() -> Bool { Task.isCancelled || pass != current }

        var shownCovers: Set<String> = []
        for trip in live {
            guard !stopped(), var book else { break }
            let ids: [String] = trip.orderedItems.map(\.id)
            let handID: String? = chosen[trip.id].flatMap { (id: String) -> String? in ids.contains(id) ? id : nil }
            var images: [String: CGImage] = [:]
            if book.needsPick(trip.id, photoIDs: ids, chosenByHand: handID != nil) {
                let photos: [CoverPhoto] = await Self.photos(of: trip, itemByID: itemByID, mine: ourPhotos.mine, theirs: ourPhotos.theirs, favorites: favorites)
                guard !stopped() else { break }
                let looked: [CoverPhoto] = CoverRanking.toLookAt(photos)
                for photo in looked where !stopped() {
                    guard let item = itemByID[photo.id] else { continue }
                    if let image = await tools.thumbnail(item) { images[photo.id] = image }
                }
                guard !stopped() else { break }
                let look = tools.look
                let pairs: [(String, CGImage)] = images.map { ($0.key, $0.value) }
                let looks: [String: CoverLook] = await Task.detached(priority: .utility) { () -> [String: CoverLook] in
                    var looks: [String: CoverLook] = [:]
                    for (id, image) in pairs where !Task.isCancelled { looks[id] = look(image) }
                    return looks
                }.value
                guard !stopped(), var latest = self.book else { break }
                let list: [String] = CoverRanking.shortlist(looked, looks: looks)
                if latest.record(shortlist: list, for: trip.id, photoIDs: ids) == nil {
                    // Nothing to look at (no stills, no thumbnails): the
                    // usual first photo stays, and nothing is remembered.
                    latest.picks[trip.id] = nil
                }
                self.book = latest
            } else if handID == nil {
                book.settle(trip.id, photoIDs: ids)
                self.book = book
            }

            if handID == nil, let asker, !asking.contains(trip.id),
               let pick = self.book?.picks[trip.id], self.book?.needsAI(trip.id, setup: asker.setup) == true {
                asking.insert(trip.id)
                let answer: Answer? = await ask(asker, about: trip, pick: pick, images: images, itemByID: itemByID, memories: memories)
                asking.remove(trip.id)
                // Kept even when this pass was cut short meanwhile: the AI
                // is asked once.
                switch answer {
                case .chose(let id)?:
                    self.book?.recordAI(choice: id, for: trip.id)
                    save(now: true)
                case .refused?:
                    self.book?.refusedSetup = asker.setup
                    save(now: true)
                case .later?, nil:
                    break
                }
                guard !stopped() else { break }
            }

            // Where to crop the cover shown, chosen by hand or picked.
            if let cover = handID ?? self.book?.picks[trip.id]?.itemID {
                shownCovers.insert(cover)
                if self.book?.focus[cover] == nil, let item = itemByID[cover] {
                    let image: CGImage? = images[cover] ?? (await tools.thumbnail(item))
                    if let image {
                        let focus = tools.focus
                        let found: CoverFocus? = await Task.detached(priority: .utility, operation: { focus(image) }).value
                        // Nothing stands out: the middle, not looked for again.
                        self.book?.focus[cover] = found ?? CoverFocus(x: 0.5, y: 0.5)
                    }
                }
            }
            save(now: false)
        }
        // A pass that saw every chapter forgets the ones that are gone.
        if !stopped() {
            book?.prune(keeping: Set(live.map(\.id)), covers: shownCovers)
        }
    }

    private enum Answer {
        case chose(String?)
        case refused
        case later
    }

    /// Asks the AI to choose from the chapter's short list: its thumbnails
    /// (from this pass, or read again) and the words written on the chapter.
    private func ask(
        _ asker: ChapterCoverAI.Asker,
        about trip: TimelineTrip,
        pick: ChapterCoverBook.Pick,
        images: [String: CGImage],
        itemByID: [String: MediaItem],
        memories: [CollectionMemory]
    ) async -> Answer? {
        var listed: [String] = []
        var shown: [CGImage] = []
        for id in pick.shortlist {
            guard !Task.isCancelled else { return nil }
            var image: CGImage? = images[id]
            if image == nil, let item = itemByID[id] { image = await tools.thumbnail(item) }
            guard let image else { continue }
            listed.append(id)
            shown.append(image)
        }
        guard listed.count > 1 else { return .chose(nil) }
        let jpegs: [Data] = await Task.detached(priority: .utility) { () -> [Data] in
            shown.compactMap { (image: CGImage) -> Data? in ChapterCoverLooks.jpeg(image) }
        }.value
        guard jpegs.count == listed.count else { return .later }
        let number: [String: Int] = Dictionary(uniqueKeysWithValues: listed.enumerated().map { ($0.element, $0.offset + 1) })
        let words: [CoverPrompt.Memory] = Self.words(on: trip, memories: memories).map { (entry: (text: String, photoID: String?)) -> CoverPrompt.Memory in
            CoverPrompt.Memory(text: entry.text, photo: entry.photoID.flatMap { number[$0] })
        }
        let prompt = CoverPrompt.make(photoCount: listed.count, memories: words)
        do {
            let text: String = try await asker.ask(prompt, jpegs)
            return .chose(prompt.parse(text).map { listed[$0] })
        } catch ChapterCoverAI.Failure.refused {
            MomentsLog.notice(.trips, "cover-ai-refused")
            return .refused
        } catch ChapterCoverAI.Failure.later {
            MomentsLog.notice(.trips, "cover-ai-later")
            return .later
        } catch {
            MomentsLog.error(.trips, "cover-ai-failed", error: error)
            return .later
        }
    }

    /// The photos a chapter's cover may come from, as the ranking reads
    /// them. Their models are read on the main thread, a slice at a time.
    private static func photos(
        of trip: TimelineTrip,
        itemByID: [String: MediaItem],
        mine: Set<String>,
        theirs: Set<String>,
        favorites: Set<String>
    ) async -> [CoverPhoto] {
        var photos: [CoverPhoto] = []
        for snapshot in trip.orderedItems {
            if MainThreadTurns.mustWait {
                await MainThreadTurns.waitForBudget()
                if Task.isCancelled { return [] }
            }
            guard let item = itemByID[snapshot.id] else { continue }
            let us: Int = (mine.contains(snapshot.id) ? 1 : 0) + (theirs.contains(snapshot.id) ? 1 : 0)
            photos.append(CoverPhoto(
                id: snapshot.id,
                width: item.width,
                height: item.height,
                isVideo: snapshot.kindRaw == MediaKind.video.rawValue,
                isScreenshot: item.isScreenshot,
                isFavorite: favorites.contains(snapshot.id),
                hasMemory: !snapshot.memories.isEmpty,
                ourPeople: us
            ))
        }
        return photos
    }

    /// The words written on a chapter: on its photos (both people's), its
    /// days and the chapter itself.
    static func words(on trip: TimelineTrip, memories: [CollectionMemory]) -> [(text: String, photoID: String?)] {
        var words: [(text: String, photoID: String?)] = []
        for snapshot in trip.orderedItems {
            for memory in snapshot.memories { words.append((memory.text, snapshot.id)) }
        }
        let days: Set<String> = Set(trip.days.compactMap(\.memoryKey))
        for memory in memories {
            switch memory.scope {
            case .trip where memory.scopeKey == trip.id:
                words.append((memory.text, nil))
            case .day where days.contains(memory.scopeKey):
                words.append((memory.text, nil))
            default:
                break
            }
        }
        return words
    }

    /// The photos this Mac's person gave a heart, in one fetch.
    private static func favoriteIDs(_ context: ModelContext) -> Set<String> {
        let local: String = MomentsAccount.localID
        let descriptor = FetchDescriptor<Favorite>(predicate: #Predicate<Favorite> { $0.isFavorite && $0.accountID == local })
        let rows: [Favorite] = (try? context.fetch(descriptor)) ?? []
        return Set(rows.compactMap(\.mediaID))
    }
}

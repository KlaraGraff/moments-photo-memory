import Foundation

// How a chapter's cover is picked when nobody chose one by hand (owner,
// 2026-12-06): the device looks at the chapter's photos and keeps a short
// list of the best ones; when AI is on with a cloud model, that model then
// chooses one of them, once per chapter (`CoverPrompt`). A cover chosen by
// hand always wins and is never re-picked.

/// One photo of a chapter as the cover picker sees it before looking at
/// any pixels: what the library already knows about it.
public struct CoverPhoto: Equatable, Sendable {
    public var id: String
    /// The size in pixels as stored; 0 when not known.
    public var width: Int
    public var height: Int
    public var isVideo: Bool
    public var isScreenshot: Bool
    public var isFavorite: Bool
    /// Someone wrote a memory on it.
    public var hasMemory: Bool
    /// How many of "me" and the sweetheart are in it: 0, 1 or 2.
    public var ourPeople: Int

    public init(
        id: String,
        width: Int = 0,
        height: Int = 0,
        isVideo: Bool = false,
        isScreenshot: Bool = false,
        isFavorite: Bool = false,
        hasMemory: Bool = false,
        ourPeople: Int = 0
    ) {
        self.id = id
        self.width = width
        self.height = height
        self.isVideo = isVideo
        self.isScreenshot = isScreenshot
        self.isFavorite = isFavorite
        self.hasMemory = hasMemory
        self.ourPeople = ourPeople
    }

    /// Clearly taller than wide. The cover is a wide strip, so a tall photo
    /// would lose most of itself; a square one is fine.
    public var isTall: Bool {
        width > 0 && height * 100 > width * 105
    }

    /// Something the person did with it that says it matters to them.
    var isMarked: Bool { isFavorite || hasMemory || ourPeople > 0 }
}

/// What Vision saw in one photo's thumbnail.
public struct CoverLook: Equatable, Sendable {
    /// Vision's overall aesthetics score, from -1 to 1; nil when this
    /// device could not score it.
    public var aesthetics: Double?
    /// Vision calls it a utility image: a receipt, a document, a screenshot,
    /// a whiteboard. Not a memory to put on a cover.
    public var isUtility: Bool
    /// How sharp it is (the variance of the Laplacian); higher is sharper.
    public var sharpness: Double?

    public init(aesthetics: Double? = nil, isUtility: Bool = false, sharpness: Double? = nil) {
        self.aesthetics = aesthetics
        self.isUtility = isUtility
        self.sharpness = sharpness
    }
}

/// Where the eye goes in a picture, 0 to 1 from its top left: the cover is
/// cropped around it.
public struct CoverFocus: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
    }
}

public enum CoverRanking {
    /// How many photos make the short list the AI chooses from.
    public static let shortlistSize = 12
    /// How many photos of one chapter the device looks at.
    public static let lookLimit = 40

    /// What the person did with a photo counts this much on top of how good
    /// it looks (Vision's score runs from -1 to 1, most photos between -0.3
    /// and 0.6).
    static let favoriteBonus = 0.30
    static let memoryBonus = 0.25
    static let onePersonBonus = 0.20
    static let bothBonus = 0.30

    /// Sharper than this is never called blurry, whatever the rest of the
    /// chapter looks like; below it, a photo is blurry when it is also far
    /// below the chapter's typical sharpness.
    static let blurFloor = 20.0
    static let blurShareOfMedian = 0.25

    /// The photos worth looking at, in chapter order: stills that are not
    /// screenshots, the wide ones (tall ones too when there are too few wide
    /// ones); at most `limit`, the ones the person marked (a heart, a memory,
    /// the two of them) first, then the rest spread over the chapter.
    public static func toLookAt(_ photos: [CoverPhoto], limit: Int = lookLimit) -> [CoverPhoto] {
        guard limit > 0 else { return [] }
        let stills: [CoverPhoto] = photos.filter { (photo: CoverPhoto) -> Bool in !photo.isVideo && !photo.isScreenshot }
        let wideCount: Int = stills.filter { (photo: CoverPhoto) -> Bool in !photo.isTall }.count
        let pool: [CoverPhoto] = wideCount >= shortlistSize ? stills.filter { !$0.isTall } : stills
        guard pool.count > limit else { return pool }
        let marked: [CoverPhoto] = pool.filter(\.isMarked)
        var chosen: Set<String> = Set(spread(marked, count: limit / 2).map(\.id))
        let rest: [CoverPhoto] = pool.filter { !chosen.contains($0.id) }
        chosen.formUnion(spread(rest, count: limit - chosen.count).map(\.id))
        return pool.filter { chosen.contains($0.id) }
    }

    /// `count` of `items`, evenly spread from first to last.
    static func spread<T>(_ items: [T], count: Int) -> [T] {
        guard count > 0 else { return [] }
        guard items.count > count else { return items }
        if count == 1 { return [items[items.count / 2]] }
        return (0..<count).map { (step: Int) -> T in
            items[step * (items.count - 1) / (count - 1)]
        }
    }

    /// The short list, best first. Utility images and blurry photos are
    /// left out, and tall ones while wide ones remain; each is left out only
    /// while something else is left. Photos without a look (no thumbnail)
    /// are not on it.
    public static func shortlist(_ photos: [CoverPhoto], looks: [String: CoverLook], size: Int = shortlistSize) -> [String] {
        var pool: [(photo: CoverPhoto, look: CoverLook)] = photos.compactMap { (photo: CoverPhoto) -> (photo: CoverPhoto, look: CoverLook)? in
            looks[photo.id].map { (photo, $0) }
        }
        guard !pool.isEmpty, size > 0 else { return [] }
        func keep(_ rule: ((photo: CoverPhoto, look: CoverLook)) -> Bool) {
            let kept = pool.filter(rule)
            if !kept.isEmpty { pool = kept }
        }
        keep { !$0.look.isUtility }
        let sharpness: [Double] = pool.compactMap(\.look.sharpness).sorted()
        if !sharpness.isEmpty {
            let median: Double = sharpness[sharpness.count / 2]
            let line: Double = min(blurFloor, median * blurShareOfMedian)
            keep { ($0.look.sharpness ?? .infinity) >= line }
        }
        keep { !$0.photo.isTall }
        let quality: [String: Double] = qualities(pool.map(\.look), ids: pool.map(\.photo.id))
        let scored: [(id: String, score: Double, order: Int)] = pool.enumerated().map { (index: Int, entry: (photo: CoverPhoto, look: CoverLook)) in
            (entry.photo.id, (quality[entry.photo.id] ?? 0) + bonus(entry.photo), index)
        }
        let sorted = scored.sorted { (left, right) -> Bool in
            left.score != right.score ? left.score > right.score : left.order < right.order
        }
        return sorted.prefix(size).map(\.id)
    }

    /// What the person did with the photo, as a score.
    static func bonus(_ photo: CoverPhoto) -> Double {
        var bonus = 0.0
        if photo.isFavorite { bonus += favoriteBonus }
        if photo.hasMemory { bonus += memoryBonus }
        if photo.ourPeople >= 2 {
            bonus += bothBonus
        } else if photo.ourPeople == 1 {
            bonus += onePersonBonus
        }
        return bonus
    }

    /// How good each photo looks: Vision's aesthetics score where this
    /// device gave one; otherwise its sharpness against the others', on
    /// the same scale (-0.3 for the softest to 0.3 for the sharpest).
    static func qualities(_ looks: [CoverLook], ids: [String]) -> [String: Double] {
        var result: [String: Double] = [:]
        let sharpOrder: [String] = zip(ids, looks)
            .compactMap { (id: String, look: CoverLook) -> (String, Double)? in look.sharpness.map { (id, $0) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        var rank: [String: Double] = [:]
        for (index, id) in sharpOrder.enumerated() {
            rank[id] = sharpOrder.count == 1 ? 0 : Double(index) / Double(sharpOrder.count - 1) * 0.6 - 0.3
        }
        for (id, look) in zip(ids, looks) {
            result[id] = look.aesthetics ?? rank[id] ?? 0
        }
        return result
    }
}

/// What the cover picker decided for each chapter, and what it needs to
/// decide again only when it should. Kept with the library's decisions on
/// this device (it is not synced: each device picks its own).
public struct ChapterCoverBook: Codable, Equatable, Sendable {
    public struct Pick: Codable, Equatable, Sendable {
        /// The cover shown while nobody chose one by hand.
        public var itemID: String
        /// The device's short list when it last looked, best first.
        public var shortlist: [String]
        /// The chapter's photos when it last looked: how many, and a digest
        /// of their ids, so new photos can be told from removed ones.
        public var photoCount: Int
        public var digest: String
        /// The person's AI chose `itemID` from the short list.
        public var byAI: Bool
        /// The AI was asked about this chapter, whatever it answered. It is
        /// asked once.
        public var askedAI: Bool
        /// The day (`ChapterCoverBook.day(of:)`) the chapter was last on
        /// the shelf: a chapter missing for a while is forgotten, one that
        /// is only missing while the shelf is still being built is not.
        public var seen: Int?

        public init(itemID: String, shortlist: [String], photoCount: Int, digest: String, byAI: Bool = false, askedAI: Bool = false, seen: Int? = nil) {
            self.itemID = itemID
            self.shortlist = shortlist
            self.photoCount = photoCount
            self.digest = digest
            self.byAI = byAI
            self.askedAI = askedAI
            self.seen = seen
        }
    }

    /// By chapter id.
    public var picks: [String: Pick] = [:]
    /// Where the eye goes in a cover photo, by photo id, for cropping it.
    public var focus: [String: CoverFocus] = [:]
    /// The AI setup that turned a cover request down for good (a key it
    /// refused, a model that takes no pictures): not asked again until the
    /// setup changes.
    public var refusedSetup: String?

    public init() {}

    private enum CodingKeys: String, CodingKey { case picks, focus, refusedSetup }

    /// Reads what it can, so a book from another version keeps what it has
    /// in common.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        picks = (try? container.decodeIfPresent([String: Pick].self, forKey: .picks)) ?? [:]
        focus = (try? container.decodeIfPresent([String: CoverFocus].self, forKey: .focus)) ?? [:]
        refusedSetup = try? container.decodeIfPresent(String.self, forKey: .refusedSetup)
    }

    public static func decode(_ stored: String?) -> ChapterCoverBook {
        guard let data = stored?.data(using: .utf8) else { return ChapterCoverBook() }
        return (try? JSONDecoder().decode(ChapterCoverBook.self, from: data)) ?? ChapterCoverBook()
    }

    public func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The same digest for the same photos in any order.
    public static func digest(of photoIDs: [String]) -> String {
        // FNV-1a over the sorted ids: stable across launches and platforms,
        // unlike Swift's own hashing.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for id in photoIDs.sorted() {
            for byte in id.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            hash ^= 0xff
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// Whether the chapter needs the device to look (again): never while a
    /// cover was chosen by hand; when it has no pick yet, when its pick left
    /// the chapter, or when photos came in since it looked. Photos only
    /// taken out leave the cover as it is.
    public func needsPick(_ chapterID: String, photoIDs: [String], chosenByHand: Bool) -> Bool {
        guard !chosenByHand, !photoIDs.isEmpty else { return false }
        guard let pick = picks[chapterID] else { return true }
        guard photoIDs.contains(pick.itemID) else { return true }
        return photoIDs.count >= pick.photoCount && Self.digest(of: photoIDs) != pick.digest
    }

    /// Notes the chapter's photos without looking again, after some were
    /// taken out, so photos that come in later are still seen as new.
    /// Returns whether anything changed.
    @discardableResult
    public mutating func settle(_ chapterID: String, photoIDs: [String]) -> Bool {
        guard var pick = picks[chapterID], pick.photoCount != photoIDs.count else { return false }
        pick.photoCount = photoIDs.count
        pick.digest = Self.digest(of: photoIDs)
        picks[chapterID] = pick
        return true
    }

    /// Records what the device found and returns the cover: its first
    /// choice, or the AI's earlier choice while that is still on the short
    /// list (the AI is asked once per chapter, so it is not asked about the
    /// new photos).
    @discardableResult
    public mutating func record(shortlist: [String], for chapterID: String, photoIDs: [String]) -> String? {
        guard let first = shortlist.first else { return nil }
        let previous: Pick? = picks[chapterID]
        var pick = Pick(
            itemID: first,
            shortlist: shortlist,
            photoCount: photoIDs.count,
            digest: Self.digest(of: photoIDs),
            askedAI: previous?.askedAI ?? false,
            seen: previous?.seen
        )
        if let previous, previous.byAI, shortlist.contains(previous.itemID) {
            pick.itemID = previous.itemID
            pick.byAI = true
        }
        picks[chapterID] = pick
        return pick.itemID
    }

    /// Whether to ask the AI about this chapter now: it has a short list
    /// of more than one photo, was never asked, and the setup did not turn
    /// cover requests down.
    public func needsAI(_ chapterID: String, setup: String) -> Bool {
        guard let pick = picks[chapterID], !pick.askedAI, pick.shortlist.count > 1 else { return false }
        return refusedSetup != setup
    }

    /// The AI answered (`choice` nil: it named nothing on the list). It is
    /// not asked about this chapter again.
    public mutating func recordAI(choice: String?, for chapterID: String) {
        guard var pick = picks[chapterID] else { return }
        pick.askedAI = true
        if let choice, pick.shortlist.contains(choice) {
            pick.itemID = choice
            pick.byAI = true
        }
        picks[chapterID] = pick
    }

    /// Days since 2001, the unit of `Pick.seen`.
    public static func day(of date: Date) -> Int {
        Int((date.timeIntervalSinceReferenceDate / 86_400).rounded(.down))
    }

    /// Notes that the chapter is on the shelf today. Returns whether that
    /// changed anything (once a day at most).
    @discardableResult
    public mutating func markSeen(_ chapterID: String, day: Int) -> Bool {
        guard var pick = picks[chapterID], pick.seen != day else { return false }
        pick.seen = day
        picks[chapterID] = pick
        return true
    }

    /// How long a chapter missing from the shelf keeps its pick, and with it
    /// the note that the AI was asked about it.
    public static let keepDays = 30

    /// Forgets the chapters not on the shelf (`chapterIDs`) and not seen
    /// for `keepDays`, and the crop of photos that are no longer the cover
    /// of anything kept or shown (`covers`). A shelf still being built, or
    /// a chapter that comes back within the month, loses nothing. Returns
    /// whether anything was dropped.
    @discardableResult
    public mutating func prune(keeping chapterIDs: Set<String>, covers: Set<String>, today: Int) -> Bool {
        let before: (picks: Int, focus: Int) = (picks.count, focus.count)
        picks = picks.filter { (entry: (key: String, value: Pick)) -> Bool in
            chapterIDs.contains(entry.key) || (entry.value.seen ?? today) > today - Self.keepDays
        }
        let kept: Set<String> = covers.union(picks.values.map(\.itemID))
        focus = focus.filter { kept.contains($0.key) }
        return picks.count != before.picks || focus.count != before.focus
    }
}

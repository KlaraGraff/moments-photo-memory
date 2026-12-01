import Foundation

/// The photos Moments hid on its own as screen images (`ScreenImageJudge`),
/// and the ones the person brought back by saying "Not a Screenshot". A
/// brought-back photo is never hidden again, whatever later rules say.
/// Screenshots that Apple Photos marked are not in here: they were never
/// hidden by Moments' own guess.
public struct ScreenImageRecord: Equatable, Sendable {
    /// Hidden by the sweep and not brought back.
    public private(set) var hidden: Set<String>
    /// Brought back by the person; the sweep leaves these alone.
    public private(set) var kept: Set<String>

    public init(hidden: Set<String> = [], kept: Set<String> = []) {
        self.hidden = hidden.subtracting(kept)
        self.kept = kept
    }

    /// Notes photos the sweep hid. Photos the person brought back are not
    /// noted again.
    public mutating func noteHidden<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids where !kept.contains(id) {
            hidden.insert(id)
        }
    }

    /// The person said these are not screenshots.
    public mutating func keep<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids {
            hidden.remove(id)
            kept.insert(id)
        }
    }

    /// Whether the person brought this photo back.
    public func isKept(_ id: String) -> Bool {
        kept.contains(id)
    }

    /// The photos to list as hidden by Moments, in the given order: those
    /// among `screenshotIDs` (photos still hidden as screenshots) that the
    /// sweep hid.
    public func autoHidden(among screenshotIDs: [String]) -> [String] {
        screenshotIDs.filter { (id: String) -> Bool in hidden.contains(id) }
    }

    private struct Stored: Codable {
        var hidden: [String]
        var kept: [String]
    }

    /// JSON with sorted keys and lists, so the same record always reads the same.
    public func encoded() -> String {
        let stored = Stored(hidden: hidden.sorted(), kept: kept.sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stored) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// An empty record for nothing stored or anything unreadable.
    public static func decode(_ string: String?) -> ScreenImageRecord {
        guard let data = string?.data(using: .utf8),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return ScreenImageRecord() }
        return ScreenImageRecord(hidden: Set(stored.hidden), kept: Set(stored.kept))
    }
}

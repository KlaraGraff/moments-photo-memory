import Foundation

/// The question put to the person's AI about one chapter's cover, the
/// requests that carry it, and how its answer is read.
///
/// What goes out is exactly what AGENTS.md › Privacy › Chapter covers
/// allows: the short list's thumbnails, numbered only (the caller hands in
/// JPEGs it re-encoded from images on the device, at most 512 px), and the
/// words written on the chapter. No name, place, date, coordinate, file
/// name or who is in which photo. This is the one file allowed to put an
/// image into a language-model request for it (`IMAGE_SENDERS` in
/// scripts/check_privacy.py).
public struct CoverPrompt: Equatable, Sendable {
    /// A memory written on the chapter: on one of its photos, a day or the
    /// chapter itself.
    public struct Memory: Equatable, Sendable {
        public var text: String
        /// The number (from 1) of the short-listed photo it was written on;
        /// nil when it is on another photo, a day or the chapter.
        public var photo: Int?

        public init(text: String, photo: Int? = nil) {
            self.text = text
            self.photo = photo
        }
    }

    /// The longest thumbnail edge that may be sent.
    public static let maximumPixels = 512
    /// The most memories' characters sent, and per memory.
    static let memoryBudget = 6_000
    static let memoryLimit = 600

    public var system: String
    /// Before the photos.
    public var lead: String
    /// After the photos: the memories and the question.
    public var question: String
    /// How many photos the model chooses from.
    public var count: Int

    public static func make(photoCount: Int, memories: [Memory]) -> CoverPrompt {
        let system = """
        You choose the cover photo for one chapter of a shared photo journal kept by two people. The cover is \
        shown large at the top of the chapter in a wide frame, about three times as wide as it is tall, with the \
        chapter's name over its lower left corner.

        The photos you get were already short-listed on the device for being sharp, well composed and wide. \
        Choose the one that best stands for the chapter as a whole: the place and the feeling of those days, and \
        what the two of them wrote about it. A photo their memories speak about is a strong choice when it also \
        looks good. Prefer one that still reads well cropped to the wide frame, with a clear subject and some \
        calm space at the lower left.

        Reply with JSON only: {"photo": the number of the photo you choose}.
        """
        let lead = photoCount == 1 ? "Here is the short-listed photo." : "Here are the \(photoCount) short-listed photos, numbered."
        var parts: [String] = []
        let written: [String] = lines(for: memories)
        if written.isEmpty {
            parts.append("Nothing was written on this chapter yet.")
        } else {
            parts.append("What they wrote on this chapter:")
            parts += written
        }
        parts.append("")
        parts.append("Which photo should be the cover? Answer with its number, from 1 to \(photoCount).")
        return CoverPrompt(system: system, lead: lead, question: parts.joined(separator: "\n"), count: photoCount)
    }

    /// The memories as lines, those on short-listed photos first, each cut
    /// to `memoryLimit` and all to `memoryBudget` characters.
    static func lines(for memories: [Memory]) -> [String] {
        let ordered: [Memory] = memories.filter { $0.photo != nil } + memories.filter { $0.photo == nil }
        var lines: [String] = []
        var used = 0
        var seen: Set<String> = []
        for memory in ordered {
            var text: String = memory.text
                .split(whereSeparator: \.isNewline)
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert("\(memory.photo ?? 0)|\(text)").inserted else { continue }
            if text.count > memoryLimit { text = String(text.prefix(memoryLimit)) + "…" }
            guard used + text.count <= memoryBudget else { break }
            used += text.count
            lines.append(memory.photo.map { "- On photo \($0): \(text)" } ?? "- \(text)")
        }
        return lines
    }

    /// The JSON schema of the answer. Structured outputs take no number
    /// bounds (a request carrying them is turned down), so the range is in
    /// the description and `parse` checks it.
    public var responseSchema: [String: Any] {
        [
            "type": "object",
            "properties": ["photo": ["type": "integer", "description": "The number of the chosen photo, from 1 to \(count)."]],
            "required": ["photo"],
            "additionalProperties": false,
        ]
    }

    /// Reads the model's answer: the photo's index on the short list (from
    /// 0), or nil when it names none of them.
    public func parse(_ text: String) -> Int? {
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
           let data = String(text[open...close]).data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let value = Self.number(object["photo"]) { return (1...max(1, count)).contains(value) ? value - 1 : nil }
        }
        // A model that ignored the format: the first number in the reply.
        let digits = text.split { !$0.isNumber }.first.flatMap { Int($0) }
        guard let number = digits, (1...max(1, count)).contains(number) else { return nil }
        return number - 1
    }

    /// A whole number given as a number or as text.
    static func number(_ value: Any?) -> Int? {
        switch value {
        case let int as Int: return int
        case let double as Double: return double.rounded() == double ? Int(double) : nil
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    // MARK: Requests

    /// The body for Anthropic's Messages API. `jpegs` are the short list's
    /// thumbnails in order. `effortLow` and `fallbacks` only for the models
    /// the app knows to take them.
    public func anthropicBody(model: String, jpegs: [Data], effortLow: Bool, fallbacks: Bool) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": lead]]
        for (index, jpeg) in jpegs.enumerated() {
            content.append(["type": "text", "text": "Photo \(index + 1):"])
            content.append([
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()],
            ])
        }
        content.append(["type": "text", "text": question])
        var outputConfig: [String: Any] = ["format": ["type": "json_schema", "schema": responseSchema]]
        if effortLow { outputConfig["effort"] = "low" }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 1_000,
            "system": system,
            "messages": [["role": "user", "content": content]],
            "output_config": outputConfig,
        ]
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The body for an OpenAI-compatible chat completions API.
    public func openAIBody(model: String, jpegs: [Data]) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": lead]]
        for (index, jpeg) in jpegs.enumerated() {
            content.append(["type": "text", "text": "Photo \(index + 1):"])
            content.append([
                "type": "image_url",
                "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()],
            ])
        }
        content.append(["type": "text", "text": question])
        return [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": content],
            ],
        ]
    }
}

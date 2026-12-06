import Foundation

/// Why asking an AI service gave no answer, sorted by what the person can do
/// about it. Every caller (organizing a memory, judging a chapter, testing the
/// connection in Settings) reads a failure the same way: from the service's
/// own status and words, as OpenAI, DeepSeek and Anthropic document them, or
/// from the system's network error.
public struct AIFailure: Error, Hashable, Sendable, Codable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// No key, address or model is set up.
        case notSetUp
        /// The on-device model can't run on this Mac now (`detail` says why).
        case unavailable
        /// 401: the key is wrong, revoked or expired.
        case badKey
        /// 402, or a 4xx about the balance: the account has no credit left.
        case noBalance
        /// A 429 (or 4xx) about the quota or a spend limit, not the pace.
        case quotaUsedUp
        /// 403 about where the request comes from: the service doesn't
        /// serve this country or region. A 403 that says nothing more is
        /// read this way too, as Anthropic's and OpenAI's region refusals do.
        case regionNotServed
        /// 403 about the key: it isn't allowed to use this service or model.
        case forbidden
        /// The service has no model by the name asked for.
        case modelNotFound
        /// A 404 or 405 that doesn't name a model: no AI service at that address.
        case addressNotFound
        /// 400, 413 or 422: the service didn't accept the request as sent.
        case badRequest
        /// It answered, but not in the form asked for.
        case badAnswer
        /// The model declined to answer.
        case refused
        /// An http:// address to a domain, which macOS blocks (App Transport Security).
        case insecureAddress
        /// No service could be reached at the address.
        case cannotConnect
        /// This Mac has no network.
        case offline
        /// No answer in time.
        case timedOut
        /// 429 about the pace: too many requests too quickly.
        case rateLimited
        /// 5xx: the service's own trouble.
        case serverError
        /// 503, 529: the service is too busy.
        case overloaded
        /// Anything else; `detail` holds the words.
        case other
    }

    public var kind: Kind
    /// The service's HTTP status, when it answered.
    public var status: Int?
    /// The system's network error code (`NSURLErrorDomain`), when it didn't.
    public var networkCode: Int?
    /// How long the service asked to wait before the next try, in seconds.
    public var retryAfter: Double?
    /// The model the question named, for "no model called …".
    public var model: String?
    /// How long it waited for an answer before giving up, in seconds.
    public var waited: Double?
    /// The service's or the system's own words, short, for "Details".
    public var detail: String

    public init(
        _ kind: Kind,
        status: Int? = nil,
        networkCode: Int? = nil,
        retryAfter: Double? = nil,
        model: String? = nil,
        waited: Double? = nil,
        detail: String = ""
    ) {
        self.kind = kind
        self.status = status
        self.networkCode = networkCode
        self.retryAfter = retryAfter
        self.model = model
        self.waited = waited
        self.detail = detail
    }

    /// Comes right by itself (no network, no answer in time, too many
    /// requests, the service's own trouble), so trying again later is the
    /// fix. Every other kind needs the person to change something first: a
    /// key, a balance, a model, an address.
    public var fixesItself: Bool {
        switch kind {
        case .offline, .timedOut, .rateLimited, .serverError, .overloaded:
            return true
        case .notSetUp, .unavailable, .badKey, .noBalance, .quotaUsedUp, .regionNotServed, .forbidden,
             .modelNotFound, .addressNotFound, .badRequest, .badAnswer, .refused, .insecureAddress,
             .cannotConnect, .other:
            return false
        }
    }
}

// MARK: - Reading a service's error

extension AIFailure {
    /// A service's answer that was not a success: its status, headers and
    /// body. `key` is taken out of the words if the service repeats it.
    public static func http(
        status: Int,
        headers: [String: String] = [:],
        body: Data = Data(),
        model: String? = nil,
        key: String? = nil,
        now: Date = Date()
    ) -> AIFailure {
        let words = ServiceErrorWords.read(body)
        let text = [words.message, words.type, words.code].compactMap { $0 }.joined(separator: " ").lowercased()
        let kind = kind(status: status, text: text)
        var failure = AIFailure(kind, status: status, model: model, detail: words.detail(status: status, key: key))
        if failure.fixesItself {
            failure.retryAfter = retryAfter(headers: headers, message: words.message, now: now)
        }
        return failure
    }

    /// The service's status read with its words: the same status can mean a
    /// spent balance or a fast pace (429), a missing model or a wrong address
    /// (404), depending on what the service says.
    static func kind(status: Int, text: String) -> Kind {
        func mentions(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        // Quota first: OpenAI's quota message also says "billing".
        let quota = mentions([
            "insufficient_quota", "exceeded your current quota", "exceeded_current_quota", "quota exceeded",
            "spend limit", "spend_limit", "usage limit", "usage_limit",
        ])
        let balance = mentions([
            "insufficient balance", "insufficient_balance", "credit balance", "credit_balance", "billing",
            "payment required", "arrearage", "余额", "欠费",
        ])
        let key = mentions(["api key", "api_key", "apikey", "invalid key", "authentication", "unauthorized"])
        let model = text.contains("model")
        switch status {
        case 401:
            return .badKey
        case 402:
            return .noBalance
        case 400:
            if quota { return .quotaUsedUp }
            if balance { return .noBalance }
            if key { return .badKey }
            if model && mentions(["not found", "not exist", "no such", "unknown model", "invalid model"]) { return .modelNotFound }
            return .badRequest
        case 403:
            if quota { return .quotaUsedUp }
            if balance { return .noBalance }
            if mentions(["permission", "not have access", "access to this model", "not allowed to use"]) { return .forbidden }
            return .regionNotServed
        case 404:
            return model ? .modelNotFound : .addressNotFound
        case 405:
            return .addressNotFound
        case 408:
            return .timedOut
        case 409:
            return .serverError
        case 413, 422:
            return .badRequest
        case 429:
            if quota { return .quotaUsedUp }
            if balance { return .noBalance }
            return .rateLimited
        case 503, 529:
            return .overloaded
        case 500...599:
            return .serverError
        default:
            return .other
        }
    }

    /// Seconds to wait, from `retry-after-ms`, `Retry-After` (seconds or a
    /// date) or the words ("Please try again in 20s."), at most a day.
    static func retryAfter(headers: [String: String], message: String?, now: Date) -> Double? {
        var lowered: [String: String] = [:]
        for (name, value) in headers { lowered[name.lowercased()] = value.trimmingCharacters(in: .whitespaces) }
        func clamped(_ seconds: Double) -> Double { min(max(seconds, 0), 86_400) }
        if let milliseconds = lowered["retry-after-ms"].flatMap(Double.init) { return clamped(milliseconds / 1000) }
        if let value = lowered["retry-after"], !value.isEmpty {
            if let seconds = Double(value) { return clamped(seconds) }
            if let date = httpDate(value) { return clamped(date.timeIntervalSince(now)) }
        }
        if let message, let seconds = secondsToWait(in: message) { return clamped(seconds) }
        return nil
    }

    /// "try again in 20s", "in 1.5s", "in 300ms", "in 1m30s", "retry after 20 seconds".
    static func secondsToWait(in message: String) -> Double? {
        let patterns = [
            #"try again in\s+(?:(\d+)m)?(\d+(?:\.\d+)?)(ms|s)\b"#,
            #"retry after\s+()(\d+(?:\.\d+)?)\s*(seconds?|s)\b"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(message.startIndex..., in: message)
            guard let match = regex.firstMatch(in: message, range: range) else { continue }
            func group(_ index: Int) -> String? {
                guard let part = Range(match.range(at: index), in: message) else { return nil }
                return String(message[part])
            }
            guard let amount = group(2).flatMap(Double.init) else { continue }
            let minutes = group(1).flatMap(Double.init) ?? 0
            let seconds = group(3)?.lowercased() == "ms" ? amount / 1000 : amount
            return minutes * 60 + seconds
        }
        return nil
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
}

// MARK: - Reading the system's network error

extension AIFailure {
    /// The system's network error, by its code in `NSURLErrorDomain`.
    /// `waited` is how long the request was given, for a time-out.
    public static func network(code: Int, description: String = "", waited: Double? = nil) -> AIFailure {
        let detail = ServiceErrorWords.shortened(description)
        switch code {
        case -1009, -1005, -1020, -1018, -1019:
            // Not connected, connection lost, data not allowed, roaming off, a call.
            return AIFailure(.offline, networkCode: code, detail: detail)
        case -1001:
            return AIFailure(.timedOut, networkCode: code, waited: waited, detail: detail)
        case -1022:
            // App Transport Security: http:// to anything but this Mac.
            return AIFailure(.insecureAddress, networkCode: code, detail: detail)
        case -1011:
            return AIFailure(.serverError, networkCode: code, detail: detail)
        case -1015, -1016, -1017, -1103:
            // Can't decode or parse the answer, or it's too long.
            return AIFailure(.badAnswer, networkCode: code, detail: detail)
        case -1012, -1013:
            return AIFailure(.badKey, networkCode: code, detail: detail)
        default:
            // No such host, refused, bad address, TLS and certificate trouble.
            return AIFailure(.cannotConnect, networkCode: code, detail: detail)
        }
    }

    /// Any error from a request: a failure already read, or the system's
    /// network error. Cancellation is not a failure and is thrown on as is.
    public static func reading(_ error: any Error, waited: Double? = nil) throws -> AIFailure {
        if let failure = error as? AIFailure { return failure }
        if error is CancellationError { throw error }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == -999 { throw CancellationError() }
            return network(code: nsError.code, description: nsError.localizedDescription, waited: waited)
        }
        return AIFailure(.other, detail: ServiceErrorWords.shortened(nsError.localizedDescription))
    }
}

// MARK: - For logs

extension AIFailure: CustomNSError {
    /// "AI/401", "AI/-1009": the status or network code, never the words,
    /// which can hold part of a key or an account name.
    public static var errorDomain: String { "AI" }
    public var errorCode: Int { status ?? networkCode ?? 0 }
}

/// What a service said about an error: its message, type and code, from the
/// error shapes in use (OpenAI and the services that copy it, Anthropic, a
/// gateway's web page, plain text).
struct ServiceErrorWords: Equatable {
    var message: String?
    var type: String?
    var code: String?

    static func read(_ body: Data) -> ServiceErrorWords {
        guard !body.isEmpty else { return ServiceErrorWords() }
        var json = try? JSONSerialization.jsonObject(with: body)
        // Some services wrap the error in a list.
        if let list = json as? [Any] { json = list.first }
        guard let object = json as? [String: Any] else {
            return ServiceErrorWords(message: plainText(String(decoding: body.prefix(8_192), as: UTF8.self)))
        }
        var words = ServiceErrorWords()
        if let error = object["error"] as? [String: Any] {
            words.message = string(error["message"]) ?? string(error["msg"])
            words.type = string(error["type"]) ?? string(error["status"])
            words.code = string(error["code"]) ?? string((error["details"] as? [String: Any])?["error_code"])
        } else if let error = string(object["error"]) {
            words.message = error
        }
        if words.message == nil {
            words.message = string(object["message"]) ?? string(object["msg"]) ?? string(object["detail"]) ?? string(object["error_msg"])
        }
        if words.code == nil { words.code = string(object["code"]) ?? string(object["error_code"]) }
        if words.type == nil, let type = string(object["type"]), type != "error" { words.type = type }
        return words
    }

    /// The words to show under "Details": the message, or the type and code,
    /// or the status alone, without the key.
    func detail(status: Int, key: String? = nil) -> String {
        if let message, !message.isEmpty { return Self.shortened(message, key: key) }
        let parts = [type, code].compactMap { $0 }
        return parts.isEmpty ? "HTTP \(status)" : "HTTP \(status): " + parts.joined(separator: ", ")
    }

    /// One line of at most 300 characters, with anything that looks like a
    /// key taken out: the key itself when a service repeats it, and the
    /// half-hidden form some services quote ("sk-abcd****wxyz").
    static func shortened(_ text: String, key: String? = nil) -> String {
        var text = text
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), key.count >= 6 {
            text = text.replacingOccurrences(of: key, with: "•••")
        }
        let keyShapes: [(pattern: String, replacement: String)] = [
            (#"\bsk-[A-Za-z0-9_*\-]{3,}"#, "sk-•••"),
            (#"[A-Za-z0-9_\-]*\*{4,}[A-Za-z0-9_\-]*"#, "•••"),
        ]
        for shape in keyShapes {
            text = text.replacingOccurrences(of: shape.pattern, with: shape.replacement, options: .regularExpression)
        }
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return line.count <= 300 ? line : String(line.prefix(299)) + "…"
    }

    /// A web page's title, or its text without tags.
    static func plainText(_ text: String) -> String? {
        if let start = text.range(of: "<title>", options: .caseInsensitive),
           let end = text.range(of: "</title>", options: .caseInsensitive, range: start.upperBound..<text.endIndex) {
            let title = shortened(String(text[start.upperBound..<end.lowerBound]))
            if !title.isEmpty { return title }
        }
        let stripped = text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        let line = shortened(stripped)
        return line.isEmpty ? nil : line
    }

    private static func string(_ value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

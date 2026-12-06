import Foundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Turns a note into structured fields. Implementations never see the photo,
/// its coordinates or anyone else's memories: only ``NoteOrganizerContext``.
public protocol NoteOrganizing: Sendable {
    var label: String { get }
    func organize(_ context: NoteOrganizerContext) async throws -> NoteOrganizerResult
}

// MARK: - Settings

public enum AIEngine: String, CaseIterable, Sendable {
    case onDevice
    case cloud
}

public enum CloudProvider: String, CaseIterable, Sendable {
    case claude
    case openAICompatible

    public var defaultModel: String {
        switch self {
        // Haiku did as well as Opus on our note test set, at about 1/40 the cost.
        case .claude: return ClaudeModel.haiku.rawValue
        case .openAICompatible: return ""
        }
    }
}

/// Claude models the app knows, for the request options only they take.
public enum ClaudeModel: String, CaseIterable, Sendable {
    case haiku = "claude-haiku-5-5"
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"

    /// Haiku has no server-side fallback model; a declined note stays declined.
    var supportsServerFallback: Bool { self != .haiku }
}

/// The AI model choice, kept in UserDefaults. The API key lives in the Keychain.
public struct AISettings: Equatable, Sendable {
    public static let engineKey = "moments.ai.engine"
    public static let providerKey = "moments.ai.cloudProvider"
    public static let modelKey = "moments.ai.cloudModel"
    public static let baseURLKey = "moments.ai.cloudBaseURL"
    /// On unless the person turns it off. The words are the memory either
    /// way; AI only adds next to them, marked and undoable.
    public static let enabledKey = "moments.ai.enabled"

    public var enabled = true
    public var engine: AIEngine = .onDevice
    /// `.claude` only for a key saved before the custom model; a custom
    /// model is `.openAICompatible`, whatever service its address names.
    public var provider: CloudProvider = .claude
    public var model: String = ""
    public var baseURL: String = ""

    public init() {}

    /// The on-device model when this Mac can run it, otherwise the cloud
    /// model (e.g. where Apple Intelligence isn't offered yet).
    public static var defaultEngine: AIEngine {
        AppleOnDeviceOrganizer.unavailableReason() == nil ? .onDevice : .cloud
    }

    /// A key saved for Anthropic before the custom model becomes the custom
    /// model's, with Anthropic's address, so nothing has to be typed again.
    /// Nothing changes when the Keychain can't be read (it is tried again
    /// next time), so a working setup is never dropped.
    public static func moveOldAnthropicSetup(
        defaults: UserDefaults = .standard,
        lookup: (CloudProvider) -> AIKeychain.Lookup = AIKeychain.lookup(for:),
        store: (String, CloudProvider) -> Bool = AIKeychain.setKey(_:for:)
    ) {
        let provider = defaults.string(forKey: providerKey).flatMap(CloudProvider.init(rawValue:)) ?? .claude
        guard provider == .claude else { return }
        switch lookup(.claude) {
        case .failed:
            return
        case .notFound:
            break
        case .found(let key):
            guard store(key, .openAICompatible) else { return }
            defaults.set(anthropicAddress, forKey: baseURLKey)
            let model = defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if model.isEmpty { defaults.set(CloudProvider.claude.defaultModel, forKey: modelKey) }
        }
        defaults.set(CloudProvider.openAICompatible.rawValue, forKey: providerKey)
    }

    static let anthropicAddress = "https://api.anthropic.com/v1"

    public static func load(from defaults: UserDefaults = .standard) -> AISettings {
        var settings = AISettings()
        settings.enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        settings.engine = defaults.string(forKey: engineKey).flatMap(AIEngine.init(rawValue:)) ?? defaultEngine
        settings.provider = defaults.string(forKey: providerKey).flatMap(CloudProvider.init(rawValue:)) ?? .claude
        settings.model = defaults.string(forKey: modelKey) ?? ""
        settings.baseURL = defaults.string(forKey: baseURLKey) ?? ""
        return settings
    }
}

/// Stores cloud API keys as generic passwords in the login keychain.
public enum AIKeychain {
    static let service = "Moments AI"

    /// A key, no key, or a Keychain that could not be read (locked, or
    /// access denied), which is not the same as no key.
    public enum Lookup: Equatable, Sendable {
        case found(String)
        case notFound
        case failed
    }

    public static func lookup(for provider: CloudProvider) -> Lookup {
        var query = baseQuery(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .notFound }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return .failed }
        return value.isEmpty ? .notFound : .found(value)
    }

    public static func key(for provider: CloudProvider) -> String? {
        if case .found(let value) = lookup(for: provider) { return value }
        return nil
    }

    @discardableResult
    public static func setKey(_ value: String, for provider: CloudProvider) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(baseQuery(provider) as CFDictionary)
        guard !trimmed.isEmpty else { return true }
        var item = baseQuery(provider)
        item[kSecValueData as String] = Data(trimmed.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func baseQuery(_ provider: CloudProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]
    }
}

// MARK: - Choosing a model

public enum NoteOrganizerFactory {
    /// The organizers to try, in order: none while AI is turned off. An
    /// `.unavailable` or `.missingKey` error from one moves on to the next;
    /// any other error stops. With the on-device model chosen, the custom
    /// model is tried when this Mac can't run Apple's (it fails as missing
    /// a key or an address when none was set up).
    public static func organizers(
        settings: AISettings = .load(),
        apiKey: (CloudProvider) -> String? = AIKeychain.key(for:)
    ) -> [any NoteOrganizing] {
        guard settings.enabled else { return [] }
        let cloud = cloudOrganizer(settings: settings, apiKey: apiKey)
        switch settings.engine {
        case .cloud:
            return [cloud]
        case .onDevice:
            return [AppleOnDeviceOrganizer(), cloud]
        }
    }

    /// The custom model: an address, a model name and a key the person typed,
    /// spoken to as an OpenAI-compatible chat API, or as Anthropic's own API
    /// when the address is Anthropic's. A key saved for Anthropic before the
    /// custom model keeps working until Settings moves it over.
    static func cloudOrganizer(settings: AISettings, apiKey: (CloudProvider) -> String?) -> any NoteOrganizing {
        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.provider == .claude {
            // Set up before the custom model; an address left from trying
            // another service then was never in use.
            return ClaudeOrganizer(apiKey: apiKey(.claude), model: model.isEmpty ? CloudProvider.claude.defaultModel : model)
        }
        let key = apiKey(.openAICompatible)
        if isAnthropic(base) {
            return ClaudeOrganizer(apiKey: key, model: model.isEmpty ? CloudProvider.claude.defaultModel : model)
        }
        return OpenAICompatibleOrganizer(apiKey: key, model: model, baseURL: base)
    }

    static func isAnthropic(_ address: String) -> Bool {
        guard let host = URL(string: address)?.host?.lowercased() else { return false }
        return host == "anthropic.com" || host.hasSuffix(".anthropic.com")
    }
}

// MARK: - Apple on-device model

public struct AppleOnDeviceOrganizer: NoteOrganizing {
    public init() {}

    public var label: String { String(localized: "On-device model") }

    /// nil when the model can run now, otherwise why not.
    public static func unavailableReason() -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return nil
            case .unavailable(.appleIntelligenceNotEnabled):
                return String(localized: "Turn on Apple Intelligence in System Settings to use the on-device model.")
            case .unavailable(.modelNotReady):
                return String(localized: "The on-device model is still downloading. Try again later.")
            case .unavailable(.deviceNotEligible):
                // Also what a Mac reports where Apple Intelligence isn't
                // offered yet, such as Macs sold in mainland China.
                return String(localized: "Not available yet for this Mac's region or model. Use a cloud model for now.")
            case .unavailable:
                return String(localized: "Not available on this Mac right now. Use a cloud model for now.")
            }
        }
        #endif
        return String(localized: "The on-device model needs macOS 26 or later with Apple Intelligence.")
    }

    public func organize(_ context: NoteOrganizerContext) async throws -> NoteOrganizerResult {
        if let reason = Self.unavailableReason() { throw NoteOrganizerError.unavailable(reason) }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, iOS 26.0, *) {
            let session = LanguageModelSession(instructions: NotePrompt.instructions)
            let response = try await session.respond(to: NotePrompt.message(for: context), generating: GeneratedNote.self)
            let note = response.content
            func clean(_ value: String) -> String? {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            return NoteOrganizerResult(
                placeName: clean(note.placeName),
                placeDescription: clean(note.placeDescription),
                memory: clean(note.memory),
                memoryScope: clean(note.memoryScope)
            )
        }
        #endif
        throw NoteOrganizerError.unavailable(String(localized: "The on-device model needs macOS 26 or later with Apple Intelligence."))
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, iOS 26.0, *)
@Generable
struct GeneratedNote {
    @Guide(description: "Correct name of the place where the photo was taken, only if the note corrects or names it; otherwise empty")
    var placeName: String
    @Guide(description: "What the place is like or tips about it, one or two neutral sentences; otherwise empty")
    var placeDescription: String
    @Guide(description: "The person's own experience in their voice and mostly their own words; when part of the note is about the whole day or trip, only that part; otherwise empty")
    var memory: String
    @Guide(description: "photo, day or trip: what the memory is about")
    var memoryScope: String
}
#endif

// MARK: - Cloud models

struct ClaudeOrganizer: NoteOrganizing {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    let apiKey: String?
    let model: String
    var session: URLSession = .shared

    var label: String { "Anthropic" }

    /// Splitting a short note is easy work: low effort keeps it quick and
    /// cheap. Only the models we list get the newer options; a hand-typed
    /// older model gets the plain request.
    static func requestBody(model: String, context: NoteOrganizerContext) -> [String: Any] {
        var outputConfig: [String: Any] = ["format": ["type": "json_schema", "schema": NotePrompt.jsonSchema]]
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 8000,
            "system": NotePrompt.instructions,
            "messages": [["role": "user", "content": NotePrompt.message(for: context)]]
        ]
        if let known = ClaudeModel(rawValue: model) {
            outputConfig["effort"] = "low"
            if known.supportsServerFallback { body["fallbacks"] = "default" }
        }
        body["output_config"] = outputConfig
        return body
    }

    func makeRequest(_ context: NoteOrganizerContext, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if ClaudeModel(rawValue: model)?.supportsServerFallback == true {
            request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(model: model, context: context))
        return request
    }

    /// Sends a request to Anthropic, turning a bad key or a refused network
    /// into words the person can act on.
    static func send(_ request: URLRequest, session: URLSession) async throws -> [String: Any] {
        do {
            return try await CloudHTTP.send(request, session: session)
        } catch NoteOrganizerError.http(401, _) {
            throw NoteOrganizerError.http(401, String(localized: "The API key was not accepted. Check it in Settings."))
        } catch NoteOrganizerError.http(403, let detail) {
            // Anthropic turns away requests from regions it doesn't serve.
            let hint = String(localized: "Anthropic doesn't accept requests from this network. Turn on a proxy for the whole Mac, then try again.")
            throw NoteOrganizerError.http(403, detail.isEmpty ? hint : "\(hint) (\(detail))")
        }
    }

    func organize(_ context: NoteOrganizerContext) async throws -> NoteOrganizerResult {
        guard let apiKey else { throw NoteOrganizerError.missingKey }
        let object = try await Self.send(try makeRequest(context, apiKey: apiKey), session: session)
        if object["stop_reason"] as? String == "refusal" { throw NoteOrganizerError.refused }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        return try NoteOrganizerParser.parse(text)
    }
}

struct OpenAICompatibleOrganizer: NoteOrganizing {
    let apiKey: String?
    let model: String
    let baseURL: String
    var session: URLSession = .shared

    var label: String { model.isEmpty ? String(localized: "Cloud model") : model }

    static func endpoint(from baseURL: String) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty else { return nil }
        if base.hasSuffix("/chat/completions") { return URL(string: base) }
        return URL(string: base + "/chat/completions")
    }

    func organize(_ context: NoteOrganizerContext) async throws -> NoteOrganizerResult {
        guard let apiKey else { throw NoteOrganizerError.missingKey }
        guard let url = Self.endpoint(from: baseURL), !model.isEmpty else {
            throw NoteOrganizerError.unavailable(String(localized: "Fill in the address, model name and API key in Settings."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": NotePrompt.instructions],
                ["role": "user", "content": NotePrompt.message(for: context)]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let object = try await CloudHTTP.send(request, session: session)
        let choices = object["choices"] as? [[String: Any]] ?? []
        let message = choices.first?["message"] as? [String: Any]
        guard let text = message?["content"] as? String else { throw NoteOrganizerError.badResponse }
        return try NoteOrganizerParser.parse(text)
    }
}

/// The cloud model set up in Settings › AI, ready to call: Anthropic's own
/// API when the address is Anthropic's (or a key saved for it before the
/// custom model), otherwise an OpenAI-compatible chat API. Nil when the
/// key, the model name or the address is missing.
struct CloudModelCall {
    var isAnthropic: Bool
    var apiKey: String
    var model: String
    var url: URL

    static func make(settings: AISettings, apiKey: (CloudProvider) -> String? = AIKeychain.key(for:)) -> CloudModelCall? {
        let model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.provider == .claude {
            guard let key = apiKey(.claude), !key.isEmpty else { return nil }
            return CloudModelCall(isAnthropic: true, apiKey: key, model: model.isEmpty ? CloudProvider.claude.defaultModel : model, url: ClaudeOrganizer.endpoint)
        }
        guard let key = apiKey(.openAICompatible), !key.isEmpty else { return nil }
        if NoteOrganizerFactory.isAnthropic(base) {
            return CloudModelCall(isAnthropic: true, apiKey: key, model: model.isEmpty ? CloudProvider.claude.defaultModel : model, url: ClaudeOrganizer.endpoint)
        }
        guard !model.isEmpty, let url = OpenAICompatibleOrganizer.endpoint(from: base) else { return nil }
        return CloudModelCall(isAnthropic: false, apiKey: key, model: model, url: url)
    }
}

enum CloudHTTP {
    static func send(_ request: URLRequest, session: URLSession) async throws -> [String: Any] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is URLError {
            // Offline or blocked: the note keeps its words and waits.
            throw NoteOrganizerError.unavailable(String(localized: "Can't reach the cloud model. Check the network or proxy, then try again."))
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let error = object["error"] as? [String: Any]
            throw NoteOrganizerError.http(status, error?["message"] as? String ?? "")
        }
        return object
    }
}

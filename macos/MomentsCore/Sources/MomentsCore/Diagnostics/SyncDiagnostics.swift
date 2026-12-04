import Foundation

/// How sharing and syncing stand, for the diagnostics file: states, counts,
/// a time and error codes. No trip, person, account or record identifier has
/// a field here, so none can be sent.
public struct SyncDiagnostics: Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        /// This build cannot reach iCloud (unsigned, tests).
        case unavailable
        case checking
        case signedOut = "signed out of iCloud"
        case notShared = "not shared"
        /// The invitation is out; the partner has not accepted yet.
        case invited
        case sharedOwner = "shared (owner side)"
        case sharedPartner = "shared (partner side)"
    }

    public var state: State
    public var sharedChapters: Int?
    public var partnerJoined: Bool
    public var changesWaiting: Int
    public var isSyncing: Bool
    public var lastSync: Date?
    /// From ``DiagnosticSanitizer/errorChain(of:)``.
    public var lastSyncError: String?
    public var lastSharingError: String?

    public init(
        state: State,
        sharedChapters: Int? = nil,
        partnerJoined: Bool = false,
        changesWaiting: Int = 0,
        isSyncing: Bool = false,
        lastSync: Date? = nil,
        lastSyncError: String? = nil,
        lastSharingError: String? = nil
    ) {
        self.state = state
        self.sharedChapters = sharedChapters
        self.partnerJoined = partnerJoined
        self.changesWaiting = changesWaiting
        self.isSyncing = isSyncing
        self.lastSync = lastSync
        self.lastSyncError = lastSyncError.flatMap(Self.safeChain)
        self.lastSharingError = lastSharingError.flatMap(Self.safeChain)
    }

    /// The lines under "sync:" in the report.
    func lines(_ iso: ISO8601DateFormatter) -> [String] {
        var lines = ["  state: \(state.rawValue)"]
        if let sharedChapters { lines.append("  shared chapters: \(max(0, sharedChapters))") }
        lines.append("  partner joined: \(partnerJoined ? "yes" : "no")")
        lines.append("  changes waiting: \(max(0, changesWaiting))")
        lines.append("  syncing now: \(isSyncing ? "yes" : "no")")
        lines.append("  last sync: \(lastSync.map { iso.string(from: $0) } ?? "never")")
        lines.append("  last sync error: \(lastSyncError ?? "none")")
        lines.append("  last sharing error: \(lastSharingError ?? "none")")
        return lines
    }

    /// Keeps a chain that came from ``DiagnosticSanitizer/errorChain(of:)``
    /// and drops anything else, so a message can't be passed in by mistake.
    static func safeChain(_ text: String) -> String? {
        let links = text.components(separatedBy: " > ").compactMap { link -> String? in
            let parts = link.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let domain = DiagnosticSanitizer.token(String(parts[0])), domain == parts[0],
                  let code = Int(parts[1]) else { return nil }
            return "\(domain)/\(code)"
        }
        return links.isEmpty ? nil : links.prefix(4).joined(separator: " > ")
    }
}

extension DiagnosticSanitizer {
    /// An error's code followed by the codes inside it, without any message:
    /// "CKErrorDomain/2 > CKErrorDomain/14" for a partial failure whose items
    /// hit a conflict. Looks at the underlying error and at CloudKit's
    /// per-item errors (`CKPartialErrors`), up to four codes.
    public static func errorChain(of error: any Error) -> String {
        var links: [String] = []
        var seen = Set<String>()
        func add(_ error: any Error) {
            let code = errorCode(of: error)
            let text = "\(code.domain)/\(code.code)"
            if seen.insert(text).inserted { links.append(text) }
        }
        add(error)
        let info = (error as NSError).userInfo
        if let partial = info["CKPartialErrors"] as? [AnyHashable: Any] {
            let inner = partial.values.compactMap { $0 as? any Error }
                .map { errorCode(of: $0) }
                .sorted { ($0.domain, $0.code) < ($1.domain, $1.code) }
            for code in inner where links.count < 4 {
                let text = "\(code.domain)/\(code.code)"
                if seen.insert(text).inserted { links.append(text) }
            }
        }
        if links.count < 4, let underlying = info[NSUnderlyingErrorKey] as? any Error {
            add(underlying)
        }
        return links.prefix(4).joined(separator: " > ")
    }
}

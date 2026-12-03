import Foundation

/// Whose iCloud storage ran out when CloudKit refused a save with
/// `quotaExceeded`.
///
/// The shared zone lives in the owner's private database, so everything in
/// it counts against the owner's storage, whoever wrote it. On the owner's
/// Mac a refusal means their own iCloud is full; on the partner's Mac (the
/// shared database) it means the owner's is.
public enum SyncFullStorage: String, Sendable, Equatable {
    /// This person's own iCloud.
    case own
    /// The iCloud of the person who shared the trips.
    case sharer

    public init(scope: SyncDatabaseScope) {
        self = scope == .privateDatabase ? .own : .sharer
    }
}

/// Holds sending back while iCloud storage is full, and says when to try
/// again.
///
/// A change CloudKit refused for lack of space stays in the pending queue:
/// nothing on this device is lost, and it goes out once there is room. Until
/// the next try nothing is sent, so a full account is not asked to take the
/// same records (and their previews) over and over. Tries come further apart
/// each time, up to an hour; the person can try at once (Sync now), and a
/// launch always tries.
public struct SyncStorageHold: Equatable, Sendable {
    /// The waits before the first, second and later tries.
    public static let retryDelays: [TimeInterval] = [10 * 60, 30 * 60, 60 * 60]

    /// Whose storage is full; nil while saves go through.
    public private(set) var full: SyncFullStorage?
    /// When to send again; nil when nothing is held back.
    public private(set) var retryAt: Date?
    private var refusals = 0

    public init() {}

    /// Whether sending waits for now.
    public func holds(now: Date) -> Bool {
        guard full != nil, let retryAt else { return false }
        return now < retryAt
    }

    /// CloudKit refused a save because `scope`'s storage is full. Every
    /// record of one send fails together; only the first refusal of a try
    /// sets the next wait.
    public mutating func refused(scope: SyncDatabaseScope, now: Date) {
        full = SyncFullStorage(scope: scope)
        if holds(now: now) { return }
        let delays = Self.retryDelays
        retryAt = now.addingTimeInterval(delays[min(refusals, delays.count - 1)])
        refusals += 1
    }

    /// Send on the next pass, without waiting (the wait is over, the person
    /// asked, or the app started). The message stays until a save goes
    /// through.
    public mutating func tryNow() {
        retryAt = nil
    }

    /// A save went through: there is room again.
    public mutating func saved() {
        self = SyncStorageHold()
    }
}

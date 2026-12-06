import Foundation

/// The folder imports the person asked for, run one at a time.
///
/// A folder picked, dropped or found again while another one imports waits
/// its turn at the end of the line instead of stopping it. Each import ends
/// its own way: its photos are in (counted in the summary of the imports
/// since the line last started), the person stopped it (Resume runs that
/// one again), or it could not be imported (Try Again runs that one again).
/// A stopped or failed import keeps its line until it runs again or the
/// line is closed; choosing its folder again also runs it again.
///
/// Only the bookkeeping: the app runs the imports and says how each ended.
public struct FolderImportQueue<Job: Hashable & Sendable>: Sendable {
    /// One import in the line.
    public struct Entry: Identifiable, Hashable, Sendable {
        public let id: Int
        public let job: Job
        /// The folder's name, as the status line says it.
        public let name: String
    }

    /// An import that ran to the end.
    public struct Imported: Equatable, Sendable {
        public let entry: Entry
        /// Photos in Moments from it now: new ones, and ones brought back
        /// from Recently Deleted.
        public let count: Int
        /// Files whose photo was in Moments already.
        public let alreadyThere: Int
        /// The photos it brought in, for "show them".
        public let itemIDs: [String]
    }

    /// An import the person stopped. Nothing of it is in Moments yet.
    public struct Stopped: Identifiable, Equatable, Sendable {
        public let entry: Entry
        /// How many of its files were read, and how many there are, when it
        /// stopped while reading them; `nil` when it stopped before or after.
        public let read: Int?
        public let total: Int?
        public var id: Int { entry.id }
    }

    /// An import that could not be done, or files dropped that are nothing
    /// to import (no entry: nothing to try again).
    public struct Failed: Identifiable, Equatable, Sendable {
        public let id: Int
        public let entry: Entry?
        public let reason: String
    }

    /// The import running now.
    public private(set) var running: Entry?
    /// Imports waiting their turn, first in line first.
    public private(set) var waiting: [Entry] = []
    /// Imports that ran to the end since the line last started.
    public private(set) var imported: [Imported] = []
    /// Imports the person stopped, oldest first.
    public private(set) var stopped: [Stopped] = []
    /// Imports that could not be done, oldest first.
    public private(set) var failed: [Failed] = []
    private var nextID = 1

    public init() {}

    public var isRunning: Bool { running != nil }

    /// Nothing runs and nothing waits.
    public var isIdle: Bool { running == nil && waiting.isEmpty }

    /// Photos the imports since the line last started brought in.
    public var importedCount: Int { imported.reduce(0) { $0 + $1.count } }

    /// Files those imports found already in Moments.
    public var alreadyThereCount: Int { imported.reduce(0) { $0 + $1.alreadyThere } }

    /// Adds imports at the end of the line and returns the one to start now:
    /// `nil` while one is running (the new ones wait) or when nothing was
    /// added. An import already running or waiting is not added twice; one
    /// that was stopped or failed leaves its line and runs again. When the
    /// line starts again, the summary of the last imports goes.
    public mutating func add(_ jobs: [(job: Job, name: String)]) -> Entry? {
        let wasIdle = isIdle
        for (job, name) in jobs {
            guard running?.job != job, !waiting.contains(where: { $0.job == job }) else { continue }
            stopped.removeAll { $0.entry.job == job }
            failed.removeAll { $0.entry?.job == job }
            waiting.append(Entry(id: takeID(), job: job, name: name))
        }
        if wasIdle, !waiting.isEmpty { imported = [] }
        return startNext()
    }

    /// The running import's photos are in. Returns the next one to start.
    public mutating func finish(count: Int, alreadyThere: Int, itemIDs: [String]) -> Entry? {
        guard let entry = running else { return nil }
        imported.append(Imported(entry: entry, count: count, alreadyThere: alreadyThere, itemIDs: itemIDs))
        running = nil
        return startNext()
    }

    /// The person stopped the running import; the ones waiting go on.
    /// Returns the next one to start.
    public mutating func stop(read: Int?, total: Int?) -> Entry? {
        guard let entry = running else { return nil }
        stopped.append(Stopped(entry: entry, read: read, total: total))
        running = nil
        return startNext()
    }

    /// The running import could not be done; the ones waiting go on.
    /// Returns the next one to start.
    public mutating func fail(reason: String) -> Entry? {
        guard let entry = running else { return nil }
        failed.append(Failed(id: entry.id, entry: entry, reason: reason))
        running = nil
        return startNext()
    }

    /// Says a problem that is no import to run again, as when only files
    /// Moments can't import were dropped.
    public mutating func note(_ reason: String) {
        failed.append(Failed(id: takeID(), entry: nil, reason: reason))
    }

    /// Runs a stopped import again. Returns it when it starts now; while
    /// another one runs it waits at the end of the line.
    public mutating func resume(_ id: Int) -> Entry? {
        guard let stop = stopped.first(where: { $0.id == id }) else { return nil }
        return add([(stop.entry.job, stop.entry.name)])
    }

    /// Runs a failed import again, like `resume(_:)`.
    public mutating func retry(_ id: Int) -> Entry? {
        guard let failure = failed.first(where: { $0.id == id }), let entry = failure.entry else { return nil }
        return add([(entry.job, entry.name)])
    }

    /// Runs every stopped and failed import again, in the order they ended.
    public mutating func resumeAll() -> Entry? {
        let again: [Entry] = (stopped.map(\.entry) + failed.compactMap(\.entry)).sorted { $0.id < $1.id }
        return add(again.map { ($0.job, $0.name) })
    }

    /// Closes a stopped import's line: it is not run again.
    public mutating func dismissStopped(_ id: Int) {
        stopped.removeAll { $0.id == id }
    }

    /// Closes a problem's line.
    public mutating func dismissFailed(_ id: Int) {
        failed.removeAll { $0.id == id }
    }

    /// Forgets the summary of the last imports, once it has been shown.
    public mutating func dismissSummary() {
        imported = []
    }

    private mutating func startNext() -> Entry? {
        guard running == nil, !waiting.isEmpty else { return nil }
        let next = waiting.removeFirst()
        running = next
        return next
    }

    private mutating func takeID() -> Int {
        defer { nextID += 1 }
        return nextID
    }
}

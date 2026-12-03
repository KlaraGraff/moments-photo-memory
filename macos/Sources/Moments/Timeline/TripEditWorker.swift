import Foundation
import SwiftData

/// Trip and chapter edits on a context of their own, off the main thread.
/// Moving hundreds of photos reads them, moves them, writes the correction
/// log and saves here; the main context and the pages see the result through
/// the save, as they see any other context's. Made inside the detached task
/// that uses it (as `PeopleScanStore` is), so its context and objects live
/// and are freed off the main thread.
@ModelActor
actor TripEditWorker {
    /// Runs `change` here and returns what Undo needs.
    func edit(continuing undo: TripEdits.Undo, _ change: @Sendable (TripEdits.Session) -> Void) -> TripEdits.Undo {
        let session = TripEdits.Session(context: modelContext, continuing: undo)
        change(session)
        return session.undo
    }

    func undo(_ undo: TripEdits.Undo) {
        TripEdits.undo(undo, context: modelContext)
    }
}

/// Queues edits for `TripEditWorker`: one at a time, in the order asked, so a
/// second edit always sees the first one saved.
@MainActor
enum BackgroundTripEdits {
    private static var last: Task<Void, Never>?

    /// Runs `change` off the main thread after the edits queued before it.
    /// `change` gets a session on the worker's context: it finds its trip or
    /// chapter there by id (`Session.trip(id:)`, `Session.group(id:)`), never
    /// through a model object of the main context.
    static func edit(
        container: ModelContainer,
        continuing undo: TripEdits.Undo = TripEdits.Undo(),
        _ change: @escaping @Sendable (TripEdits.Session) -> Void
    ) async -> TripEdits.Undo {
        let previous: Task<Void, Never>? = last
        let task = Task.detached(priority: .userInitiated) { () -> TripEdits.Undo in
            await previous?.value
            let worker = TripEditWorker(modelContainer: container)
            return await worker.edit(continuing: undo, change)
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    /// Puts back what one edit changed, off the main thread, in turn.
    static func undo(_ undo: TripEdits.Undo, container: ModelContainer) async {
        let previous: Task<Void, Never>? = last
        let task = Task.detached(priority: .userInitiated) { () -> Void in
            await previous?.value
            let worker = TripEditWorker(modelContainer: container)
            await worker.undo(undo)
        }
        last = task
        await task.value
    }
}

extension TripEdits.Session {
    /// The trip with this id in the session's context.
    func trip(id: String) -> Trip? {
        let descriptor = FetchDescriptor<Trip>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }

    /// The chapter (not a trip) with this id in the session's context.
    func group(id: String) -> UserGroup? {
        let descriptor = FetchDescriptor<UserGroup>(predicate: #Predicate { $0.id == id })
        return (try? context.fetch(descriptor))?.first
    }
}

extension TripEdits.Undo: @unchecked Sendable {}

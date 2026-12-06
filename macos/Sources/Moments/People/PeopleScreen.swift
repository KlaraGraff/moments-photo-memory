import AppKit
import Foundation
import ImageIO
import MomentsCore
import Observation
import SwiftData
import SwiftUI

extension Notification.Name {
    static let momentsPeopleScanRequested = Notification.Name("Moments.PeopleScanRequested")
}

struct PeopleScanDisplayProgress: Equatable {
    let completed: Int
    let total: Int
    let skippedUnavailable: Int
    let isPaused: Bool
}

struct PeopleFaceSnapshot: Sendable {
    let id: String
    let personID: String?
    let clusterID: String?
    let confirmed: Bool
    let assignmentSource: String
    let rejectedPersonIDs: String
    let embedding: Data
    var createdAt: Date = .distantPast
    var updatedAt: Date = .distantPast
    /// The photo the face was found in. Empty means unknown, which turns off
    /// the one-face-per-photo rule for that face.
    var mediaID: String = ""
    /// Detector capture quality, 0...1. Unknown counts as sharp, so a snapshot
    /// built without a quality keeps the grouping it had.
    var quality: Double = 1
    /// The photo's capture day in the local calendar, as days since the
    /// reference date.
    var day: Double? = nil
}

struct PeoplePersonSnapshot: Sendable {
    let id: String
}

struct PeopleFaceAssignment: Sendable {
    let id: String
    var personID: String?
    var clusterID: String?
    var confirmed: Bool
    var assignmentSource: String
}

struct PeopleAssignmentResult: Sendable {
    let assignments: [PeopleFaceAssignment]
    let clusteringStopped: Bool
    /// The planner's "same person?" questions, shown and answered by later tasks.
    var questions: [PeoplePlannerQuestion] = []
}

struct PeopleStoreAssignmentSnapshot: Sendable {
    let faces: [PeopleFaceSnapshot]
    let people: [PeoplePersonSnapshot]
}

/// The faces' state before "Ignore this group", so the change can be taken
/// back: the faces return to their old grouping and the hidden person goes.
struct IgnoredFacesSnapshot {
    struct FaceState {
        let faceID: String
        let personID: String?
        let clusterID: String?
        let confirmed: Bool
        let assignmentSource: String

        init(_ face: FaceObservation) {
            faceID = face.id
            personID = face.personID
            clusterID = face.clusterID
            confirmed = face.confirmed
            assignmentSource = face.assignmentSource
        }
    }

    let faces: [FaceState]

    init(_ faces: [FaceObservation]) {
        self.faces = faces.map { (face: FaceObservation) -> FaceState in FaceState(face) }
    }

    /// Puts every face back where it was and removes the person the click
    /// created, unless a later scan gave that person more faces to keep.
    @MainActor
    func restore(hiddenPersonID: String, context: ModelContext) {
        let ids: [String] = faces.map { (state: FaceState) -> String in state.faceID }
        let stored: [FaceObservation] = (try? context.fetch(FetchDescriptor<FaceObservation>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        let byID: [String: FaceObservation] = Dictionary(
            stored.map { (face: FaceObservation) -> (String, FaceObservation) in (face.id, face) },
            uniquingKeysWith: { (first: FaceObservation, _: FaceObservation) -> FaceObservation in first }
        )
        for state in faces {
            guard let face = byID[state.faceID] else { continue }
            face.personID = state.personID
            face.clusterID = state.clusterID
            face.confirmed = state.confirmed
            face.assignmentSource = state.assignmentSource
            face.updatedAt = .now
        }
        let people: [Person] = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        guard let person = people.first(where: { (person: Person) -> Bool in person.id == hiddenPersonID }) else { return }
        var stillUsed = FetchDescriptor<FaceObservation>(predicate: #Predicate { $0.personID == hiddenPersonID })
        stillUsed.fetchLimit = 1
        let remaining = (try? context.fetch(stillUsed)) ?? []
        if remaining.isEmpty { context.delete(person) }
    }
}

enum PeopleFacePicker {
    /// The face that represents a group: the key photo the user chose, else a
    /// user-confirmed face, then the sharpest. Every People surface shows this
    /// face's aligned crop, never the whole source photo, so a multi-person
    /// photo shows one face.
    static func cover(_ faces: [FaceObservation], keyFaceID: String? = nil) -> FaceObservation? {
        if let keyFaceID, let key = faces.first(where: { $0.id == keyFaceID }) { return key }
        return faces.max { lhs, rhs in
            let left = lhs.confirmed && lhs.assignmentSource == "user"
            let right = rhs.confirmed && rhs.assignmentSource == "user"
            if left != right { return !left }
            return lhs.quality < rhs.quality
        }
    }
}

actor PeopleScanCoordinator {
    private var running: Task<Void, Never>?
    private var generation = 0

    func run(_ operation: @escaping @Sendable () async -> Void) async {
        running?.cancel()
        _ = await running?.result
        generation += 1
        let token = generation
        let next = Task { await operation() }
        running = next
        await next.value
        if token == generation { running = nil }
    }

    func cancel() async {
        let token = generation
        running?.cancel()
        _ = await running?.result
        if token == generation { running = nil }
    }
}

@MainActor
@Observable
final class PeopleScanController {
    enum State: Equatable {
        case idle
        case scanning
        case unavailable
        case finished
        case failed
    }

    private(set) var state: State = .idle
    private(set) var progress = PeopleScanDisplayProgress(completed: 0, total: 0, skippedUnavailable: 0, isPaused: false)
    private let embedder: any FaceEmbedder
    private var container: ModelContainer?
    private var task: Task<Void, Never>?
    private var activePipeline: PeopleScanPipeline?
    private var activeScanID = UUID()
    private let coordinator = PeopleScanCoordinator()

    init(embedder: any FaceEmbedder = SFaceCoreMLEmbedder()) {
        self.embedder = embedder
        if !embedder.isAvailable { state = .unavailable }
    }

    var isAvailable: Bool { embedder.isAvailable }
    var isScanning: Bool { state == .scanning }

    func configure(container: ModelContainer) {
        self.container = container
    }

    /// Set while a scan runs and cleared when it ends on its own, so a scan
    /// cut short by quitting can be told from one that finished. Kept with
    /// the library, next to the grouping version, not in the app's settings.
    static let unfinishedKey = "moments.people.scanUnfinished"
    /// A scan was asked for while one was running: the running one took its
    /// list of photos before, so another look follows it.
    private var requestedAgain = false

    func scanIfNeeded() {
        guard isAvailable, let container else { return }
        guard task == nil else {
            requestedAgain = true
            return
        }
        Task { @MainActor [weak self] in
            let hasWork = (try? await Self.hasWork(container: container)) ?? false
            // Nothing left of a scan that was cut short: stop asking at launch.
            if !hasWork { LibraryDecisions.shared.removeObject(forKey: Self.unfinishedKey) }
            guard hasWork, let self, self.task == nil else { return }
            self.start()
        }
    }

    /// At launch: picks a scan up again when the last one was cut short, or
    /// when the grouping rules changed since the last full run. It does not
    /// ask "is anything pending?": a photo that cannot be loaded stays
    /// pending for good and would start a scan at every launch.
    func resumeIfInterrupted() {
        let groupedWith: Int = LibraryDecisions.shared.integer(forKey: PeopleScanStore.groupingVersionKey)
        let outdated: Bool = groupedWith < PeopleScanStore.groupingVersion
        let unfinished: Bool = LibraryDecisions.shared.bool(forKey: Self.unfinishedKey)
        guard unfinished || outdated else { return }
        scanIfNeeded()
    }

    /// Makes the store inside the detached task that uses it and returns only
    /// the answer, so nothing on the main actor holds the last reference and
    /// the store's context and objects are freed off the main thread.
    nonisolated static func hasWork(container: ModelContainer, defaults: any DecisionStore = LibraryDecisions.shared) async throws -> Bool {
        try await Task.detached(priority: .utility) {
            let store = PeopleScanStore(modelContainer: container)
            return try await store.hasWork(defaults: defaults)
        }.value
    }

    /// Every runScan step gets one short-lived store inside the detached task
    /// that uses it. The task's end releases it on its own thread, so a store
    /// dropped on the main actor cannot free a whole fetched library there,
    /// and only plain Sendable values cross back to the caller.
    nonisolated static func pendingDescriptors(container: ModelContainer) async throws -> [PeopleMediaDescriptor] {
        try await Task.detached(priority: .utility) {
            let store = PeopleScanStore(modelContainer: container)
            return try await store.pendingDescriptors()
        }.value
    }

    nonisolated static func save(container: ModelContainer, results: [PeopleScanResult], scannedIDs: [String], failedIDs: [String] = []) async throws {
        try await Task.detached(priority: .utility) {
            let store = PeopleScanStore(modelContainer: container)
            try await store.save(results: results, scannedIDs: scannedIDs, failedIDs: failedIDs, version: 1)
        }.value
    }

    nonisolated static func assignmentSnapshot(container: ModelContainer) async throws -> PeopleStoreAssignmentSnapshot {
        try await Task.detached(priority: .utility) {
            let store = PeopleScanStore(modelContainer: container)
            return try await store.assignmentSnapshot()
        }.value
    }

    nonisolated static func apply(container: ModelContainer, assignments: [PeopleFaceAssignment], snapshots: [PeopleFaceSnapshot]) async throws {
        try await Task.detached(priority: .utility) {
            let store = PeopleScanStore(modelContainer: container)
            try await store.apply(assignments: assignments, snapshots: snapshots)
        }.value
    }

    func start() {
        guard isAvailable, let container else {
            state = .unavailable
            return
        }
        let scanID = UUID()
        activeScanID = scanID
        state = .scanning
        LibraryDecisions.shared.set(true, forKey: Self.unfinishedKey)
        progress = PeopleScanDisplayProgress(completed: 0, total: 0, skippedUnavailable: 0, isPaused: false)
        let embedder = self.embedder
        let coordinator = self.coordinator
        task = Task { @MainActor [weak self] in
            await coordinator.run { [weak self] in
                await self?.runScan(container: container, embedder: embedder, scanID: scanID)
            }
            guard let self, self.activeScanID == scanID else { return }
            self.task = nil
            if self.requestedAgain {
                self.requestedAgain = false
                self.scanIfNeeded()
            }
        }
    }

    private func runScan(container: ModelContainer, embedder: any FaceEmbedder, scanID: UUID) async {
        do {
            guard activeScanID == scanID else { return }
            let descriptors = try await Self.pendingDescriptors(container: container)
            let total = descriptors.count
            progress = PeopleScanDisplayProgress(completed: 0, total: total, skippedUnavailable: 0, isPaused: false)
            let pipeline = PeopleScanPipeline(embedder: embedder)
            activePipeline = pipeline
            var completed = 0
            var skippedUnavailable = 0
            for batch in stride(from: 0, to: descriptors.count, by: 16) {
                try Task.checkCancellation()
                let end = min(batch + 16, descriptors.count)
                var batchResults: [PeopleScanResult] = []
                var batchScannedIDs: [String] = []
                var batchFailedIDs: [String] = []
                for (offset, descriptor) in descriptors[batch..<end].enumerated() {
                    try Task.checkCancellation()
                    if let image = await PeopleImageLoader.load(descriptor, allowDownload: false) {
                        try Task.checkCancellation()
                        let batchBase = completed + offset
                        let skippedBeforeImage = skippedUnavailable
                        let results = await pipeline.scanDetailed([PeopleScanItem(id: descriptor.id, image: image)]) { [weak self] scanProgress in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeScanID == scanID, self.state == .scanning else { return }
                                self.progress = PeopleScanDisplayProgress(completed: batchBase + scanProgress.completed, total: total, skippedUnavailable: skippedBeforeImage, isPaused: scanProgress.isPaused)
                            }
                        }
                        // No result: the pass was stopped before this photo.
                        guard let result = results.first else { continue }
                        batchResults.append(result)
                        if result.failed {
                            batchFailedIDs.append(descriptor.id)
                        } else {
                            batchScannedIDs.append(descriptor.id)
                        }
                    } else {
                        skippedUnavailable += 1
                        progress = PeopleScanDisplayProgress(completed: completed + offset + 1, total: total, skippedUnavailable: skippedUnavailable, isPaused: false)
                    }
                }
                try Task.checkCancellation()
                try await Self.save(container: container, results: batchResults, scannedIDs: batchScannedIDs, failedIDs: batchFailedIDs)
                completed += end - batch
                progress = PeopleScanDisplayProgress(completed: completed, total: total, skippedUnavailable: skippedUnavailable, isPaused: false)
            }
            guard !Task.isCancelled else { throw CancellationError() }
            var snapshot: PeopleStoreAssignmentSnapshot
            var assignments: PeopleAssignmentResult
            repeat {
                // In Low Power Mode or on a hot Mac the grouping waits, checking
                // every 30 seconds like the face scan, and then runs, instead of
                // giving up until the next launch or import.
                while FaceClustering.isPowerPaused {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                }
                let current = try await Self.assignmentSnapshot(container: container)
                snapshot = current
                let assignmentTask = Task.detached(priority: .utility) {
                    guard !Task.isCancelled else { return PeopleAssignmentResult(assignments: [], clusteringStopped: true) }
                    return PeopleScanController.makeAssignmentsResult(
                        faces: current.faces,
                        people: current.people,
                        declinedPairs: PeopleStoreActions.declinedPairs(),
                        sameCards: PeopleStoreActions.sameCardAnswers()
                    )
                }
                assignments = await withTaskCancellationHandler(operation: {
                    await assignmentTask.value
                }, onCancel: {
                    assignmentTask.cancel()
                })
                try Task.checkCancellation()
            } while assignments.clusteringStopped && FaceClustering.isPowerPaused
            guard !assignments.clusteringStopped else {
                guard activeScanID == scanID else { return }
                activePipeline = nil
                state = .idle
                return
            }
            try await Self.apply(container: container, assignments: assignments.assignments, snapshots: snapshot.faces)
            // Keep the remaining questions for the screen that asks them.
            PeopleStoreActions.storeQuestions(assignments.questions)
            // The grouping version moves only after the write-back succeeded,
            // so an interrupted run regroups on the next start.
            LibraryDecisions.shared.set(PeopleScanStore.groupingVersion, forKey: PeopleScanStore.groupingVersionKey)
            LibraryDecisions.shared.removeObject(forKey: Self.unfinishedKey)
            guard activeScanID == scanID else { return }
            activePipeline = nil
            state = .finished
        } catch is CancellationError {
            guard activeScanID == scanID else { return }
            activePipeline = nil
            state = .idle
        } catch {
            // It ended on its own; the next import tries again, not every launch.
            LibraryDecisions.shared.removeObject(forKey: Self.unfinishedKey)
            guard activeScanID == scanID else { return }
            activePipeline = nil
            state = .failed
        }
    }

    func cancel() {
        activeScanID = UUID()
        if state == .scanning { state = .idle }
        let pipeline = activePipeline
        activePipeline = nil
        task = nil
        if let pipeline {
            Task { await pipeline.cancel() }
        }
        let coordinator = self.coordinator
        Task { await coordinator.cancel() }
    }

    /// Every face is grouped by `PeopleAssignmentPlanner.plan` on every run, so
    /// a person stays one card across imports. The plan reads the confirmed
    /// faces themselves, so `people` is only there for its callers. A face whose
    /// embedding does not decode keeps its assignment and takes no part in the
    /// plan.
    nonisolated static func makeAssignmentsResult(
        faces: [PeopleFaceSnapshot],
        people: [PeoplePersonSnapshot],
        declinedPairs: Set<String> = [],
        sameCards: [PeopleSameCardAnswer] = [],
        shouldStop: (@Sendable () -> Bool)? = nil
    ) -> PeopleAssignmentResult {
        let originalAssignments: [PeopleFaceAssignment] = faces.map { (face: PeopleFaceSnapshot) -> PeopleFaceAssignment in
            PeopleFaceAssignment(
                id: face.id,
                personID: face.personID,
                clusterID: face.clusterID,
                confirmed: face.confirmed,
                assignmentSource: face.assignmentSource
            )
        }
        var plannerFaces: [PeoplePlannerFace] = []
        var plannerIndices: [Int] = []
        plannerFaces.reserveCapacity(faces.count)
        plannerIndices.reserveCapacity(faces.count)
        for (index, face) in faces.enumerated() {
            // The planner needs a real vector; an empty embedding is as
            // unusable as one that does not decode.
            guard let vector = decode(face.embedding), !vector.isEmpty else { continue }
            let rejected: Set<String> = Set(face.rejectedPersonIDs.split(separator: ",").map(String.init))
            // A face without a photo gets a photo id of its own, so the
            // one-face-per-photo rule never pairs it with another face.
            let photoID: String = face.mediaID.isEmpty ? "face:\(face.id)" : face.mediaID
            // A person's centre is built from the faces the owner named; an
            // older auto row that is merely marked confirmed must not move it.
            let isUserConfirmed: Bool = face.confirmed && face.assignmentSource == "user"
            plannerFaces.append(PeoplePlannerFace(
                id: face.id,
                embedding: vector,
                quality: face.quality,
                photoID: photoID,
                day: face.day,
                personID: face.personID,
                isUserConfirmed: isUserConfirmed,
                rejectedPersonIDs: rejected
            ))
            plannerIndices.append(index)
        }
        let stop = shouldStop ?? { Task.isCancelled || FaceClustering.isPowerPaused }
        guard let plan = PeopleAssignmentPlanner.plan(
            plannerFaces,
            declinedPairs: declinedPairs,
            sameCards: sameCards,
            shouldStop: stop
        ) else {
            // Stopped: nothing is regrouped, the next run starts over.
            return PeopleAssignmentResult(assignments: originalAssignments, clusteringStopped: true)
        }
        var assignments = originalAssignments
        for (position, plannerIndex) in plannerIndices.enumerated() {
            let planned = plan.assignments[position]
            // A face the owner named, or one that is marked confirmed, keeps its
            // person from the start; only the planner's centre rule changed.
            let face = faces[plannerIndex]
            guard !(face.confirmed || face.assignmentSource == "user") else { continue }
            assignments[plannerIndex].personID = planned.personID
            assignments[plannerIndex].clusterID = planned.clusterID
            assignments[plannerIndex].confirmed = false
            assignments[plannerIndex].assignmentSource = "auto"
        }
        return PeopleAssignmentResult(assignments: assignments, clusteringStopped: false, questions: plan.questions)
    }

    nonisolated private static func decode(_ data: Data) -> [Float]? {
        guard data.count % MemoryLayout<Float>.size == 0 else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

}

enum PeopleStoreActions {
    /// The owner's rule: a person needs at least this many faces to be a card
    /// (the same number as `PeopleGroupingParameters.minSize`, which the
    /// grouping uses). Fewer are loose faces, never a card and never a
    /// "same person?" question.
    static let minimumCardFaces = 3
    /// Local person IDs the user chose to keep apart from a same-named person.
    /// Only opaque IDs are stored here, never names, faces or embeddings.
    static let keepSeparateKey = PeopleDecisionKeys.keepSeparate
    /// Person ID (or `groupKey` of an unnamed group) → face ID of the key
    /// photo the user picked. Opaque IDs only.
    static let keyFacesKey = PeopleDecisionKeys.keyFaces
    /// Pair keys of the "same person?" questions, in asking order. Opaque IDs only.
    static let questionsKey = PeopleDecisionKeys.questions
    /// Pair keys the user answered "no". A "no" is never asked again.
    static let declinedPairsKey = PeopleDecisionKeys.declinedPairs
    /// "Yes, same person" answers between two unnamed cards, one entry per
    /// answer: the face IDs of each card, comma-separated, the two cards joined
    /// by "|". Opaque IDs only. Every grouping run joins the two cards again
    /// (`PeopleAssignmentPlanner`, rule 3b), so a new import cannot split them.
    static let sameCardsKey = PeopleDecisionKeys.sameCards

    /// Where an unnamed group's key face is kept until it gets a name.
    static func groupKey(_ clusterID: String) -> String { "cluster." + clusterID }

    static func keyFaceID(for personID: String, defaults: any DecisionStore = LibraryDecisions.shared) -> String? {
        (defaults.dictionary(forKey: keyFacesKey) as? [String: String])?[personID]
    }

    static func setKeyFace(_ faceID: String?, for personID: String, defaults: any DecisionStore = LibraryDecisions.shared) {
        var faces = (defaults.dictionary(forKey: keyFacesKey) as? [String: String]) ?? [:]
        faces[personID] = faceID
        if faces.isEmpty { defaults.removeObject(forKey: keyFacesKey) } else { defaults.set(faces, forKey: keyFacesKey) }
    }

    /// Two person names are the same when they match after trimming, ignoring
    /// case and full-width/half-width forms (so "Ａｌｉｃｅ" equals "alice").
    static func namesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        let left = (lhs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let right = (rhs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left.compare(right, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    static func keepSeparateIDs(_ defaults: any DecisionStore = LibraryDecisions.shared) -> Set<String> {
        Set(defaults.stringArray(forKey: keepSeparateKey) ?? [])
    }

    static func setKeepSeparate(_ personID: String, _ isSeparate: Bool, defaults: any DecisionStore = LibraryDecisions.shared) {
        var ids = keepSeparateIDs(defaults)
        let changed = isSeparate ? ids.insert(personID).inserted : ids.remove(personID) != nil
        guard changed else { return }
        if ids.isEmpty { defaults.removeObject(forKey: keepSeparateKey) } else { defaults.set(ids.sorted(), forKey: keepSeparateKey) }
    }

    // MARK: - "Same person?" questions

    static func storedQuestions(_ defaults: any DecisionStore = LibraryDecisions.shared) -> [String] {
        defaults.stringArray(forKey: questionsKey) ?? []
    }

    /// Saves the planner's questions as pair keys: same order, no duplicates.
    static func storeQuestions(_ questions: [PeoplePlannerQuestion], defaults: any DecisionStore = LibraryDecisions.shared) {
        var seen = Set<String>()
        let keys: [String] = questions.compactMap { (question: PeoplePlannerQuestion) -> String? in
            let key = PeopleAssignmentPlanner.pairKey(question.first, question.second)
            return seen.insert(key).inserted ? key : nil
        }
        if keys.isEmpty { defaults.removeObject(forKey: questionsKey) } else { defaults.set(keys, forKey: questionsKey) }
    }

    static func declinedPairs(_ defaults: any DecisionStore = LibraryDecisions.shared) -> Set<String> {
        Set(defaults.stringArray(forKey: declinedPairsKey) ?? [])
    }

    static func sameCardAnswers(_ defaults: any DecisionStore = LibraryDecisions.shared) -> [PeopleSameCardAnswer] {
        (defaults.stringArray(forKey: sameCardsKey) ?? []).compactMap { (entry: String) -> PeopleSameCardAnswer? in
            let halves = entry.split(separator: "|", omittingEmptySubsequences: false)
            guard halves.count == 2 else { return nil }
            let first: Set<String> = Set(halves[0].split(separator: ",").map(String.init))
            let second: Set<String> = Set(halves[1].split(separator: ",").map(String.init))
            guard !first.isEmpty, !second.isEmpty else { return nil }
            return PeopleSameCardAnswer(first: first, second: second)
        }
    }

    /// The most faces kept per card for one answer. The planner finds a card
    /// again by where most of these faces landed, so a sample works as well as
    /// every face, and a library of large cards keeps the list small.
    static let sameCardSampleSize = 50

    /// Keeps a "yes" between two unnamed cards: the faces each card holds now
    /// (up to ``sameCardSampleSize`` each).
    static func rememberSameCards(first: [String], second: [String], defaults: any DecisionStore = LibraryDecisions.shared) {
        guard !first.isEmpty, !second.isEmpty else { return }
        let firstSample: [String] = Array(first.sorted().prefix(sameCardSampleSize))
        let secondSample: [String] = Array(second.sorted().prefix(sameCardSampleSize))
        let entry: String = firstSample.joined(separator: ",") + "|" + secondSample.joined(separator: ",")
        var stored: [String] = defaults.stringArray(forKey: sameCardsKey) ?? []
        guard !stored.contains(entry) else { return }
        stored.append(entry)
        defaults.set(stored, forKey: sameCardsKey)
    }

    /// Inverse of `PeopleAssignmentPlanner.pairKey`: "person:<id>" /
    /// "cluster:<id>" halves joined by "|".
    static func sides(of pairKey: String) -> (PeoplePlannerSide, PeoplePlannerSide)? {
        let halves = pairKey.split(separator: "|", omittingEmptySubsequences: false)
        guard halves.count == 2,
              let first = side(of: String(halves[0])),
              let second = side(of: String(halves[1]))
        else { return nil }
        return (first, second)
    }

    /// One "person:<id>" or "cluster:<id>" half of a pair key.
    private static func side(of half: String) -> PeoplePlannerSide? {
        guard let colon = half.firstIndex(of: ":") else { return nil }
        let kind = half[half.startIndex..<colon]
        let id = String(half[half.index(after: colon)...])
        guard !id.isEmpty else { return nil }
        switch kind {
        case "person": return .person(id)
        case "cluster": return .cluster(id)
        default: return nil
        }
    }

    /// "Yes, same person".
    /// - Person + cluster: every face with that clusterID and no person gets the
    ///   person, confirmed by the user, and loses that person from its rejected
    ///   list.
    /// - Cluster + cluster: the second cluster's faces take the first one's
    ///   clusterID (still unconfirmed), and the answer is kept with both
    ///   cards' faces, so later grouping runs keep the two together.
    /// - Person + person never happens; ignore it.
    /// Then the key leaves the stored questions. Save.
    static func answerSame(_ pairKey: String, observations: [FaceObservation], context: ModelContext, defaults: any DecisionStore = LibraryDecisions.shared) {
        if let (first, second) = sides(of: pairKey) {
            switch (first, second) {
            case let (.person(personID), .cluster(clusterID)),
                 let (.cluster(clusterID), .person(personID)):
                for face in observations where face.personID == nil && face.clusterID == clusterID {
                    face.personID = personID
                    face.clusterID = nil
                    face.confirmed = true
                    face.assignmentSource = "user"
                    var rejected = face.rejectedPersonIDSet
                    if rejected.remove(personID) != nil {
                        face.rejectedPersonIDs = rejected.sorted().joined(separator: ",")
                    }
                    face.updatedAt = .now
                }
            case let (.cluster(targetID), .cluster(mergedID)):
                let targetFaces: [String] = observations
                    .filter { (face: FaceObservation) -> Bool in face.personID == nil && face.clusterID == targetID }
                    .map(\.id)
                let mergedFaces: [String] = observations
                    .filter { (face: FaceObservation) -> Bool in face.personID == nil && face.clusterID == mergedID }
                    .map(\.id)
                rememberSameCards(first: targetFaces, second: mergedFaces, defaults: defaults)
                for face in observations where face.personID == nil && face.clusterID == mergedID {
                    face.clusterID = targetID
                    face.updatedAt = .now
                }
            case (.person, .person):
                break
            }
        }
        removeFromStoredQuestions(pairKey, defaults: defaults)
        if context.hasChanges { context.saveOrReport() }
    }

    /// "No". The key joins declinedPairs and leaves the stored questions.
    static func answerDifferent(_ pairKey: String, defaults: any DecisionStore = LibraryDecisions.shared) {
        var declined = declinedPairs(defaults)
        declined.insert(pairKey)
        defaults.set(declined.sorted(), forKey: declinedPairsKey)
        removeFromStoredQuestions(pairKey, defaults: defaults)
    }

    /// "Skip for now": the key moves to the end of the stored questions.
    static func skip(_ pairKey: String, defaults: any DecisionStore = LibraryDecisions.shared) {
        var stored = storedQuestions(defaults)
        stored.removeAll { (key: String) -> Bool in key == pairKey }
        stored.append(pairKey)
        defaults.set(stored, forKey: questionsKey)
    }

    /// The stored questions whose two sides still exist. A person side needs a
    /// visible person with at least one face. A cluster side needs at least
    /// ``minimumCardFaces`` faces with that clusterID and no person: a card
    /// that shrank below that is loose faces now, so its question is not asked.
    static func liveQuestions(observations: [FaceObservation], people: [Person], defaults: any DecisionStore = LibraryDecisions.shared) -> [String] {
        let visible = Set(people.filter { (person: Person) -> Bool in !person.hidden }.map(\.id))
        var peopleWithFaces = Set<String>()
        var clusterFaceCounts: [String: Int] = [:]
        for face in observations {
            if let personID = face.personID, visible.contains(personID) {
                peopleWithFaces.insert(personID)
            }
            if face.personID == nil, let clusterID = face.clusterID {
                clusterFaceCounts[clusterID, default: 0] += 1
            }
        }
        return storedQuestions(defaults).filter { (key: String) -> Bool in
            guard let (first, second) = sides(of: key) else { return false }
            return isLive(first, peopleWithFaces: peopleWithFaces, clusterFaceCounts: clusterFaceCounts)
                && isLive(second, peopleWithFaces: peopleWithFaces, clusterFaceCounts: clusterFaceCounts)
        }
    }

    private static func isLive(_ side: PeoplePlannerSide, peopleWithFaces: Set<String>, clusterFaceCounts: [String: Int]) -> Bool {
        switch side {
        case .person(let id): return peopleWithFaces.contains(id)
        case .cluster(let id): return (clusterFaceCounts[id] ?? 0) >= minimumCardFaces
        }
    }

    private static func removeFromStoredQuestions(_ pairKey: String, defaults: any DecisionStore) {
        var stored = storedQuestions(defaults)
        stored.removeAll { (key: String) -> Bool in key == pairKey }
        if stored.isEmpty { defaults.removeObject(forKey: questionsKey) } else { defaults.set(stored, forKey: questionsKey) }
    }

    private static func isOlder(_ lhs: Person, _ rhs: Person) -> Bool {
        (lhs.createdAt, lhs.id) < (rhs.createdAt, rhs.id)
    }

    /// The visible person a new name should merge into: the oldest non-hidden
    /// person with an equal name that the user has not kept separate.
    static func mergeCandidate(forName name: String, people: [Person], excluding excludedID: String? = nil, defaults: any DecisionStore = LibraryDecisions.shared) -> Person? {
        let separate = keepSeparateIDs(defaults)
        return people
            .filter { !$0.hidden && $0.id != excludedID && !separate.contains($0.id) && namesMatch($0.name, name) }
            .min(by: isOlder)
    }

    /// Names a group of faces as a user-confirmed person. With `target`, the
    /// faces join that existing person through ``merge``; otherwise a new
    /// person is created, optionally marked to stay apart from same-named people.
    @discardableResult
    static func name(
        faces: [FaceObservation],
        as name: String,
        mergingInto target: Person?,
        keepSeparate: Bool,
        people: [Person],
        observations: [FaceObservation],
        context: ModelContext,
        defaults: any DecisionStore = LibraryDecisions.shared
    ) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !faces.isEmpty else { return nil }
        let person = Person(name: value)
        context.insert(person)
        for face in faces {
            face.personID = person.id
            face.clusterID = nil
            face.confirmed = true
            face.assignmentSource = "user"
            face.updatedAt = .now
        }
        guard let target, !target.hidden, target.id != person.id else {
            if keepSeparate { setKeepSeparate(person.id, true, defaults: defaults) }
            return person.id
        }
        var seen = Set<ObjectIdentifier>()
        let allFaces = (faces + observations).filter { seen.insert(ObjectIdentifier($0)).inserted }
        merge(sourceID: person.id, into: target.id, people: people + [person], observations: allFaces, context: context, defaults: defaults)
        // Naming these faces is an explicit choice, so it overrides an older
        // "not this person" rejection of the same person.
        for face in faces {
            var rejected = face.rejectedPersonIDSet
            guard rejected.remove(target.id) != nil else { continue }
            face.rejectedPersonIDs = rejected.sorted().joined(separator: ",")
        }
        return target.id
    }

    /// "Ignore this group": the one button for a stranger the user does not
    /// want to name and for a game or cartoon character the detector takes for
    /// a face. The faces move to a new hidden, unnamed person, so they leave
    /// the page, and look-alike faces found later join them there instead of
    /// coming back as a group. Faces that already have a person are left alone.
    /// Returns nil when there was nothing to hide.
    @discardableResult
    static func ignore(faces: [FaceObservation], context: ModelContext) -> Person? {
        let free = faces.filter { (face: FaceObservation) -> Bool in face.personID == nil }
        guard !free.isEmpty else { return nil }
        let person = Person(id: UUID().uuidString, name: nil, hidden: true)
        context.insert(person)
        for face in free {
            face.personID = person.id
            face.clusterID = nil
            face.confirmed = true
            face.assignmentSource = "user"
            face.updatedAt = .now
        }
        context.saveOrReport()
        return person
    }

    /// The ignored groups ``ignore(faces:context:)`` makes: hidden people
    /// without a name, oldest first. A hidden person that has a name was
    /// hidden another way and is not an ignored group.
    static func ignoredPeople(_ people: [Person]) -> [Person] {
        people
            .filter { (person: Person) -> Bool in
                person.hidden && (person.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .sorted { (lhs: Person, rhs: Person) -> Bool in (lhs.createdAt, lhs.id) < (rhs.createdAt, rhs.id) }
    }

    /// Restores one ignored group: its faces go back to unnamed, unconfirmed
    /// faces with a "pending-" cluster ID, so the next scan groups them again,
    /// and the hidden person is deleted. Returns the faces it released.
    @discardableResult
    static func restoreIgnored(personID: String, observations: [FaceObservation], context: ModelContext) -> [FaceObservation] {
        let released: [FaceObservation] = observations.filter { (face: FaceObservation) -> Bool in
            face.personID == personID
        }
        for face in released {
            face.personID = nil
            face.clusterID = "pending-\(face.id)"
            face.confirmed = false
            face.assignmentSource = "auto"
            face.updatedAt = .now
        }
        let people: [Person] = (try? context.fetch(FetchDescriptor<Person>())) ?? []
        if let person = people.first(where: { (person: Person) -> Bool in person.id == personID }) {
            context.delete(person)
        }
        if context.hasChanges { context.saveOrReport() }
        return released
    }

    /// Merges visible people whose names are equal into the oldest of them,
    /// skipping anyone the user kept separate. Returns how many were merged.
    @discardableResult
    static func mergeDuplicateNames(people: [Person], observations: [FaceObservation], context: ModelContext, defaults: any DecisionStore = LibraryDecisions.shared) -> Int {
        let separate = keepSeparateIDs(defaults)
        let candidates = people
            .filter { !$0.hidden && !separate.contains($0.id) && $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
            .sorted(by: isOlder)
        var keepers: [Person] = []
        var merged = 0
        for person in candidates {
            if let keeper = keepers.first(where: { namesMatch($0.name, person.name) }) {
                merge(sourceID: person.id, into: keeper.id, people: people, observations: observations, context: context, defaults: defaults)
                merged += 1
            } else {
                keepers.append(person)
            }
        }
        return merged
    }

    static func merge(sourceID: String, into targetID: String, people: [Person], observations: [FaceObservation], context: ModelContext, defaults: any DecisionStore = LibraryDecisions.shared) {
        guard sourceID != targetID else { return }
        for face in observations where face.personID == sourceID {
            face.personID = targetID
            var rejected = face.rejectedPersonIDSet
            if rejected.remove(sourceID) != nil { rejected.insert(targetID) }
            face.rejectedPersonIDs = rejected.sorted().joined(separator: ",")
            face.updatedAt = .now
        }
        for face in observations {
            var rejected = face.rejectedPersonIDSet
            guard rejected.remove(sourceID) != nil else { continue }
            rejected.insert(targetID)
            face.rejectedPersonIDs = rejected.sorted().joined(separator: ",")
            face.updatedAt = .now
        }
        for group in (try? context.fetch(FetchDescriptor<UserGroup>())) ?? [] {
            var rules = group.rules
            var changed = false
            for index in rules.rules.indices where rules.rules[index].field == .person && rules.rules[index].value == sourceID {
                rules.rules[index].value = targetID
                changed = true
            }
            if changed { group.rules = rules; group.updatedAt = .now }
        }
        // The Library's person filter is a view setting, kept in user
        // defaults (a test passes its own suite as `defaults`).
        let filters: UserDefaults = (defaults as? UserDefaults) ?? .standard
        let key = "moments.library.person"
        if filters.string(forKey: key) == sourceID {
            filters.set(targetID, forKey: key)
        }
        setKeepSeparate(sourceID, false, defaults: defaults)
        setKeyFace(nil, for: sourceID, defaults: defaults)
        // The person kept keeps their relation, or takes the other's.
        PeopleRelationStore.merge(sourceID: sourceID, into: targetID, defaults: defaults)
        if let source = people.first(where: { $0.id == sourceID }) { context.delete(source) }
    }

    static func remove(face: FaceObservation) {
        if let personID = face.personID {
            face.reject(personID: personID)
        }
        face.personID = nil
        face.confirmed = false
        face.assignmentSource = "user"
        face.clusterID = nil
        face.updatedAt = .now
    }

    static func hide(person: Person) {
        person.hidden = true
        person.updatedAt = .now
    }
}

struct PeopleMediaDescriptor: Sendable {
    let id: String
    let bookmarkData: Data?
    let photosLocalIdentifier: String?

    init(id: String, bookmarkData: Data?, photosLocalIdentifier: String?) {
        self.id = id
        self.bookmarkData = bookmarkData
        self.photosLocalIdentifier = photosLocalIdentifier
    }

    init(_ item: MediaItem) {
        id = item.id
        bookmarkData = item.originalBookmarkData
        photosLocalIdentifier = item.photosLocalIdentifier
    }
}

/// Owns the write context away from the view's main-actor context. Each batch
/// is committed independently so cancellation can resume at the next item.
@ModelActor
actor PeopleScanStore {
    /// Bumped when the grouping rule changes: every existing library regroups
    /// once, so the new rule reaches photos that were scanned before it.
    static let groupingVersionKey = PeopleDecisionKeys.groupingVersion
    static let groupingVersion = 2

    func hasWork(defaults: any DecisionStore = LibraryDecisions.shared) throws -> Bool {
        if defaults.integer(forKey: Self.groupingVersionKey) < Self.groupingVersion { return true }
        let completedIDs = try completedScanIDs()
        var itemsDescriptor = FetchDescriptor<MediaItem>()
        itemsDescriptor.propertiesToFetch = [\.id, \.kindRaw, \.isScreenshot, \.ownerAccountID]
        let items = try modelContext.fetch(itemsDescriptor)
        // Screenshots are never scanned for faces and their faces never reach
        // the planner, so neither can ask for work: otherwise a screenshot with
        // an old pending face would start a scan on every visit for nothing.
        var screenshotIDs: Set<String> = []
        for item in items where item.isScreenshot { screenshotIDs.insert(item.id) }
        let needsFaceScan = items.contains { Self.scansFaces(in: $0) && !completedIDs.contains($0.id) }
        var facesDescriptor = FetchDescriptor<FaceObservation>()
        facesDescriptor.propertiesToFetch = [\.mediaID, \.personID, \.clusterID, \.confirmed, \.assignmentSource]
        let faces = try modelContext.fetch(facesDescriptor).filter { !screenshotIDs.contains($0.mediaID) }
        let needsClustering = faces.contains { $0.personID == nil && $0.clusterID?.hasPrefix("pending-") == true }
        return needsFaceScan || needsClustering || Self.hasSamePhotoSuggestions(faces)
    }

    /// True when an unnamed group or a machine-suggested person holds two faces
    /// from one photo, as groups made before the one-face-per-photo rule can.
    static func hasSamePhotoSuggestions(_ faces: [FaceObservation]) -> Bool {
        var seen = Set<String>()
        // Faces without a photo and faces the write-back never moves can't
        // make work; a loose face is on its own, so it is no group either.
        for face in faces where !face.mediaID.isEmpty && !face.confirmed && face.assignmentSource != "user" {
            let group: String
            if let personID = face.personID { group = "person:\(personID)" }
            else if let clusterID = face.clusterID, !clusterID.hasPrefix("pending-"), !clusterID.hasPrefix("loose-") { group = "cluster:\(clusterID)" }
            else { continue }
            if !seen.insert("\(group)|\(face.mediaID)").inserted { return true }
        }
        return false
    }

    func pendingDescriptors() throws -> [PeopleMediaDescriptor] {
        let completedIDs = try completedScanIDs()
        var itemsDescriptor = FetchDescriptor<MediaItem>()
        itemsDescriptor.propertiesToFetch = [\.id, \.kindRaw, \.isScreenshot, \.ownerAccountID, \.originalBookmarkData, \.photosLocalIdentifier]
        let items = try modelContext.fetch(itemsDescriptor)
        return items.compactMap { item in
            guard Self.scansFaces(in: item), !completedIDs.contains(item.id) else { return nil }
            return PeopleMediaDescriptor(item)
        }
    }

    /// Photos whose faces this Mac looks for: not videos; not screenshots,
    /// whose faces are game or cartoon faces (they get no scan record, and
    /// `hasWork` leaves them out too); and not the partner's photos, which
    /// come without the original or an Apple Photos reference, so there is
    /// nothing on this Mac to scan and every pass would try them in vain.
    static func scansFaces(in item: MediaItem) -> Bool {
        item.kind != .video && !item.isScreenshot && AuthorNames.isLocal(item.ownerAccountID)
    }

    /// Photos recorded as scanned. A record with a negative version is a
    /// photo whose scan failed that many times: it is still to be scanned.
    private func completedScanIDs() throws -> Set<String> {
        var recordsDescriptor = FetchDescriptor<FaceScanRecord>()
        recordsDescriptor.propertiesToFetch = [\.id, \.version]
        let records = try modelContext.fetch(recordsDescriptor)
        return Set(records.filter { $0.version > 0 }.map(\.id))
    }

    func save(results: [PeopleScanResult], scannedIDs: [String], failedIDs: [String] = [], version: Int) throws {
        // A fresh context per call: a long-lived context would serve faces it
        // inserted earlier from its cache, hiding edits made on the main context.
        let modelContext = ModelContext(modelContainer)
        // A photo whose scan failed is tried again (`ScanRetry`): its record
        // keeps the failed tries as a negative version, and what a failed
        // try found is kept only from its last try, which records it as
        // scanned.
        var tryAgain = Set<String>()
        for mediaID in failedIDs {
            let predicate = #Predicate<FaceScanRecord> { $0.id == mediaID }
            let record: FaceScanRecord? = try modelContext.fetch(FetchDescriptor<FaceScanRecord>(predicate: predicate)).first
            if let record, record.version > 0 { continue }
            let earlierFailures: Int = record.map { (record: FaceScanRecord) -> Int in -record.version } ?? 0
            let recorded: Int
            if let failures = ScanRetry.failuresToKeep(after: earlierFailures) {
                tryAgain.insert(mediaID)
                recorded = -failures
            } else {
                recorded = version
            }
            if let record {
                record.version = recorded
                record.scannedAt = .now
            } else {
                modelContext.insert(FaceScanRecord(id: mediaID, scannedAt: .now, version: recorded))
            }
        }
        let kept: [PeopleScanResult] = results.filter { (result: PeopleScanResult) -> Bool in !tryAgain.contains(result.mediaID) }
        var keys = Set<String>()
        for mediaID in Set(kept.map(\.mediaID)) {
            let predicate = #Predicate<FaceObservation> { $0.mediaID == mediaID }
            var descriptor = FetchDescriptor<FaceObservation>(predicate: predicate)
            descriptor.propertiesToFetch = [\.mediaID, \.rectX, \.rectY, \.rectWidth, \.rectHeight]
            keys.formUnion(try modelContext.fetch(descriptor).map { Self.key(mediaID: $0.mediaID, rect: ($0.rectX, $0.rectY, $0.rectWidth, $0.rectHeight)) })
        }
        for result in kept {
            for draft in result.faces {
                let key = Self.key(mediaID: result.mediaID, rect: draft.rect)
                guard keys.insert(key).inserted else { continue }
                let face = FaceObservation(
                    mediaID: result.mediaID,
                    rect: draft.rect,
                    embedding: draft.embedding,
                    cropData: draft.cropData,
                    quality: draft.quality,
                    assignmentSource: "auto"
                )
                face.clusterID = "pending-\(face.id)"
                modelContext.insert(face)
            }
        }
        for mediaID in scannedIDs {
            let predicate = #Predicate<FaceScanRecord> { $0.id == mediaID }
            if let record = try modelContext.fetch(FetchDescriptor<FaceScanRecord>(predicate: predicate)).first {
                // Read this time after failing before.
                if record.version <= 0 {
                    record.version = version
                    record.scannedAt = .now
                }
            } else {
                modelContext.insert(FaceScanRecord(id: mediaID, scannedAt: .now, version: version))
            }
        }
        try modelContext.save()
    }

    func assignmentSnapshot() throws -> PeopleStoreAssignmentSnapshot {
        // A fresh context per call: a long-lived context would serve faces it
        // inserted earlier from its cache, hiding edits made on the main context.
        let modelContext = ModelContext(modelContainer)
        var descriptor = FetchDescriptor<FaceObservation>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.propertiesToFetch = [\.id, \.mediaID, \.embedding, \.personID, \.clusterID, \.confirmed, \.rejectedPersonIDs, \.assignmentSource, \.createdAt, \.updatedAt, \.quality]
        // One fetch for the capture dates the planner's day rule needs.
        var itemsDescriptor = FetchDescriptor<MediaItem>()
        itemsDescriptor.propertiesToFetch = [\.id, \.captureDate, \.isScreenshot]
        var captureDates: [String: Date] = [:]
        var screenshotIDs: Set<String> = []
        for item in try modelContext.fetch(itemsDescriptor) {
            if let captureDate = item.captureDate { captureDates[item.id] = captureDate }
            if item.isScreenshot { screenshotIDs.insert(item.id) }
        }
        // Faces in screenshots are left out of the planner input entirely, so
        // their stored assignment is never rewritten. They stay in the store.
        let faces: [PeopleFaceSnapshot] = try modelContext.fetch(descriptor)
            .filter { !screenshotIDs.contains($0.mediaID) }
            .map { (face: FaceObservation) -> PeopleFaceSnapshot in
                let date = captureDates[face.mediaID]
                return PeopleFaceSnapshot(
                    id: face.id,
                    personID: face.personID,
                    clusterID: face.clusterID,
                    confirmed: face.confirmed,
                    assignmentSource: face.assignmentSource,
                    rejectedPersonIDs: face.rejectedPersonIDs,
                    embedding: face.embedding,
                    createdAt: face.createdAt,
                    updatedAt: face.updatedAt,
                    mediaID: face.mediaID,
                    quality: face.quality,
                    day: date.map { (date: Date) -> Double in
                        (date.timeIntervalSinceReferenceDate + Double(TimeZone.current.secondsFromGMT(for: date))) / 86_400
                    }
                )
            }
        var peopleDescriptor = FetchDescriptor<Person>()
        peopleDescriptor.propertiesToFetch = [\.id]
        let people = try modelContext.fetch(peopleDescriptor).map { PeoplePersonSnapshot(id: $0.id) }
        return PeopleStoreAssignmentSnapshot(faces: faces, people: people)
    }

    func apply(assignments: [PeopleFaceAssignment], snapshots: [PeopleFaceSnapshot]) throws {
        // A fresh context per call: a long-lived context would serve faces it
        // inserted earlier from its cache, hiding edits made on the main context.
        let modelContext = ModelContext(modelContainer)
        let snapshotsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        // One fetch for every face in this write-back instead of one per face.
        let faceIDs = assignments.map(\.id)
        var descriptor = FetchDescriptor<FaceObservation>(predicate: #Predicate { faceIDs.contains($0.id) })
        descriptor.propertiesToFetch = [\.id, \.personID, \.clusterID, \.confirmed, \.assignmentSource, \.updatedAt, \.rejectedPersonIDs]
        let facesByID = Dictionary(try modelContext.fetch(descriptor).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A person merged or removed while the scan ran must not get faces back;
        // such a face stays as it was and the next scan places it again.
        var peopleDescriptor = FetchDescriptor<Person>()
        peopleDescriptor.propertiesToFetch = [\.id]
        let livePersonIDs = Set(try modelContext.fetch(peopleDescriptor).map(\.id))
        for assignment in assignments {
            if let personID = assignment.personID, !livePersonIDs.contains(personID) { continue }
            guard let snapshot = snapshotsByID[assignment.id] else { continue }
            guard let face = facesByID[assignment.id],
                  face.updatedAt == snapshot.updatedAt,
                  face.personID == snapshot.personID,
                  face.confirmed == snapshot.confirmed,
                  face.assignmentSource == snapshot.assignmentSource,
                  face.rejectedPersonIDs == snapshot.rejectedPersonIDs else { continue }
            guard face.assignmentSource != "user", !face.confirmed else { continue }
            // Touch only faces whose assignment actually changed, so a scan does
            // not rewrite every face and force the People screen to recompute.
            guard face.personID != assignment.personID
                || face.clusterID != assignment.clusterID
                || face.confirmed != assignment.confirmed
                || face.assignmentSource != assignment.assignmentSource else { continue }
            face.personID = assignment.personID
            face.clusterID = assignment.clusterID
            face.confirmed = assignment.confirmed
            face.assignmentSource = assignment.assignmentSource
            face.updatedAt = .now
        }
        if modelContext.hasChanges { try modelContext.save() }
    }

    private static func key(mediaID: String, rect: (x: Double, y: Double, w: Double, h: Double)) -> String {
        let values = [rect.x, rect.y, rect.w, rect.h].map { String(format: "%.4f", $0) }.joined(separator: ",")
        return "\(mediaID)|\(values)"
    }
}

enum PeopleImageLoader {
    /// A photo about 2,000 pixels across. `allowDownload` is only for a
    /// photo someone opened; scanning and every other look at a photo use
    /// what is on this Mac, a smaller copy when the original is in iCloud.
    static func load(
        _ descriptor: PeopleMediaDescriptor,
        allowDownload: Bool,
        photoSource: any PhotosAssetSource = PhotoKitAssetSource.shared
    ) async -> CGImage? {
        if let localIdentifier = descriptor.photosLocalIdentifier,
           let image = await photoSource.thumbnailImage(forLocalIdentifier: localIdentifier, targetSize: CGSize(width: 2_000, height: 2_000), networkAccessAllowed: allowDownload) {
            return image
        }
        guard let bookmark = descriptor.bookmarkData,
              let resolved = try? OriginalMediaBookmark.resolve(bookmark) else { return nil }
        let scoped = resolved.url.startAccessingSecurityScopedResource()
        defer { if scoped { resolved.url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(resolved.url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2_000,
            kCGImageSourceShouldCache: false
        ] as CFDictionary)
    }
}

struct FaceCropView: View {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()
    let data: Data
    /// The face's own ID. `Data` hashes only its first 80 bytes, which are the
    /// same JPEG header for every crop, so a data-derived key could show one
    /// person's face in another person's slot.
    let cacheKey: String
    let size: CGFloat
    /// The page probe phase this crop was built in (DEBUG only).
    var probeToken: UInt64? = nil
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Paper.well
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1))
        .task(id: cacheKey) {
            let key = cacheKey as NSString
            if let cached = Self.cache.object(forKey: key) {
                image = cached
                #if DEBUG
                if let probeToken { PageProbe.thumbnailReady(token: probeToken) }
                #endif
                return
            }
            // Decoded once, off the main thread, straight into an image that
            // draws without decoding again.
            let decodeTask = Task.detached(priority: .utility) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                return ImageDecoding.image(from: data)
            }
            let decodedImage = await withTaskCancellationHandler(operation: {
                await decodeTask.value
            }, onCancel: {
                decodeTask.cancel()
            })
            guard !Task.isCancelled, let decodedImage else { return }
            let decoded = NSImage(cgImage: decodedImage, size: NSSize(width: decodedImage.width, height: decodedImage.height))
            Self.cache.setObject(decoded, forKey: key)
            image = decoded
            #if DEBUG
            if let probeToken { PageProbe.thumbnailReady(token: probeToken) }
            #endif
        }
    }
}

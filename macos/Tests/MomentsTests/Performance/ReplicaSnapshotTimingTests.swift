import Foundation
import QuartzCore
import SwiftData
import XCTest
@testable import Moments

/// The photo replica's launch snapshot on one synthetic library: how long a
/// launch takes until the replica answers, from a full read and from the
/// snapshot the launch before wrote; what writing and reading the snapshot
/// cost; and that what it answers from the snapshot is what the full read
/// has.
///
/// Only when asked, with the replica timing: `MOMENTS_REPLICA_TIMING_COUNT=<photos>`
/// (the manual macOS run's `replica_timing_count`). Everything is generated
/// and lives in a temporary folder; the user's store is never touched.
@MainActor
final class ReplicaSnapshotTimingTests: XCTestCase {
    private var lines: [String] = []

    func testLaunchFromASnapshotOnASyntheticLibrary() async throws {
        let environment: [String: String] = ProcessInfo.processInfo.environment
        guard let count = Int(environment["MOMENTS_REPLICA_TIMING_COUNT"] ?? ""), count > 0 else {
            throw XCTSkip("Set MOMENTS_REPLICA_TIMING_COUNT to time the replica's launch snapshot")
        }
        let saved: (enabled: Bool, snapshot: Bool, quiet: Double, check: Double, settle: Double) = (
            PhotoReplica.isEnabled, PhotoReplica.usesSnapshot, PhotoReplica.snapshotQuietSeconds, PhotoReplica.snapshotCheckDelaySeconds,
            PhotoReplica.snapshotSettleSeconds
        )
        PhotoReplica.isEnabled = true
        PhotoReplica.usesSnapshot = true
        // Written when this test asks; checked when it waits for the check.
        PhotoReplica.snapshotQuietSeconds = 3_600
        PhotoReplica.snapshotCheckDelaySeconds = 3_600
        // The library was just built: its saves are all noted by then.
        PhotoReplica.snapshotSettleSeconds = 0
        defer {
            PhotoReplica.isEnabled = saved.enabled
            PhotoReplica.usesSnapshot = saved.snapshot
            PhotoReplica.snapshotQuietSeconds = saved.quiet
            PhotoReplica.snapshotCheckDelaySeconds = saved.check
            PhotoReplica.snapshotSettleSeconds = saved.settle
        }
        let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-replica-snapshot-timing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storeURL: URL = folder.appending(path: "Moments.store")
        let built: String = try await PhotoReplicaTimingTests.makeLibrary(count: count, at: storeURL)
        lines.append("library: \(built)")
        try? await Task.sleep(for: .seconds(2))

        // A launch with no snapshot: everything is read.
        let first: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        var started: CFTimeInterval = CACurrentMediaTime()
        let full = PhotoReplica()
        full.start(container: first)
        var answered: Bool = await wait(timeout: 900) { () -> Bool in full.answersRecords }
        let fullAnswers: Double = Self.milliseconds(since: started)
        XCTAssertTrue(answered, "the full read never came in")
        let fullCurrent: Bool = await wait(timeout: 900) { () -> Bool in full.isCurrent }
        XCTAssertTrue(fullCurrent)
        let fullTables: ReplicaTables = try XCTUnwrap(full.snapshot()?.tables)
        lines.append(String(format: "launch without a snapshot: photos answered after | %.0f ms (a full read of %d photos)", fullAnswers, fullTables.recordByRow.count))

        started = CACurrentMediaTime()
        let written: Bool = await full.writeSnapshotNow()
        let writeTime: Double = Self.milliseconds(since: started)
        XCTAssertTrue(written, "the snapshot is written: \(full.lastSnapshotWriteFailure ?? "")")
        if !written { lines.append("snapshot NOT written: \(full.lastSnapshotWriteFailure ?? "?")") }
        let size: Int = (try? FileManager.default.attributesOfItem(atPath: storeURL.path + ".replica")[.size] as? Int) ?? 0
        lines.append(String(format: "snapshot written | %.1f MB, in %.0f ms (300 ms of it waiting for late save notices)", Double(size) / 1_048_576, writeTime))

        // The next launch, on a container of its own: from the snapshot. The
        // full read that checks it starts 2 s in.
        PhotoReplica.snapshotCheckDelaySeconds = 2
        let second: ModelContainer = try MomentsPersistence.makeContainer(url: storeURL)
        started = CACurrentMediaTime()
        let launched: CFTimeInterval = started
        let next = PhotoReplica()
        next.start(container: second)
        answered = await wait(timeout: 900) { () -> Bool in next.answersRecords || next.snapshotsDropped > 0 }
        let snapshotAnswers: Double = Self.milliseconds(since: started)
        XCTAssertEqual(next.snapshotsRead, 1, next.lastSnapshotDropReason ?? "")
        lines.append(String(format: "launch from the snapshot: photos answered after | %.0f ms; read: %@", snapshotAnswers, next.snapshotsRead == 1 ? "yes" : "NO, \(next.lastSnapshotDropReason ?? "?") \(next.lastSnapshotDropDetail ?? "")"))

        // Every photo's values as the full read has them.
        var same = 0
        var missing = 0
        for (_, record) in fullTables.recordByRow {
            guard let fromSnapshot = next.record(for: record.id) else {
                if !record.isDeleted { missing += 1 }
                continue
            }
            // Read in two containers: their place rows are never equal.
            if fromSnapshot.sameValuesApartFromRows(as: record) { same += 1 }
        }
        let live: Int = fullTables.recordByRow.reduce(0) { (sum: Int, entry: (key: PersistentIdentifier, value: PhotoRecord)) -> Int in sum + (entry.value.isDeleted ? 0 : 1) }
        XCTAssertEqual(same, live, "every live photo answered from the snapshot as the full read has it")
        XCTAssertEqual(missing, 0)
        lines.append("launch from the snapshot: live photos answered as the full read has them | \(same) of \(live)")

        // The full read that checks it.
        let generation: Int = next.generation
        let checked: Bool = await wait(timeout: 900) { () -> Bool in next.fullReads == 1 && next.isCurrent }
        XCTAssertTrue(checked, "the check never came in")
        let different: Int = next.changes(since: generation)?.photoIDs.count ?? -1
        XCTAssertEqual(different, 0, "the check finds the photos as the snapshot had them")
        lines.append(String(format: "check (a full read 2 s after the launch) | in %.0f ms after the launch; photos it found different: %d", Self.milliseconds(since: launched), different))

        withExtendedLifetime(first) {}
        withExtendedLifetime(second) {}
        let report: String = (["REPLICA-SNAPSHOT-BEGIN (\(count) photos; milliseconds unless marked)"] + lines + ["REPLICA-SNAPSHOT-END"]).joined(separator: "\n")
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private static func milliseconds(since started: CFTimeInterval) -> Double {
        (CACurrentMediaTime() - started) * 1_000
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline: Date = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

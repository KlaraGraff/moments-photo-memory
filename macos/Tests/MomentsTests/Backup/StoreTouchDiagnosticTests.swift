import MomentsCore
import SwiftData
import XCTest
@testable import Moments

/// TEMPORARY diagnostic (removed before merge): does something write the
/// test store after a test sets its modification time?
@MainActor
final class StoreTouchDiagnosticTests: XCTestCase {
    private func mtime(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func run(detached: Bool, rounds: Int) throws -> (touched: Int, wrongManifest: Int, notes: [String]) {
        var touched = 0
        var wrongManifest = 0
        var notes: [String] = []
        let target = Date.now.addingTimeInterval(365 * 86_400)
        for round in 0..<rounds {
            let folder = FileManager.default.temporaryDirectory.appending(path: "moments-diag-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let location = LibraryLocation(storeURL: folder.appending(path: "Moments.store"), correctionLogURL: folder.appending(path: "trip-corrections.jsonl"))
            let suite = "moments-diag-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            if detached {
                let scratch = folder.appending(path: "scratch/Moments.store")
                try FileManager.default.createDirectory(at: scratch.deletingLastPathComponent(), withIntermediateDirectories: true)
                let container: ModelContainer = try MomentsPersistence.makeContainer(url: scratch)
                container.mainContext.insert(MediaItem(id: "synthetic-a"))
                try container.mainContext.save()
                try LibraryBackup.copyDatabase(from: scratch, to: location.storeURL)
            } else {
                let container: ModelContainer = try MomentsPersistence.makeContainer(url: location.storeURL)
                container.mainContext.insert(MediaItem(id: "synthetic-a"))
                try container.mainContext.save()
            }
            let storePath = location.storeURL.path
            let walPath = storePath + "-wal"
            try FileManager.default.setAttributes([.modificationDate: target], ofItemAtPath: storePath)
            if FileManager.default.fileExists(atPath: walPath) {
                try FileManager.default.setAttributes([.modificationDate: target], ofItemAtPath: walPath)
            }
            let walAtSet = FileManager.default.fileExists(atPath: walPath)
            // Watch the store for 300 ms.
            var changedAfter: Double?
            let start = Date.now
            while Date.now.timeIntervalSince(start) < 0.3 {
                if let now = mtime(storePath), abs(now.timeIntervalSince(target)) > 0.5 {
                    changedAfter = Date.now.timeIntervalSince(start)
                    break
                }
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.005))
            }
            if let changedAfter {
                touched += 1
                if notes.count < 6 {
                    notes.append("round \(round): store written \(Int(changedAfter * 1000)) ms after its time was set; wal at set=\(walAtSet), wal now=\(FileManager.default.fileExists(atPath: walPath))")
                }
            }
            let backup = try LibraryBackup.makeBackup(.daily, location: location, defaults: defaults, now: target.addingTimeInterval(60))
            let recorded = LibraryBackup.readManifest(in: backup)?.sourceModifiedAt
            if recorded.map({ abs($0.timeIntervalSince(target)) > 1 }) ?? true {
                wrongManifest += 1
            }
        }
        return (touched, wrongManifest, notes)
    }

    func testWhetherSomethingWritesTheStoreAfterItsTimeIsSet() throws {
        let attached = try run(detached: false, rounds: 40)
        let detached = try run(detached: true, rounds: 40)
        print("STORE-TOUCH-DIAG attached: touched \(attached.touched)/40, manifest off \(attached.wrongManifest)/40")
        for note in attached.notes { print("STORE-TOUCH-DIAG attached \(note)") }
        print("STORE-TOUCH-DIAG detached: touched \(detached.touched)/40, manifest off \(detached.wrongManifest)/40")
        for note in detached.notes { print("STORE-TOUCH-DIAG detached \(note)") }
    }
}

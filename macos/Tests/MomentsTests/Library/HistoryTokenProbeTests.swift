import Foundation
import SwiftData
import XCTest
@testable import Moments

/// TEMPORARY probe for PR #351 (removed before merging): how macOS 15 and
/// 26 answer history reads by token, many times over, on throwaway stores.
/// Prints one PROBE line per kind of answer; never fails.
@MainActor
final class HistoryTokenProbeTests: XCTestCase {
    func testProbeHistoryTokens() throws {
        let rounds: Int = 60
        var tally: [String: Int] = [:]
        func note(_ key: String) { tally[key, default: 0] += 1 }
        let base: Date = Date(timeIntervalSince1970: 1_715_947_200)
        for round in 0..<rounds {
            let folder: URL = FileManager.default.temporaryDirectory.appending(path: "moments-token-probe-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let url: URL = folder.appending(path: "Moments.store")
            let first: ModelContainer = try MomentsPersistence.makeContainer(url: url)
            let context = ModelContext(first)
            for index in 0..<5 {
                context.insert(MediaItem(id: "photo-\(index)", captureDate: base.addingTimeInterval(Double(index))))
            }
            try context.save()
            let before: [DefaultHistoryTransaction] = try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
            let liveToken: DefaultHistoryToken = try XCTUnwrap(before.map { (transaction: DefaultHistoryTransaction) -> DefaultHistoryToken in transaction.token }.max())
            let data: Data = try JSONEncoder().encode(liveToken)
            let token: DefaultHistoryToken = try JSONDecoder().decode(DefaultHistoryToken.self, from: data)
            if round == 0 { print("PROBE token json \(String(decoding: data, as: UTF8.self))") }
            note("decoded==live \(token == liveToken)")

            // A save after the token.
            let photos: [MediaItem] = try context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate<MediaItem> { $0.id == "photo-2" }))
            for photo in photos { photo.title = "Synthetic title \(round)" }
            try context.save()

            // Read from another container, as the next launch does.
            let next: ModelContainer = try MomentsPersistence.makeContainer(url: url)
            let reader = ModelContext(next)
            var after = HistoryDescriptor<DefaultHistoryTransaction>()
            after.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token > token }
            note("pred > count=\((try? reader.fetchHistory(after).count).map(String.init) ?? "threw") (want 1)")
            var atOrAfter = HistoryDescriptor<DefaultHistoryTransaction>()
            atOrAfter.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token >= token }
            var same = HistoryDescriptor<DefaultHistoryTransaction>()
            same.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token == token }
            note("pred == count=\((try? reader.fetchHistory(same).count).map(String.init) ?? "threw") (want 1)")
            note("pred >= count=\((try? reader.fetchHistory(atOrAfter).count).map(String.init) ?? "threw") (want 2)")
            let all: [DefaultHistoryTransaction] = try reader.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
            let equal: Int = all.filter { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token == token }.count
            let greater: Int = all.filter { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token > token }.count
            note("all=\(all.count) mem== \(equal) (want 1) mem> \(greater) (want 1)")

            // The history up to the newest deleted.
            let newest: DefaultHistoryToken = try XCTUnwrap(all.map { (transaction: DefaultHistoryTransaction) -> DefaultHistoryToken in transaction.token }.max())
            var older = HistoryDescriptor<DefaultHistoryTransaction>()
            older.predicate = #Predicate<DefaultHistoryTransaction> { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token < newest }
            try context.deleteHistory(older)
            let third: ModelContainer = try MomentsPersistence.makeContainer(url: url)
            let late = ModelContext(third)
            let gone: String
            do { gone = "count=\(try late.fetchHistory(after).count)" } catch { gone = "threw" }
            let left: [DefaultHistoryTransaction] = try late.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
            let goneSame: String
            do { goneSame = "count=\(try late.fetchHistory(same).count)" } catch { goneSame = "threw" }
            note("deleted: pred == \(goneSame); pred > \(gone); left=\(left.count) mem== \(left.filter { (transaction: DefaultHistoryTransaction) -> Bool in transaction.token == token }.count)")
            note("mem: newest<token \(newest < token) token<newest \(token < newest) max==token \(newest == token)")
            try context.deleteHistory(HistoryDescriptor<DefaultHistoryTransaction>())
            let fourth: ModelContainer = try MomentsPersistence.makeContainer(url: url)
            let empty = ModelContext(fourth)
            let emptied: String
            do { emptied = "left=\(try empty.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).count) pred==\(try empty.fetchHistory(same).count)" } catch { emptied = "threw" }
            note("deleted all: \(emptied)")
            withExtendedLifetime((first, next, third, fourth)) {}
        }
        for (key, count) in tally.sorted(by: { (a: (key: String, value: Int), b: (key: String, value: Int)) -> Bool in a.key < b.key }) {
            print("PROBE \(count)x \(key)")
        }
    }
}

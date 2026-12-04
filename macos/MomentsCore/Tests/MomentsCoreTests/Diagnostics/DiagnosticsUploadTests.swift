import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MomentsCore

/// "Send Diagnostics…": what goes into the report's sync section, the
/// request to the relay, and how its answers are read.
final class DiagnosticsUploadTests: XCTestCase {
    private let marker = "ZZSECRET"

    // MARK: Sync section

    func testTheSyncSectionShowsStatesCountsAndCodes() {
        let sync = SyncDiagnostics(
            state: .sharedPartner,
            sharedChapters: 4,
            partnerJoined: true,
            changesWaiting: 12,
            isSyncing: false,
            lastSync: Date(timeIntervalSince1970: 1_796_331_764),
            lastSyncError: "CKErrorDomain/2 > CKErrorDomain/14"
        )
        let report = DiagnosticsReport(
            appVersion: "1.4.0", buildNumber: "52", systemVersion: "Version 15.6 (Build 24G84)",
            architecture: "arm64", language: "zh-Hans", sync: sync, counts: [], events: []
        )
        let text = report.text
        XCTAssertTrue(text.contains("macOS: Version 15.6 (Build 24G84)"), text)
        XCTAssertTrue(text.contains("language: zh-Hans"), text)
        XCTAssertTrue(text.contains("sync:\n  state: shared (partner side)\n  shared chapters: 4\n  partner joined: yes\n  changes waiting: 12\n  syncing now: no\n"), text)
        XCTAssertTrue(text.contains("  last sync: 2026-12-03T"), text)
        XCTAssertTrue(text.contains("  last sync error: CKErrorDomain/2 > CKErrorDomain/14\n  last sharing error: none\n"), text)
    }

    func testAReportWithoutSyncHasNoSyncSection() {
        let report = DiagnosticsReport(appVersion: "1", buildNumber: "1", systemVersion: "15.6", architecture: "arm64", counts: [], events: [])
        XCTAssertFalse(report.text.contains("sync:"))
        XCTAssertFalse(report.text.contains("language:"))
    }

    func testTheSystemLineCanSayIOS() {
        let report = DiagnosticsReport(appVersion: "1", buildNumber: "1", systemVersion: "26.1", systemName: "iOS", architecture: "arm64", counts: [], events: [])
        XCTAssertTrue(report.text.contains("\niOS: 26.1\n"))
    }

    func testASystemVersionInChineseKeepsItsNumbersApart() {
        XCTAssertEqual(DiagnosticsReport.version("版本26.7.2（版本号25G332）"), "26.7.2 25G332")
        XCTAssertEqual(DiagnosticsReport.version("Version 15.6 (Build 24G84)"), "Version 15.6 (Build 24G84)")
    }

    func testAnErrorMessageCannotBePassedAsASyncError() {
        let sync = SyncDiagnostics(
            state: .sharedOwner,
            lastSyncError: "Couldn't sync “\(marker)” at /Volumes/Synthetic",
            lastSharingError: "CKErrorDomain/9 > /Volumes/\(marker)/0"
        )
        XCTAssertNil(sync.lastSyncError)
        XCTAssertEqual(sync.lastSharingError, "CKErrorDomain/9")
        let text = DiagnosticsReport(appVersion: "1", buildNumber: "1", systemVersion: "15", architecture: "arm64", sync: sync, counts: [], events: []).text
        XCTAssertFalse(text.contains(marker))
        XCTAssertFalse(text.contains("/Volumes"))
    }

    func testErrorChainsKeepCodesFromPartialFailuresAndUnderlyingErrors() {
        let item = NSError(domain: "CKErrorDomain", code: 14, userInfo: [NSLocalizedDescriptionKey: "record \(marker) changed"])
        let other = NSError(domain: "CKErrorDomain", code: 11)
        let partial = NSError(domain: "CKErrorDomain", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "Failed to modify some records in \(marker)",
            "CKPartialErrors": ["recordA": item, "recordB": other, "recordC": item],
        ])
        XCTAssertEqual(DiagnosticSanitizer.errorChain(of: partial), "CKErrorDomain/2 > CKErrorDomain/11 > CKErrorDomain/14")

        let wrapped = NSError(domain: "CKErrorDomain", code: 4, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "NSURLErrorDomain", code: -1009),
        ])
        XCTAssertEqual(DiagnosticSanitizer.errorChain(of: wrapped), "CKErrorDomain/4 > NSURLErrorDomain/-1009")
        XCTAssertEqual(DiagnosticSanitizer.errorChain(of: NSError(domain: "A", code: 1)), "A/1")
    }

    // MARK: Endpoint

    func testTheEndpointIsBuiltOnlyFromAPlainHost() {
        XCTAssertEqual(DiagnosticsUpload.endpoint(host: " relay.example.workers.dev ")?.absoluteString, "https://relay.example.workers.dev/v1/feedback")
        XCTAssertEqual(DiagnosticsUpload.endpoint(host: "Relay.Example.dev")?.absoluteString, "https://relay.example.dev/v1/feedback")
        XCTAssertNil(DiagnosticsUpload.endpoint(host: nil))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: ""))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: "$(MOMENTS_FEEDBACK_HOST)"))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: "https://relay.example.dev"))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: "relay.example.dev/path"))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: "localhost"))
        XCTAssertNil(DiagnosticsUpload.endpoint(host: "user@relay.example.dev"))
    }

    // MARK: Request

    func testTheRequestCarriesTheReportAndTheAppTagAndNothingElse() throws {
        let endpoint = try XCTUnwrap(DiagnosticsUpload.endpoint(host: "relay.example.dev"))
        let report = "Moments diagnostics\nsync:\n  state: invited\n"
        let request = DiagnosticsUpload.request(
            to: endpoint,
            report: report,
            details: .init(appVersion: "1.4.0 (52)", platform: "macOS 15.6 · arm64", language: "zh-Hans"),
            boundary: "BOUNDARY"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=BOUNDARY")
        let body = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        let parts = body.components(separatedBy: "--BOUNDARY")
        // Preamble, meta, diagnostics, closing "--".
        XCTAssertEqual(parts.count, 4, body)
        XCTAssertTrue(parts[1].contains("name=\"meta\""))
        XCTAssertTrue(parts[2].contains("name=\"diagnostics\""))
        XCTAssertTrue(parts[2].hasSuffix("\r\n\r\n\(report)\r\n"), parts[2])
        XCTAssertEqual(parts[3], "--\r\n")

        let metaJSON = try XCTUnwrap(parts[1].components(separatedBy: "\r\n\r\n").last?.trimmingCharacters(in: .whitespacesAndNewlines))
        let meta = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(metaJSON.utf8)) as? [String: Any])
        XCTAssertEqual(meta["app"] as? String, "moments")
        XCTAssertEqual(meta["category"] as? String, "problem")
        XCTAssertEqual(meta["description"] as? String, "")
        XCTAssertEqual(meta["contact"] as? String, "")
        XCTAssertEqual(meta["app_version"] as? String, "1.4.0 (52)")
        XCTAssertEqual(meta["platform"] as? String, "macOS 15.6 · arm64")
        XCTAssertEqual(meta["ui_language"] as? String, "zh-Hans")
        XCTAssertEqual(Set(meta.keys), ["app", "category", "description", "contact", "app_version", "platform", "ui_language", "includes"])
    }

    func testAnOverlongReportIsCutToWhatTheRelayTakes() throws {
        let endpoint = try XCTUnwrap(DiagnosticsUpload.endpoint(host: "relay.example.dev"))
        let report = String(repeating: "x", count: DiagnosticsUpload.maxReportCharacters + 500)
        let request = DiagnosticsUpload.request(to: endpoint, report: report, details: .init(appVersion: "1", platform: "macOS", language: "en"), boundary: "B")
        let body = try XCTUnwrap(request.httpBody)
        // Byte counts: substring searches over 60,000 characters are slow on Linux.
        let empty = try XCTUnwrap(DiagnosticsUpload.request(to: endpoint, report: "", details: .init(appVersion: "1", platform: "macOS", language: "en"), boundary: "B").httpBody)
        XCTAssertEqual(body.count - empty.count, DiagnosticsUpload.maxReportCharacters)
        XCTAssertTrue(body.suffix(10).elementsEqual(Data("x\r\n--B--\r\n".utf8)))
    }

    // MARK: Answers

    func testTheRelaysAnswersAreReadSafely() {
        let ok = Data(#"{"ok":true,"id":"FB-20261203-K7Q2XM"}"#.utf8)
        XCTAssertEqual(DiagnosticsUpload.outcome(status: 200, body: ok), .success("FB-20261203-K7Q2XM"))
        XCTAssertEqual(DiagnosticsUpload.outcome(status: 429, body: Data(#"{"error":"rate_limited"}"#.utf8)), .failure(.tooMany))
        XCTAssertEqual(DiagnosticsUpload.outcome(status: 502, body: Data(#"{"error":"upstream"}"#.utf8)), .failure(.server(status: 502)))
        XCTAssertEqual(DiagnosticsUpload.outcome(status: 200, body: Data("<html>".utf8)), .failure(.server(status: 200)))
        // An id that isn't the relay's shape is never shown.
        let odd = Data(#"{"ok":true,"id":"FB-2026-<b>x</b>"}"#.utf8)
        XCTAssertEqual(DiagnosticsUpload.outcome(status: 200, body: odd), .failure(.server(status: 200)))
    }
}

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends a diagnostics report to the feedback relay, a small web service the
/// developer runs that turns it into a note in a private repository. The app
/// holds no key: the relay has the only credential.
///
/// Only the report's text goes out, plus the same version, system and
/// language the report already shows. Nothing is sent until the person has
/// seen that text and pressed Send.
///
/// The relay's address is not in the public repository. A build gets it
/// from the Info.plist key ``hostInfoKey`` (set from the gitignored
/// `Local.xcconfig`); without it, sending is not offered and the report can
/// only be saved as a file.
public enum DiagnosticsUpload {
    public static let hostInfoKey = "MomentsFeedbackHost"
    /// Tells the relay which app this is, so it files it apart from others.
    public static let appTag = "moments"
    /// The relay refuses anything longer.
    public static let maxReportCharacters = 60_000

    /// `https://<host>/v1/feedback` for a plain host name such as
    /// "feedback.example.workers.dev"; nil for an empty value, an unexpanded
    /// build setting or anything that isn't a bare host.
    public static func endpoint(host: String?) -> URL? {
        guard let host = host?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty,
              host.count <= 253, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              host.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-")
              }) else { return nil }
        return URL(string: "https://\(host.lowercased())/v1/feedback")
    }

    public struct Details: Equatable, Sendable {
        public var appVersion: String
        /// "macOS 15.6 · arm64"
        public var platform: String
        public var language: String

        public init(appVersion: String, platform: String, language: String) {
            self.appVersion = appVersion
            self.platform = platform
            self.language = language
        }
    }

    /// The relay's form: `meta` (JSON) and `diagnostics` (the report text).
    public static func request(
        to endpoint: URL,
        report: String,
        details: Details,
        boundary: String = "moments-\(UUID().uuidString)"
    ) -> URLRequest {
        let meta: [String: Any] = [
            "app": appTag,
            "category": "problem",
            "description": "",
            "contact": "",
            "app_version": clipped(details.appVersion, 40),
            "platform": clipped(details.platform, 80),
            "ui_language": clipped(details.language, 20),
            "includes": ["system": true, "task_logs": 0, "files": [String](), "images": 0] as [String: Any],
        ]
        let metaData = (try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])) ?? Data("{}".utf8)
        var body = Data()
        func field(_ name: String, _ value: Data, type: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n".utf8))
            body.append(Data("Content-Type: \(type)\r\n\r\n".utf8))
            body.append(value)
            body.append(Data("\r\n".utf8))
        }
        field("meta", metaData, type: "application/json; charset=utf-8")
        field("diagnostics", Data(clipped(report, maxReportCharacters).utf8), type: "text/plain; charset=utf-8")
        body.append(Data("--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Moments-Diagnostics", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    public enum Failure: Equatable, Sendable, Error {
        /// No connection, or it timed out.
        case offline
        /// More than the relay takes from one place in an hour.
        case tooMany
        /// The relay answered with an error.
        case server(status: Int)
    }

    /// The reference number ("FB-20261203-K7Q2XM") from the relay's answer.
    public static func outcome(status: Int, body: Data) -> Result<String, Failure> {
        if status == 429 { return .failure(.tooMany) }
        guard (200..<300).contains(status),
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object["ok"] as? Bool == true,
              let id = object["id"] as? String,
              let safe = referenceNumber(id) else {
            return .failure(.server(status: status))
        }
        return .success(safe)
    }

    /// Accepts only the relay's own shape: FB-, eight digits, -, six letters.
    static func referenceNumber(_ text: String) -> String? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "FB", parts[1].count == 8, parts[1].allSatisfy(\.isASCII), parts[1].allSatisfy(\.isNumber),
              parts[2].count == 6, parts[2].allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return text
    }

    /// Posts the report and returns its reference number.
    public static func send(_ request: URLRequest, session: URLSession = .shared) async -> Result<String, Failure> {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return outcome(status: status, body: data)
        } catch {
            return .failure(.offline)
        }
    }

    private static func clipped(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit))
    }
}

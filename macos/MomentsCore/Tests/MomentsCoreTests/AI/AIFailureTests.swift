import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import MomentsCore

/// What each documented failure of an AI service means. The statuses and
/// error bodies follow the providers' public error pages (OpenAI "Error
/// codes", DeepSeek "Error Codes", Anthropic "Errors"); the messages are
/// typical examples, the keys and accounts made up.
final class AIFailureTests: XCTestCase {
    private func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    /// OpenAI's shape, which DeepSeek and most other services copy.
    private func openAI(_ message: String, type: String? = nil, code: String? = nil) -> Data {
        var error: [String: Any] = ["message": message, "param": NSNull()]
        error["type"] = type ?? NSNull()
        error["code"] = code ?? NSNull()
        return json(["error": error])
    }

    private func anthropic(_ type: String, _ message: String, errorCode: String? = nil) -> Data {
        var error: [String: Any] = ["type": type, "message": message]
        if let errorCode { error["details"] = ["error_code": errorCode] }
        return json(["type": "error", "error": error, "request_id": "req_test"])
    }

    private func kind(_ status: Int, _ body: Data, headers: [String: String] = [:]) -> AIFailure.Kind {
        AIFailure.http(status: status, headers: headers, body: body).kind
    }

    func testOpenAIErrorsByWhatToDo() {
        XCTAssertEqual(kind(401, openAI("Incorrect API key provided: sk-test****0000.", type: "invalid_request_error", code: "invalid_api_key")), .badKey)
        XCTAssertEqual(kind(401, openAI("You must be a member of an organization to use the API.", type: "invalid_request_error", code: "no_organization")), .badKey)
        XCTAssertEqual(kind(403, openAI("Country, region, or territory not supported", type: "request_forbidden", code: "unsupported_country_region_territory")), .regionNotServed)
        XCTAssertEqual(kind(429, openAI("You exceeded your current quota, please check your plan and billing details.", type: "insufficient_quota", code: "insufficient_quota")), .quotaUsedUp)
        XCTAssertEqual(kind(429, openAI("Your organization has no prepaid credits remaining.", type: "insufficient_quota", code: "credit_balance_exhausted")), .quotaUsedUp)
        XCTAssertEqual(kind(429, openAI("Your organization has no prepaid credits remaining.", type: "billing_error", code: "credit_balance_exhausted")), .noBalance)
        XCTAssertEqual(kind(429, openAI("Project spend limit reached.", type: "insufficient_quota", code: "project_spend_limit_exceeded")), .quotaUsedUp)
        XCTAssertEqual(kind(429, openAI("API key spend limit reached.", type: "requests", code: "api_key_spend_limit_exceeded")), .quotaUsedUp)
        XCTAssertEqual(kind(429, openAI("Rate limit reached for gpt in organization org-test on requests per min (RPM): Limit 3, Used 3, Requested 1. Please try again in 20s.", type: "requests", code: "rate_limit_exceeded")), .rateLimited)
        XCTAssertEqual(kind(429, openAI("Your request rate increased too quickly.", type: "rate_limit_error", code: "slow_down")), .rateLimited)
        XCTAssertEqual(kind(500, openAI("The server had an error while processing your request. Sorry about that!", type: "server_error")), .serverError)
        XCTAssertEqual(kind(503, openAI("The server is overloaded or not ready yet.", type: "service_unavailable_error", code: "server_is_overloaded")), .overloaded)

        let missing = AIFailure.http(status: 404, body: openAI("The model `e404` does not exist or you do not have access to it.", type: "invalid_request_error", code: "model_not_found"), model: "e404")
        XCTAssertEqual(missing.kind, .modelNotFound)
        XCTAssertEqual(missing.model, "e404")
        XCTAssertEqual(missing.detail, "The model `e404` does not exist or you do not have access to it.")
        XCTAssertEqual(missing.status, 404)
    }

    func testDeepSeekErrorsByWhatToDo() {
        XCTAssertEqual(kind(400, openAI("Invalid request body format.", type: "invalid_request_error")), .badRequest)
        XCTAssertEqual(kind(401, openAI("Authentication Fails, Your api key is invalid", type: "authentication_error", code: "invalid_request_error")), .badKey)
        XCTAssertEqual(kind(402, openAI("Insufficient Balance", type: "unknown_error", code: "invalid_request_error")), .noBalance)
        XCTAssertEqual(kind(422, openAI("Invalid Parameters", type: "invalid_request_error")), .badRequest)
        XCTAssertEqual(kind(429, openAI("Rate Limit Reached", type: "rate_limit_error")), .rateLimited)
        XCTAssertEqual(kind(500, openAI("Server Error")), .serverError)
        XCTAssertEqual(kind(503, openAI("Server Overloaded")), .overloaded)
        XCTAssertEqual(kind(504, openAI("Gateway Timeout")), .serverError)
    }

    func testAnthropicErrorsByWhatToDo() {
        XCTAssertEqual(kind(400, anthropic("invalid_request_error", "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits.")), .noBalance)
        XCTAssertEqual(kind(400, anthropic("invalid_request_error", "max_tokens: Field required")), .badRequest)
        XCTAssertEqual(kind(401, anthropic("authentication_error", "invalid x-api-key")), .badKey)
        XCTAssertEqual(kind(402, anthropic("billing_error", "There's an issue with your billing or payment information.")), .noBalance)
        XCTAssertEqual(kind(403, anthropic("permission_error", "Your API key does not have permission to use the specified resource.")), .forbidden)
        XCTAssertEqual(kind(403, anthropic("forbidden", "Request not allowed")), .regionNotServed)
        XCTAssertEqual(kind(404, anthropic("not_found_error", "model: claude-nonexistent")), .modelNotFound)
        XCTAssertEqual(kind(413, anthropic("request_too_large", "Request exceeds the maximum allowed number of bytes.")), .badRequest)
        XCTAssertEqual(kind(429, anthropic("rate_limit_error", "Number of request tokens has exceeded your per-minute rate limit.")), .rateLimited)
        XCTAssertEqual(kind(429, anthropic("rate_limit_error", "You have reached your API usage limits.", errorCode: "enforced_spend_limit_reached")), .quotaUsedUp)
        XCTAssertEqual(kind(500, anthropic("api_error", "Internal server error")), .serverError)
        XCTAssertEqual(kind(504, anthropic("timeout_error", "The request timed out while processing.")), .serverError)
        XCTAssertEqual(kind(529, anthropic("overloaded_error", "Overloaded")), .overloaded)
    }

    func testOtherServicesShapes() {
        // A gateway's web page: its title is the detail.
        let page = Data("<html>\r\n<head><title>502 Bad Gateway</title></head>\r\n<body><center><h1>502 Bad Gateway</h1></center><hr><center>nginx</center></body></html>".utf8)
        let gateway = AIFailure.http(status: 502, body: page)
        XCTAssertEqual(gateway.kind, .serverError)
        XCTAssertEqual(gateway.detail, "502 Bad Gateway")
        // A wrong path: a 404 that names no model is no service at the address.
        XCTAssertEqual(kind(404, Data("404 page not found".utf8)), .addressNotFound)
        XCTAssertEqual(kind(405, Data()), .addressNotFound)
        // A local model server that names the model in a plain error string.
        XCTAssertEqual(kind(404, json(["error": "model \"llama9\" not found, try pulling it first"])), .modelNotFound)
        // An error wrapped in a list, a bad key answered with 400.
        let listed = json([["error": ["code": 400, "message": "API key not valid. Please pass a valid API key.", "status": "INVALID_ARGUMENT"]]])
        XCTAssertEqual(kind(400, listed), .badKey)
        // A Chinese balance message.
        XCTAssertEqual(kind(403, openAI("账户余额不足，请充值后再试")), .noBalance)
        // Unknown statuses keep the service's words.
        let teapot = AIFailure.http(status: 418, body: openAI("I'm a teapot"))
        XCTAssertEqual(teapot.kind, .other)
        XCTAssertEqual(teapot.detail, "I'm a teapot")
        XCTAssertEqual(AIFailure.http(status: 500, body: Data()).detail, "HTTP 500")
        XCTAssertEqual(AIFailure.http(status: 409, body: openAI("Conflict")).kind, .serverError)
        XCTAssertEqual(AIFailure.http(status: 408, body: Data()).kind, .timedOut)
    }

    func testDetailNeverHoldsTheKey() {
        // OpenAI quotes a half-hidden key; another service may repeat it whole.
        let quoted = AIFailure.http(status: 401, body: openAI("Incorrect API key provided: sk-revie************0000. You can find your API key at https://platform.openai.com/account/api-keys."))
        XCTAssertEqual(quoted.detail, "Incorrect API key provided: sk-•••. You can find your API key at https://platform.openai.com/account/api-keys.")
        let masked = AIFailure.http(status: 401, body: openAI("Invalid key ab12********yz89 for this project"))
        XCTAssertEqual(masked.detail, "Invalid key ••• for this project")
        let repeated = AIFailure.http(status: 401, body: openAI("Key test-key-123456 is not valid"), key: "test-key-123456")
        XCTAssertEqual(repeated.detail, "Key ••• is not valid")
        XCTAssertFalse(AIFailure.network(code: -1009, description: "offline sk-abcdefghij").detail.contains("abcdefghij"))
    }

    func testA403SaysWhetherItIsTheRegionOrTheKey() {
        XCTAssertEqual(kind(403, openAI("Country, region, or territory not supported")), .regionNotServed)
        XCTAssertEqual(kind(403, Data()), .regionNotServed)
        XCTAssertEqual(kind(403, openAI("You are not allowed to use this model with this key")), .forbidden)
        XCTAssertEqual(kind(403, openAI("Project does not have access to model gpt-x")), .forbidden)
        XCTAssertFalse(AIFailure(.regionNotServed).fixesItself)
        XCTAssertFalse(AIFailure(.forbidden).fixesItself)
    }

    func testDetailIsOneShortLine() {
        let long = String(repeating: "word ", count: 200) + "\n\n  end"
        let failure = AIFailure.http(status: 500, body: openAI(long))
        XCTAssertLessThanOrEqual(failure.detail.count, 300)
        XCTAssertFalse(failure.detail.contains("\n"))
        XCTAssertTrue(failure.detail.hasSuffix("…"))
    }

    func testWaitComesFromTheHeaderOrTheWords() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func wait(_ headers: [String: String], _ message: String = "Too fast") -> Double? {
            AIFailure.http(status: 429, headers: headers, body: openAI(message, code: "rate_limit_exceeded"), now: now).retryAfter
        }
        XCTAssertEqual(wait(["Retry-After": "20"]), 20)
        XCTAssertEqual(wait(["retry-after": " 7 "]), 7)
        XCTAssertEqual(wait(["retry-after-ms": "1500"]), 1.5)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        XCTAssertEqual(wait(["Retry-After": formatter.string(from: now.addingTimeInterval(45))]), 45)
        XCTAssertEqual(wait([:], "Please try again in 20s."), 20)
        XCTAssertEqual(wait([:], "Please try again in 1.5s."), 1.5)
        XCTAssertEqual(wait([:], "Please try again in 300ms."), 0.3)
        XCTAssertEqual(wait([:], "Please try again in 1m30s."), 90)
        XCTAssertEqual(wait([:], "Please retry after 12 seconds"), 12)
        XCTAssertNil(wait([:]))
        XCTAssertEqual(wait(["Retry-After": "999999"]), 86_400, "At most a day")
        // Only failures that come right by themselves wait.
        XCTAssertNil(AIFailure.http(status: 401, headers: ["Retry-After": "20"], body: Data()).retryAfter)
        XCTAssertEqual(AIFailure.http(status: 503, headers: ["Retry-After": "5"], body: Data()).retryAfter, 5)
    }

    func testNetworkErrorsByWhatToDo() {
        XCTAssertEqual(AIFailure.network(code: -1009).kind, .offline)
        XCTAssertEqual(AIFailure.network(code: -1005).kind, .offline)
        XCTAssertEqual(AIFailure.network(code: -1020).kind, .offline)
        let slow = AIFailure.network(code: -1001, description: "The request timed out.", waited: 30)
        XCTAssertEqual(slow.kind, .timedOut)
        XCTAssertEqual(slow.waited, 30)
        XCTAssertEqual(slow.detail, "The request timed out.")
        XCTAssertEqual(AIFailure.network(code: -1022).kind, .insecureAddress)
        XCTAssertEqual(AIFailure.network(code: -1003).kind, .cannotConnect)
        XCTAssertEqual(AIFailure.network(code: -1004).kind, .cannotConnect)
        XCTAssertEqual(AIFailure.network(code: -1200).kind, .cannotConnect)
        XCTAssertEqual(AIFailure.network(code: -1202).kind, .cannotConnect)
        XCTAssertEqual(AIFailure.network(code: -1011).kind, .serverError)
        XCTAssertEqual(AIFailure.network(code: -1017).kind, .badAnswer)
        XCTAssertEqual(AIFailure.network(code: -1009).networkCode, -1009)
    }

    func testReadingAnyErrorKeepsCancellationApart() throws {
        XCTAssertEqual(try AIFailure.reading(URLError(.notConnectedToInternet)).kind, .offline)
        XCTAssertEqual(try AIFailure.reading(URLError(.timedOut), waited: 12).waited, 12)
        XCTAssertEqual(try AIFailure.reading(NSError(domain: NSURLErrorDomain, code: -1022)).kind, .insecureAddress)
        let already = AIFailure(.badKey, status: 401)
        XCTAssertEqual(try AIFailure.reading(already), already)
        XCTAssertThrowsError(try AIFailure.reading(URLError(.cancelled))) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertThrowsError(try AIFailure.reading(CancellationError())) { error in
            XCTAssertTrue(error is CancellationError)
        }
        struct Odd: Error {}
        XCTAssertEqual(try AIFailure.reading(Odd()).kind, .other)
    }

    func testWhichFailuresComeRightByThemselves() {
        let byThemselves: Set<AIFailure.Kind> = [.offline, .timedOut, .rateLimited, .serverError, .overloaded]
        for kind in AIFailure.Kind.allCases {
            XCTAssertEqual(AIFailure(kind).fixesItself, byThemselves.contains(kind), "\(kind)")
        }
    }

    func testLogsCarryOnlyTheCode() {
        let key = AIFailure.http(status: 401, body: openAI("Incorrect API key provided: sk-test****0000."))
        XCTAssertEqual((key as NSError).domain, "AI")
        XCTAssertEqual((key as NSError).code, 401)
        XCTAssertEqual((AIFailure.network(code: -1009) as NSError).code, -1009)
        let event = DiagnosticEvent(.ai, "ai-request-failed", error: key)
        XCTAssertEqual(event.errorText, "AI/401")
        XCTAssertFalse(event.line.contains("sk-"))
    }

    func testAFailureIsKeptAndReadBack() throws {
        let failure = AIFailure(.rateLimited, status: 429, retryAfter: 20, model: "m", detail: "Too fast")
        let data = try JSONEncoder().encode(failure)
        XCTAssertEqual(try JSONDecoder().decode(AIFailure.self, from: data), failure)
    }
}

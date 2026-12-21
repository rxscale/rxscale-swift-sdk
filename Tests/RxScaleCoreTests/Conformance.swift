import Foundation
import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

/// An `RxError` in the fixtures' notation, e.g. `{"case": "server", "status": 502}`.
func fixtureJSON(_ error: RxError) -> JSONValue {
    var object: [String: JSONValue] = ["case": .string(error.caseName)]
    switch error {
    case .network, .timeout, .notFound, .paymentRequired, .tokenProvider:
        break
    case .rateLimited(let retryAfter):
        object["retryAfter"] = retryAfter.map { JSONValue.number($0) } ?? .null
    case .validation(let fields, let messages):
        object["fields"] = JSONValue.object(fields.mapValues { list in JSONValue.array(list.map { JSONValue.string($0) }) })
        object["messages"] = .array(messages.map { JSONValue.string($0) })
    case .conflict(let message):
        object["message"] = .string(message)
    case .server(let status):
        object["status"] = .number(Double(status))
    case .unauthorized(let code):
        object["code"] = code.map { JSONValue.string($0) } ?? .null
    case .featureUnavailable(let feature):
        object["feature"] = .string(feature)
    }
    return .object(object)
}

private func stubReply(_ response: FixtureResponse) -> StubReply {
    switch response.transport {
    case "disconnect"?:
        return .failure(URLError(.networkConnectionLost))
    case "timeout"?:
        return .failure(URLError(.timedOut))
    case let other?:
        preconditionFailure("unknown transport \(other)")
    case nil:
        break
    }
    guard let status = response.status else {
        preconditionFailure("a response needs a status or a transport")
    }
    var headers = response.headers ?? [:]
    var body: Data?
    if let json = response.json {
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            headers["Content-Type"] = "application/json"
        }
        body = json.encoded()
    } else if let text = response.text {
        body = Data(text.utf8)
    }
    return .response(status: status, headers: headers, body: body)
}

private let allowedEventAttributes: Set<String> = ["method", "status", "attempt", "error"]
private let bodyMethods: Set<String> = ["POST", "PUT", "PATCH"]

/// Runs `fixture` through a real `RxHttpClient` on a stubbed session and checks every expected
/// value: the result, the request count, the backoff, the provider calls, the token each request
/// carried, the method and body of every request, and that no log event carries a path or token.
func runFixture(_ name: String, _ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) async {
    let context = "\(name): \(fixture.scenario)"
    let server = StubServer(replies: fixture.responses.map(stubReply))
    server.start()
    defer { server.stop() }

    let sleeps = Recorder<TimeInterval>()
    let events = Recorder<RxLogEvent>()
    let client = testClient(logger: recordingLogger(events), sleeps: sleeps)

    let tokens: [String] = (fixture.tokens ?? []).enumerated().map { index, token -> String in
        if let expiresIn = token.expiresIn {
            return jwt(exp: nowEpochSeconds + expiresIn, id: index)
        }
        return "opaque-token-\(index)"
    }
    let providerCalls = Counter()
    var auth = RxAuth.none
    if fixture.kind == "token" {
        let cache = RxTokenCache(
            provider: {
                let index = providerCalls.next()
                return index < tokens.count ? tokens[index] : "provider-asked-too-often"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        auth = .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
    }
    let method = fixture.method
    let body: RxRequestBody? = bodyMethods.contains(method) ? .json("{}") : nil
    let request = RxRequest(method: method, path: "/v1/conformance", headers: fixture.headers, body: body, auth: auth)

    var result = JSONValue.null
    for _ in 0..<fixture.callCount {
        do {
            let response = try await client.send(request)
            result = .object(["status": .number(Double(response.status))])
        } catch let error as RxError {
            result = .object(["error": fixtureJSON(error)])
        } catch {
            result = .object(["unexpected": .string(String(describing: error))])
        }
    }

    let recorded = server.requests
    XCTAssertEqual(result, fixture.expected.result, "\(context): result", file: file, line: line)
    XCTAssertEqual(recorded.count, fixture.expected.requests, "\(context): requests", file: file, line: line)
    if let backoff = fixture.expected.backoff {
        XCTAssertEqual(sleeps.values, backoff, "\(context): backoff", file: file, line: line)
    }
    if let expectedCalls = fixture.expected.providerCalls {
        XCTAssertEqual(providerCalls.value, expectedCalls, "\(context): provider calls", file: file, line: line)
    }
    if let sentTokens = fixture.expected.sentTokens {
        let sent = recorded.map { request -> Int in
            guard let token = request.header("X-RxScale-Booking-Token") else {
                return -1
            }
            return tokens.firstIndex(of: token) ?? -1
        }
        XCTAssertEqual(sent, sentTokens, "\(context): sent tokens", file: file, line: line)
    }
    for request in recorded {
        XCTAssertEqual(request.method, method, "\(context): method", file: file, line: line)
        XCTAssertEqual(request.url.host, testBaseURL.host, "\(context): host", file: file, line: line)
        if body != nil {
            XCTAssertEqual(request.body, Data("{}".utf8), "\(context): every attempt sends the body", file: file, line: line)
        }
    }
    for event in events.values {
        let unknown = Set(event.attributes.keys).subtracting(allowedEventAttributes)
        XCTAssertTrue(unknown.isEmpty, "\(context): event \(event.name) has attributes \(unknown.sorted())", file: file, line: line)
        let values = event.attributes.values.joined(separator: " ")
        let leaks = values.contains("/v1/") || tokens.contains { values.contains($0) }
        XCTAssertFalse(leaks, "\(context): event \(event.name) leaks a path or token", file: file, line: line)
    }
}

/// Runs every fixture in `fixtures` and returns their names.
@discardableResult
func runFixtures(
    _ fixtures: [(name: String, fixture: Fixture)],
    file: StaticString = #filePath,
    line: UInt = #line
) async -> [String] {
    for entry in fixtures {
        await runFixture(entry.name, entry.fixture, file: file, line: line)
    }
    return fixtures.map { $0.name }
}

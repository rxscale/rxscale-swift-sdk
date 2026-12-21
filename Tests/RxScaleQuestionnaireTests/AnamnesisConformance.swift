import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

/// One anamnesis fixture: its name, its parsed value, and the object `JSONSerialization` read, which
/// keeps whole numbers whole when a response body is sent on.
struct AnamnesisFixture {
    let name: String
    let value: JSONValue
    let raw: [String: Any]

    var kind: String {
        value["kind"]?.stringValue ?? ""
    }

    var scenario: String {
        value["scenario"]?.stringValue ?? ""
    }
}

enum AnamnesisFixtureError: Error, CustomStringConvertible {
    case missingDirectory
    case notAnObject(String)
    case unknownKeys(String, String, Set<String>)
    case missingFixture(String)
    case unknownCall(String)

    var description: String {
        switch self {
        case .missingDirectory:
            return "no anamnesis conformance fixtures in the test resources"
        case .notAnObject(let name):
            return "\(name): not a JSON object"
        case .unknownKeys(let name, let place, let keys):
            return "\(name): unknown keys in \(place): \(keys.sorted())"
        case .missingFixture(let name):
            return "fixture \(name) is missing"
        case .unknownCall(let call):
            return "unknown call \(call)"
        }
    }
}

private let clientKeys: Set<String> = ["scenario", "kind", "steps", "routes", "expected"]
private let stepKeys: Set<String> = ["call", "args", "result"]
private let resultKeys: Set<String> = ["value", "error"]
private let responseKeys: Set<String> = ["status", "headers", "json", "text", "transport"]
private let expectedKeys: Set<String> = ["requests", "events"]
private let requestKeys: Set<String> = ["route", "bookingToken", "query", "headers", "json", "text"]
private let eventKeys: Set<String> = ["name", "level", "attributes"]
private let allowedEventAttributes: Set<String> = ["method", "status", "attempt", "error"]
private let bookingHeader = "X-RxScale-Booking-Token"

/// A class of this test target, whose bundle holds the target's resource bundle.
private final class FixtureLocator {}

/// The test target's copy of the fixtures, `conformance/anamnesis`, in its resource bundle.
///
/// The folder is found by looking, rather than through `Bundle.module`: the tests also see the
/// questionnaire module's own `Bundle.module` through `@testable import`, which would make the name
/// ambiguous. On the iOS Simulator the resource bundle is inside the test bundle; with `swift test`
/// on the Mac, SwiftPM puts it next to the test bundle, in the build folder.
func anamnesisFixtureDirectory() -> URL? {
    let manager = FileManager.default
    let tests = Bundle(for: FixtureLocator.self)
    var bases: [URL] = [tests.bundleURL.deletingLastPathComponent()]
    for bundle in [tests, Bundle.main] {
        bases.append(contentsOf: [bundle.resourceURL, bundle.bundleURL].compactMap { $0 })
    }
    var candidates: [URL] = []
    for base in bases {
        candidates.append(base)
        let contents = (try? manager.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        for item in contents where item.pathExtension == "bundle" {
            // An iOS resource bundle is flat; a macOS one keeps its files in Contents/Resources.
            candidates.append(item)
            candidates.append(item.appendingPathComponent("Contents").appendingPathComponent("Resources"))
        }
    }
    for candidate in candidates {
        let directory = candidate.appendingPathComponent("conformance").appendingPathComponent("anamnesis")
        if manager.fileExists(atPath: directory.path) {
            return directory
        }
    }
    return nil
}

/// Every fixture of the anamnesis area, read from the copy in the test resources, sorted by file
/// name. Unknown keys fail the load, so a typo in a fixture cannot silently drop an expectation.
func loadAnamnesisFixtures() throws -> [AnamnesisFixture] {
    guard let directory = anamnesisFixtureDirectory() else {
        throw AnamnesisFixtureError.missingDirectory
    }
    let files = try FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { file -> AnamnesisFixture in
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: file)
        guard let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw AnamnesisFixtureError.notAnObject(name)
        }
        let fixture = AnamnesisFixture(name: name, value: JSONValue(foundation: object), raw: object)
        try checkKeys(fixture)
        return fixture
    }
}

private func checkKeys(_ fixture: AnamnesisFixture) throws {
    func check(_ value: JSONValue?, _ allowed: Set<String>, _ place: String) throws {
        guard let value = value else {
            return
        }
        let unknown = value.objectKeys.subtracting(allowed)
        if !unknown.isEmpty {
            throw AnamnesisFixtureError.unknownKeys(fixture.name, place, unknown)
        }
    }
    let value = fixture.value
    try check(value, clientKeys, "the fixture")
    for step in value["steps"]?.arrayValue ?? [] {
        try check(step, stepKeys, "a step")
        try check(step["result"], resultKeys, "a result")
    }
    let routes: [String: JSONValue] = value["routes"]?.objectValue ?? [:]
    for responses in routes.values {
        for response in responses.arrayValue ?? [] {
            try check(response, responseKeys, "a response")
        }
    }
    let expected = value["expected"]
    try check(expected, expectedKeys, "expected")
    for request in expected?["requests"]?.arrayValue ?? [] {
        try check(request, requestKeys, "a request")
    }
    for event in expected?["events"]?.arrayValue ?? [] {
        try check(event, eventKeys, "an event")
    }
}

/// Runs the fixtures `names` and returns the requests each one's server received.
@discardableResult
func runAnamnesisFixtures(
    _ names: String...,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> [String: [StubRequest]] {
    let all = try loadAnamnesisFixtures()
    var received: [String: [StubRequest]] = [:]
    for name in names {
        guard let fixture = all.first(where: { $0.name == name }) else {
            throw AnamnesisFixtureError.missingFixture(name)
        }
        received[name] = await runAnamnesisFixture(fixture, file: file, line: line)
    }
    return received
}

private func stubAnswer(_ response: [String: Any]) -> StubAnswer {
    switch response["transport"] as? String {
    case "disconnect"?:
        return .failure(URLError(.networkConnectionLost))
    case "timeout"?:
        // What URLSession reports when the request's timeout fires.
        return .failure(URLError(.timedOut))
    case let other?:
        return .response(status: 598, headers: [:], body: Data("unknown transport \(other)".utf8))
    case nil:
        break
    }
    let status = (response["status"] as? NSNumber)?.intValue ?? 598
    var headers = response["headers"] as? [String: String] ?? [:]
    var body: Data?
    if let json = response["json"] {
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            headers["Content-Type"] = "application/json"
        }
        body = try? JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])
    } else if let text = response["text"] as? String {
        body = Data(text.utf8)
    }
    return .response(status: status, headers: headers, body: body)
}

/// The SDK's JSON value in the tests' notation. Written here rather than through the SDK's own
/// encoding, so that a value the SDK reads wrongly cannot compare equal to the fixture.
func fixtureJSON(_ value: RxJSON) -> JSONValue {
    switch value {
    case .null:
        return .null
    case .bool(let flag):
        return .bool(flag)
    case .number(let number):
        return .number(number)
    case .string(let text):
        return .string(text)
    case .array(let values):
        return .array(values.map { fixtureJSON($0) })
    case .object(let values):
        return .object(values.mapValues { fixtureJSON($0) })
    }
}

/// A JSON value of a fixture as the SDK's `RxJSON`, for the arguments of a call.
func rxJSON(_ value: JSONValue) -> RxJSON {
    switch value {
    case .null:
        return .null
    case .bool(let flag):
        return .bool(flag)
    case .number(let number):
        return .number(number)
    case .string(let text):
        return .string(text)
    case .array(let values):
        return .array(values.map { rxJSON($0) })
    case .object(let values):
        return .object(values.mapValues { rxJSON($0) })
    }
}

/// The JSON object `value` as answers for `submit`; `[:]` for anything else.
func rxObject(_ value: JSONValue?) -> [String: RxJSON] {
    guard case .object(let values)? = value else {
        return [:]
    }
    return values.mapValues { rxJSON($0) }
}

func fixtureJSON(_ questionnaire: Questionnaire) -> JSONValue {
    .object([
        "model": .object(questionnaire.model.mapValues { fixtureJSON($0) }),
        "theme": questionnaire.theme.map { theme in JSONValue.object(theme.mapValues { fixtureJSON($0) }) } ?? .null,
        "type": .string(questionnaire.type),
        "identifier": .string(questionnaire.identifier),
        "version": .string(questionnaire.version),
    ])
}

func fixtureJSON(_ product: QuestionnaireProduct) -> JSONValue {
    .object(["uid": .string(product.uid), "displayName": .string(product.displayName)])
}

/// The case name of `error`, as the fixtures write it.
func errorCase(_ error: RxError) -> String {
    switch error {
    case .network:
        return "network"
    case .timeout:
        return "timeout"
    case .rateLimited:
        return "rateLimited"
    case .notFound:
        return "notFound"
    case .validation:
        return "validation"
    case .conflict:
        return "conflict"
    case .paymentRequired:
        return "paymentRequired"
    case .server:
        return "server"
    case .unauthorized:
        return "unauthorized"
    case .featureUnavailable:
        return "featureUnavailable"
    case .tokenProvider:
        return "tokenProvider"
    }
}

/// An `RxError` in the fixtures' notation, e.g. `{"case": "server", "status": 502}`.
func fixtureJSON(_ error: RxError) -> JSONValue {
    var object: [String: JSONValue] = ["case": .string(errorCase(error))]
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

private func perform(_ call: String, _ args: JSONValue, on client: QuestionnaireClient) async throws -> JSONValue {
    switch call {
    case "questionnaire":
        return fixtureJSON(try await client.questionnaire(id: args["id"]?.stringValue ?? ""))
    case "products":
        let products = try await client.products(questionnaireId: args["questionnaireId"]?.stringValue ?? "")
        return .array(products.map { fixtureJSON($0) })
    case "submit":
        let uid = try await client.submit(
            questionnaireId: args["questionnaireId"]?.stringValue ?? "",
            data: rxObject(args["data"])
        )
        return .string(uid)
    default:
        throw AnamnesisFixtureError.unknownCall(call)
    }
}

/// Runs `fixture` through `rx.questionnaires` of an `RxScale` on a stubbed session and checks every
/// expected value: each step's result, the requests per route with their query, headers and body,
/// that no request carries a booking token, the SDK's events, and that no event carries a path or
/// any string of the fixture's arguments (the answers) or response bodies (the model).
@discardableResult
func runAnamnesisFixture(_ fixture: AnamnesisFixture, file: StaticString, line: UInt) async -> [StubRequest] {
    let context = "\(fixture.name): \(fixture.scenario)"
    let rawRoutes = fixture.raw["routes"] as? [String: Any] ?? [:]
    var routes: [String: [StubAnswer]] = [:]
    for (route, responses) in rawRoutes {
        let list = responses as? [Any] ?? []
        routes[route] = list.map { stubAnswer($0 as? [String: Any] ?? [:]) }
    }
    let server = QuestionnaireServer(routes: routes)
    server.start()
    defer { server.stop() }

    let events = Recorded<RxLogEvent>()
    let rx = stubbedRxScale(logger: RxLogger { event in events.append(event) })
    // The public entry point, as an app gets the client.
    let client = rx.questionnaires

    let steps = fixture.value["steps"]?.arrayValue ?? []
    for (index, step) in steps.enumerated() {
        let call = step["call"]?.stringValue ?? ""
        let expected = step["result"] ?? .null
        let actual: JSONValue
        do {
            let value = try await perform(call, step["args"] ?? .object([:]), on: client)
            actual = .object(["value": value])
        } catch let error as RxError {
            actual = .object(["error": fixtureJSON(error)])
        } catch {
            actual = .object(["unexpected": .string(String(describing: error))])
        }
        XCTAssertEqual(actual, expected, "\(context): step \(index) (\(call)) result", file: file, line: line)
    }

    let received = server.requests
    var actualByRoute: [String: [StubRequest]] = [:]
    for request in received {
        actualByRoute[request.route, default: []].append(request)
    }
    var expectedByRoute: [String: [JSONValue]] = [:]
    let expectedValue = fixture.value["expected"]
    for request in expectedValue?["requests"]?.arrayValue ?? [] {
        expectedByRoute[request["route"]?.stringValue ?? "", default: []].append(request)
    }
    XCTAssertEqual(
        actualByRoute.mapValues { $0.count },
        expectedByRoute.mapValues { $0.count },
        "\(context): requests per route",
        file: file,
        line: line
    )
    for (route, expectedList) in expectedByRoute {
        let actualList = actualByRoute[route] ?? []
        for (index, pair) in zip(expectedList, actualList).enumerated() {
            let (expected, actual) = pair
            let place = "\(context): \(route) #\(index)"
            XCTAssertEqual(
                expected["bookingToken"]?.boolValue,
                false,
                "\(place): the questionnaire routes never take a booking token",
                file: file,
                line: line
            )
            XCTAssertNil(actual.header(bookingHeader), "\(place): booking token", file: file, line: line)

            var expectedQuery: [String: String] = [:]
            for (name, value) in expected["query"]?.objectValue ?? [:] {
                expectedQuery[name] = value.stringValue ?? ""
            }
            XCTAssertEqual(actual.query, expectedQuery, "\(place): query", file: file, line: line)

            for (header, value) in expected["headers"]?.objectValue ?? [:] {
                let sent = actual.header(header)
                if value.isNull {
                    XCTAssertNil(sent, "\(place): \(header) must not be sent", file: file, line: line)
                } else {
                    XCTAssertEqual(sent, value.stringValue, "\(place): \(header)", file: file, line: line)
                }
            }

            let body = actual.body ?? Data()
            if let json = expected["json"] {
                XCTAssertEqual(JSONValue(data: body), json, "\(place): body", file: file, line: line)
            }
            if let text = expected["text"]?.stringValue {
                XCTAssertEqual(String(decoding: body, as: UTF8.self), text, "\(place): body", file: file, line: line)
            }
        }
    }

    let sdkEvents = events.values.filter { !$0.name.hasPrefix("http_") }.map { event -> JSONValue in
        .object([
            "name": .string(event.name),
            "level": .string(event.level.rawValue),
            "attributes": .object(event.attributes.mapValues { JSONValue.string($0) }),
        ])
    }
    let expectedEvents = (expectedValue?["events"]?.arrayValue ?? []).map { event -> JSONValue in
        .object([
            "name": event["name"] ?? .null,
            "level": event["level"] ?? .null,
            "attributes": event["attributes"] ?? .object([:]),
        ])
    }
    XCTAssertEqual(sdkEvents, expectedEvents, "\(context): events", file: file, line: line)

    // The arguments hold the answers; the response bodies the model. No event carries either.
    var sensitive = Set<String>()
    for step in steps {
        sensitive.formUnion(step["args"]?.strings ?? [])
    }
    let routeValues: [String: JSONValue] = fixture.value["routes"]?.objectValue ?? [:]
    for responses in routeValues.values {
        for response in responses.arrayValue ?? [] {
            sensitive.formUnion(response["json"]?.strings ?? [])
        }
    }
    let secrets = sensitive.filter { $0.count >= 4 }
    for event in events.values {
        let unknown = Set(event.attributes.keys).subtracting(allowedEventAttributes)
        XCTAssertTrue(unknown.isEmpty, "\(context): \(event.name) has attributes \(unknown.sorted())", file: file, line: line)
        let text = event.attributes.values.joined(separator: " ")
        XCTAssertFalse(text.contains("/v4/"), "\(context): \(event.name) leaks a path: \(text)", file: file, line: line)
        for secret in secrets where text.contains(secret) || event.name.contains(secret) {
            XCTFail("\(context): \(event.name) leaks \(secret)", file: file, line: line)
        }
    }
    return received
}

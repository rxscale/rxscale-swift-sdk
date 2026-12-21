import Foundation
import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore
@testable import RxScaleScheduling

/// One scheduling fixture: its name, its parsed value, and the object `JSONSerialization` read,
/// which keeps whole numbers whole when a response body is sent on.
struct SchedulingFixture {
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

enum SchedulingFixtureError: Error, CustomStringConvertible {
    case missingDirectory
    case notAnObject(String)
    case unknownKeys(String, String, Set<String>)
    case missingFixture(String)
    case unknownCall(String)

    var description: String {
        switch self {
        case .missingDirectory:
            return "no scheduling conformance fixtures in the test resources"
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

let schedulingBaseURL = URL(string: "https://api.example.com")!
let bookingHeader = "X-RxScale-Booking-Token"

/// Thread-safe list for values recorded from `@Sendable` closures.
final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

struct SchedulingClientInfo: RxClientInfo {
    var appId = "com.example.app"
    var appVersion = "1.0.0"
    var osVersion = "17.4"
    var languageTag = "en-US"
}

/// An `RxScale` on a custom environment whose session is served by the current `RouteServer`, so
/// none of its requests can reach a real host. Retries do not wait.
func stubbedRxScale(
    bookingTokenProvider: (@Sendable () async throws -> String)? = nil,
    logger: RxLogger? = nil
) -> RxScale {
    RxScale(
        configuration: RxScaleConfiguration(
            environment: .custom(schedulingBaseURL),
            bookingTokenProvider: bookingTokenProvider,
            logger: logger
        ),
        clientInfo: SchedulingClientInfo(),
        sessionConfiguration: RouteServer.configuration(),
        sleep: { _ in }
    )
}

/// A real `RxHttpClient` on a session served by the current `RouteServer`; retries do not wait.
func routeClient(logger: RxLogger?) -> RxHttpClient {
    RxHttpClient(
        baseURL: schedulingBaseURL,
        configuration: RouteServer.configuration(),
        sdkVersion: RxScale.sdkVersion,
        clientInfo: SchedulingClientInfo(),
        logger: logger,
        sleep: { _ in }
    )
}

private let clientKeys: Set<String> = ["scenario", "kind", "jwts", "steps", "routes", "expected"]
private let stepKeys: Set<String> = ["call", "args", "result"]
private let resultKeys: Set<String> = ["value", "error", "isOutsideJoinWindow"]
private let responseKeys: Set<String> = ["status", "headers", "json", "text", "transport"]
private let expectedKeys: Set<String> = ["requests", "events"]
private let requestKeys: Set<String> = ["route", "bookingToken", "query", "headers", "json", "text"]
private let eventKeys: Set<String> = ["name", "level", "attributes"]
private let joinWindowKeys: Set<String> = ["scenario", "kind", "cases"]
private let caseKeys: Set<String> = ["name", "start", "end", "estimatedDurationMinutes", "now", "canJoin"]
private let allowedEventAttributes: Set<String> = ["method", "status", "attempt", "error"]

/// Every fixture of the scheduling area, read from the copy in the test resources, sorted by file
/// name. Unknown keys fail the load, so a typo in a fixture cannot silently drop an expectation.
func loadSchedulingFixtures() throws -> [SchedulingFixture] {
    let root = Bundle.module.url(forResource: "conformance", withExtension: nil)
        ?? Bundle.module.resourceURL?.appendingPathComponent("conformance")
    guard let directory = root?.appendingPathComponent("scheduling"),
          FileManager.default.fileExists(atPath: directory.path)
    else {
        throw SchedulingFixtureError.missingDirectory
    }
    let files = try FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { file -> SchedulingFixture in
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: file)
        guard let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw SchedulingFixtureError.notAnObject(name)
        }
        let fixture = SchedulingFixture(name: name, value: JSONValue(foundation: object), raw: object)
        try checkKeys(fixture)
        return fixture
    }
}

private func checkKeys(_ fixture: SchedulingFixture) throws {
    func check(_ value: JSONValue?, _ allowed: Set<String>, _ place: String) throws {
        guard let value = value else {
            return
        }
        let unknown = value.objectKeys.subtracting(allowed)
        if !unknown.isEmpty {
            throw SchedulingFixtureError.unknownKeys(fixture.name, place, unknown)
        }
    }
    let value = fixture.value
    switch fixture.kind {
    case "client":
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
    case "join-window":
        try check(value, joinWindowKeys, "the fixture")
        for item in value["cases"]?.arrayValue ?? [] {
            try check(item, caseKeys, "a case")
        }
    default:
        break
    }
}

/// Runs `fixture` whatever its kind and returns the requests the server received. With
/// `bookingTokenProvider` false, a client fixture runs through `rx.scheduling` of an `RxScale`
/// without a provider, whose requests can only reach the route stub.
@discardableResult
func runSchedulingFixture(
    _ fixture: SchedulingFixture,
    bookingTokenProvider: Bool = true,
    file: StaticString = #filePath,
    line: UInt = #line
) async -> [RouteRequest] {
    switch fixture.kind {
    case "client":
        return await runClientFixture(fixture, bookingTokenProvider: bookingTokenProvider, file: file, line: line)
    case "join-window":
        runJoinWindowFixture(fixture, file: file, line: line)
        return []
    default:
        XCTFail("\(fixture.name): unknown fixture kind \(fixture.kind)", file: file, line: line)
        return []
    }
}

/// Runs the fixtures `names` and returns the requests each one's server received.
@discardableResult
func runSchedulingFixtures(
    _ names: String...,
    bookingTokenProvider: Bool = true,
    file: StaticString = #filePath,
    line: UInt = #line
) async throws -> [String: [RouteRequest]] {
    let all = try loadSchedulingFixtures()
    var received: [String: [RouteRequest]] = [:]
    for name in names {
        guard let fixture = all.first(where: { $0.name == name }) else {
            throw SchedulingFixtureError.missingFixture(name)
        }
        received[name] = await runSchedulingFixture(fixture, bookingTokenProvider: bookingTokenProvider, file: file, line: line)
    }
    return received
}

func base64URLEncoded(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// A JWT with `claims` and a placeholder signature: the tests only need its claims.
func testJWT(claims: [String: Any]) -> String {
    let header = base64URLEncoded(Data("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".utf8))
    let payload = (try? JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])) ?? Data()
    return "\(header).\(base64URLEncoded(payload)).c2lnbmF0dXJl"
}

private func substitute(_ value: JSONValue, _ jwts: [String: String]) -> JSONValue {
    switch value {
    case .string(let text):
        guard text.hasPrefix("$jwt:") else {
            return value
        }
        return .string(jwts[String(text.dropFirst(5))] ?? "no jwt named \(text)")
    case .array(let values):
        return .array(values.map { substitute($0, jwts) })
    case .object(let values):
        return .object(values.mapValues { substitute($0, jwts) })
    case .null, .bool, .number:
        return value
    }
}

private func substituteRaw(_ value: Any, _ jwts: [String: String]) -> Any {
    if let text = value as? String {
        guard text.hasPrefix("$jwt:") else {
            return text
        }
        return jwts[String(text.dropFirst(5))] ?? "no jwt named \(text)"
    }
    if let list = value as? [Any] {
        return list.map { substituteRaw($0, jwts) }
    }
    if let object = value as? [String: Any] {
        return object.mapValues { substituteRaw($0, jwts) }
    }
    return value
}

private func routeReply(_ response: [String: Any], jwts: [String: String]) -> RouteReply {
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
        body = try? JSONSerialization.data(withJSONObject: substituteRaw(json, jwts), options: [.fragmentsAllowed])
    } else if let text = response["text"] as? String {
        body = Data(text.utf8)
    }
    return .response(status: status, headers: headers, body: body)
}

private func perform(_ call: String, _ args: JSONValue, on client: SchedulingClient) async throws -> JSONValue {
    switch call {
    case "appointmentTypes":
        let types = try await client.appointmentTypes(shopUid: args["shopUid"]?.stringValue ?? "")
        return .array(types.map { fixtureJSON($0) })
    case "searchSlots":
        let slots = try await client.searchSlots(queryFrom(args["query"]))
        return .array(slots.map { fixtureJSON($0) })
    case "hold":
        let hold = try await client.hold(slotFrom(args["slot"]), visitReason: args["visitReason"]?.stringValue)
        return fixtureJSON(hold)
    case "confirm":
        let result = try await client.confirm(holdFrom(args["hold"]))
        return fixtureJSON(result)
    case "cancel":
        try await client.cancel(appointmentUid: args["appointmentUid"]?.stringValue ?? "", reason: args["reason"]?.stringValue)
        return .null
    case "rebook":
        let uid = try await client.rebook(
            appointmentUid: args["appointmentUid"]?.stringValue ?? "",
            newStartDate: dateFrom(args["newStartDate"]) ?? epochZero,
            newDoctorUid: args["newDoctorUid"]?.stringValue
        )
        return .string(uid)
    case "join":
        let payload = try await client.join(appointmentUid: args["appointmentUid"]?.stringValue ?? "")
        return fixtureJSON(payload)
    default:
        throw SchedulingFixtureError.unknownCall(call)
    }
}

private func uuidLabel(_ text: String) -> String? {
    guard text.hasPrefix("<uuid:"), text.hasSuffix(">") else {
        return nil
    }
    return String(text.dropFirst(6).dropLast())
}

func isUUIDv4(_ text: String) -> Bool {
    text.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression) != nil
        && text.count == 36
}

/// Runs `fixture` through a real `SchedulingClient` on a stubbed session and checks every expected
/// value: each step's result, the requests per route with their booking token, query, headers and
/// body, the SDK's events, and that no event carries a path, a token or any fixture string.
func runClientFixture(
    _ fixture: SchedulingFixture,
    bookingTokenProvider: Bool,
    file: StaticString,
    line: UInt
) async -> [RouteRequest] {
    let context = "\(fixture.name): \(fixture.scenario)"
    let rawJwts = fixture.raw["jwts"] as? [String: Any] ?? [:]
    var jwts: [String: String] = [:]
    for (name, claims) in rawJwts {
        jwts[name] = testJWT(claims: claims as? [String: Any] ?? [:])
    }
    let rawRoutes = fixture.raw["routes"] as? [String: Any] ?? [:]
    var routes: [String: [RouteReply]] = [:]
    for (route, responses) in rawRoutes {
        let list = responses as? [Any] ?? []
        routes[route] = list.map { routeReply($0 as? [String: Any] ?? [:], jwts: jwts) }
    }
    let server = RouteServer(routes: routes)
    server.start()
    defer { server.stop() }

    let events = Recorded<RxLogEvent>()
    let logger = RxLogger { event in events.append(event) }
    let bookingToken = testJWT(claims: ["aud": "rxscale-scheduling", "exp": Int(Date().timeIntervalSince1970) + 600])
    let client: SchedulingClient
    if bookingTokenProvider {
        let http = routeClient(logger: logger)
        let auth = RxAuth.token(headerName: bookingHeader, scheme: nil, tokens: RxTokenCache(provider: { bookingToken }))
        client = SchedulingClient(http: http, bookingAuth: auth, joinPayloads: RxJoinPayloads(http: http, logger: logger))
    } else {
        client = stubbedRxScale(logger: logger).scheduling
    }

    let steps = fixture.value["steps"]?.arrayValue ?? []
    for (index, step) in steps.enumerated() {
        let call = step["call"]?.stringValue ?? ""
        let expected = substitute(step["result"] ?? .null, jwts)
        let actual: JSONValue
        do {
            let value = try await perform(call, step["args"] ?? .object([:]), on: client)
            actual = .object(["value": value])
        } catch let error as RxError {
            var object: [String: JSONValue] = ["error": fixtureJSON(error)]
            if step["result"]?["isOutsideJoinWindow"] != nil {
                object["isOutsideJoinWindow"] = .bool(error.isOutsideJoinWindow)
            }
            actual = .object(object)
        } catch {
            actual = .object(["unexpected": .string(String(describing: error))])
        }
        XCTAssertEqual(actual, expected, "\(context): step \(index) (\(call)) result", file: file, line: line)
    }

    let received = server.requests
    var actualByRoute: [String: [RouteRequest]] = [:]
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
    var uuids: [String: String] = [:]
    for (route, expectedList) in expectedByRoute {
        let actualList = actualByRoute[route] ?? []
        for (index, pair) in zip(expectedList, actualList).enumerated() {
            let (expected, actual) = pair
            let place = "\(context): \(route) #\(index)"
            let wantsToken = expected["bookingToken"]?.boolValue ?? false
            let expectedToken: String? = wantsToken ? bookingToken : nil
            XCTAssertEqual(actual.header(bookingHeader), expectedToken, "\(place): booking token", file: file, line: line)

            var expectedQuery: [String: String] = [:]
            for (name, value) in expected["query"]?.objectValue ?? [:] {
                expectedQuery[name] = value.stringValue ?? ""
            }
            XCTAssertEqual(actual.query, expectedQuery, "\(place): query", file: file, line: line)

            for (header, value) in expected["headers"]?.objectValue ?? [:] {
                let sent = actual.header(header)
                if value.isNull {
                    XCTAssertNil(sent, "\(place): \(header) must not be sent", file: file, line: line)
                } else if let text = value.stringValue, let label = uuidLabel(text) {
                    guard let key = sent, isUUIDv4(key) else {
                        XCTFail("\(place): \(header) is not a lower-case UUID v4: \(String(describing: sent))", file: file, line: line)
                        continue
                    }
                    let known = uuids[label] ?? key
                    uuids[label] = known
                    XCTAssertEqual(key, known, "\(place): \(header) is the key labelled \(label)", file: file, line: line)
                    let labels = uuids.values.filter { $0 == key }.count
                    XCTAssertEqual(labels, 1, "\(place): each label is its own key", file: file, line: line)
                } else {
                    XCTAssertEqual(sent, value.stringValue, "\(place): \(header)", file: file, line: line)
                }
            }

            let body = actual.body ?? Data()
            if let json = expected["json"] {
                XCTAssertEqual(JSONValue(data: body), substitute(json, jwts), "\(place): body", file: file, line: line)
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

    var sensitive = Set<String>()
    for step in steps {
        sensitive.formUnion(step["args"]?.strings ?? [])
    }
    sensitive.formUnion(JSONValue(foundation: rawJwts).strings)
    sensitive.formUnion(jwts.values)
    sensitive.insert(bookingToken)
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
        XCTAssertFalse(text.contains("/v1/"), "\(context): \(event.name) leaks a path: \(text)", file: file, line: line)
        for secret in secrets where text.contains(secret) || event.name.contains(secret) {
            XCTFail("\(context): \(event.name) leaks \(secret)", file: file, line: line)
        }
    }
    return received
}

func runJoinWindowFixture(_ fixture: SchedulingFixture, file: StaticString, line: UInt) {
    for item in fixture.value["cases"]?.arrayValue ?? [] {
        let appointment = Appointment(
            uid: "appointment-0001",
            status: "confirmed",
            patientProfileUid: nil,
            doctorUid: "doctor-0001",
            appointmentTypeUid: nil,
            start: dateFrom(item["start"]) ?? epochZero,
            end: dateFrom(item["end"]),
            estimatedDurationMinutes: intFrom(item["estimatedDurationMinutes"]),
            expiresAt: nil,
            confirmedAt: nil,
            cancelledAt: nil,
            cancellationReason: nil,
            visitReason: nil,
            previousAppointmentUid: nil
        )
        let now = dateFrom(item["now"]) ?? epochZero
        let name = item["name"]?.stringValue ?? "a case"
        XCTAssertEqual(canJoin(appointment, now: now), item["canJoin"]?.boolValue, "\(fixture.name): \(name)", file: file, line: line)
    }
}

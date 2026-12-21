import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// One chat fixture: its name, its parsed value, and the object `JSONSerialization` read, which
/// keeps whole numbers whole when a response body is sent on.
struct ChatFixture {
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

enum ChatFixtureError: Error, CustomStringConvertible {
    case missingDirectory
    case notAnObject(String)
    case unknownKeys(String, String, Set<String>)
    case missingFixture(String)
    case unknownCall(String)
    case noFailedSend
    case askedTooOften

    var description: String {
        switch self {
        case .missingDirectory:
            return "no chat conformance fixtures in the test resources"
        case .notAnObject(let name):
            return "\(name): not a JSON object"
        case .unknownKeys(let name, let place, let keys):
            return "\(name): unknown keys in \(place): \(keys.sorted())"
        case .missingFixture(let name):
            return "fixture \(name) is missing"
        case .unknownCall(let call):
            return "unknown call \(call)"
        case .noFailedSend:
            return "retry: no failed send to retry"
        case .askedTooOften:
            return "the provider was asked more often than the fixture has invites"
        }
    }
}

private let chatFixtureKeys: Set<String> = ["scenario", "kind", "jwts", "invites", "steps", "routes", "expected"]
private let inviteKeys: Set<String> = ["token", "fails"]
private let stepKeys: Set<String> = ["call", "args", "result"]
private let resultKeys: Set<String> = ["value", "error"]
private let responseKeys: Set<String> = ["status", "headers", "json", "text", "transport"]
private let expectedKeys: Set<String> = ["requests", "chatTokenProviderCalls", "events"]
private let requestKeys: Set<String> = ["route", "bookingToken", "query", "headers", "json", "text"]
private let eventKeys: Set<String> = ["name", "level", "attributes"]
private let allowedEventAttributes: Set<String> = ["method", "status", "attempt", "error"]
private let bookingHeader = "X-RxScale-Booking-Token"

/// A class of this test target, whose bundle holds the target's resource bundle.
private final class FixtureLocator {}

/// The test target's copy of the fixtures, `conformance/chat`, in its resource bundle.
///
/// The folder is found by looking, rather than through `Bundle.module`: the tests also see the chat
/// module's own `Bundle.module` through `@testable import`, which would make the name ambiguous. On
/// the iOS Simulator the resource bundle is inside the test bundle; with `swift test` on the Mac,
/// SwiftPM puts it next to the test bundle, in the build folder.
func chatFixtureDirectory() -> URL? {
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
        let directory = candidate.appendingPathComponent("conformance").appendingPathComponent("chat")
        if manager.fileExists(atPath: directory.path) {
            return directory
        }
    }
    return nil
}

/// Every fixture of the chat area, read from the copy in the test resources, sorted by file name.
/// Unknown keys fail the load, so a typo in a fixture cannot silently drop an expectation.
func loadChatFixtures() throws -> [ChatFixture] {
    guard let directory = chatFixtureDirectory() else {
        throw ChatFixtureError.missingDirectory
    }
    let files = try FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { file -> ChatFixture in
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: file)
        guard let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw ChatFixtureError.notAnObject(name)
        }
        let fixture = ChatFixture(name: name, value: JSONValue(foundation: object), raw: object)
        try checkKeys(fixture)
        return fixture
    }
}

private func checkKeys(_ fixture: ChatFixture) throws {
    func check(_ value: JSONValue?, _ allowed: Set<String>, _ place: String) throws {
        guard let value = value else {
            return
        }
        let unknown = value.objectKeys.subtracting(allowed)
        if !unknown.isEmpty {
            throw ChatFixtureError.unknownKeys(fixture.name, place, unknown)
        }
    }
    let value = fixture.value
    try check(value, chatFixtureKeys, "the fixture")
    for invite in value["invites"]?.arrayValue ?? [] {
        try check(invite, inviteKeys, "an invite")
    }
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

/// Runs the fixtures `names`.
func runChatFixtures(_ names: String..., file: StaticString = #filePath, line: UInt = #line) async throws {
    let all = try loadChatFixtures()
    for name in names {
        guard let fixture = all.first(where: { $0.name == name }) else {
            throw ChatFixtureError.missingFixture(name)
        }
        await runChatFixture(fixture, file: file, line: line)
    }
}

private let uuidPattern = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
private let uuidPlaceholder = try! NSRegularExpression(pattern: "^<uuid:([a-z0-9]+)>$")
private let requestField = "$request:"

/// `text` with every `$jwt:<name>` replaced by that JWT; the longer names first, so that one name
/// that starts another cannot take its place.
private func withJWTs(_ text: String, _ jwts: [String: String]) -> String {
    var result = text
    for (name, jwt) in jwts.sorted(by: { $0.key.count > $1.key.count }) {
        result = result.replacingOccurrences(of: "$jwt:" + name, with: jwt)
    }
    return result
}

/// The label of a `<uuid:x>` placeholder, or `nil`.
private func placeholderLabel(_ text: String) -> String? {
    let range = NSRange(text.startIndex..., in: text)
    guard let match = uuidPlaceholder.firstMatch(in: text, range: range), let label = Range(match.range(at: 1), in: text) else {
        return nil
    }
    return String(text[label])
}

private func isUUID(_ text: String) -> Bool {
    uuidPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
}

/// A response body of the fixture as the server sends it: `$jwt:` replaced, `$request:<field>` the
/// request's field.
private func answerBody(_ value: Any, jwts: [String: String], request: [String: Any]?) -> Any {
    if let text = value as? String {
        if text.hasPrefix(requestField) {
            return request?[String(text.dropFirst(requestField.count))] ?? NSNull()
        }
        return withJWTs(text, jwts)
    }
    if let list = value as? [Any] {
        return list.map { answerBody($0, jwts: jwts, request: request) }
    }
    if let object = value as? [String: Any] {
        return object.mapValues { answerBody($0, jwts: jwts, request: request) }
    }
    return value
}

private func stubAnswer(_ response: [String: Any], jwts: [String: String], request: ChatStubRequest) -> ChatStubAnswer {
    switch response["transport"] as? String {
    case "disconnect"?:
        return .failure(.networkConnectionLost)
    case let other?:
        return .response(status: 598, headers: [:], body: Data("unknown transport \(other)".utf8))
    case nil:
        break
    }
    let status = (response["status"] as? NSNumber)?.intValue ?? 598
    var headers = response["headers"] as? [String: String] ?? [:]
    var body = Data()
    if let json = response["json"] {
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            headers["Content-Type"] = "application/json"
        }
        let filled = answerBody(json, jwts: jwts, request: request.json)
        body = (try? JSONSerialization.data(withJSONObject: filled, options: [.fragmentsAllowed])) ?? Data()
    } else if let text = response["text"] as? String {
        body = Data(text.utf8)
    }
    return .response(status: status, headers: headers, body: body)
}

/// What the chat token provider of a fixture returns, and every conversation uid it was asked for.
private final class FixtureInvites: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [JSONValue]
    private var asked: [String] = []
    private var tooOften = false

    init(_ invites: [JSONValue]) {
        left = invites
    }

    var calls: [String] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    var askedTooOften: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tooOften
    }

    func next(_ conversationUid: String) throws -> String {
        lock.lock()
        asked.append(conversationUid)
        guard !left.isEmpty else {
            tooOften = true
            lock.unlock()
            throw ChatFixtureError.askedTooOften
        }
        let invite = left.removeFirst()
        lock.unlock()
        if invite["fails"]?.boolValue == true {
            throw ProviderFailure()
        }
        return invite["token"]?.stringValue ?? ""
    }
}

/// The app's backend did not answer the provider.
struct ProviderFailure: Error, CustomStringConvertible {
    var description: String {
        "The app's backend did not answer"
    }
}

private func perform(_ call: String, _ args: JSONValue, on client: ChatClient) async throws -> JSONValue {
    let conversationUid = args["conversationUid"]?.stringValue ?? ""
    switch call {
    case "open":
        return fixtureJSON(try await client.open(conversationUid))
    case "messages":
        let first = try await firstValue(client.messages(conversationUid), within: 20)
        return .array((first ?? []).map { fixtureJSON($0) })
    case "send":
        return fixtureJSON(try await client.send(conversationUid, text: args["text"]?.stringValue ?? ""))
    case "retry":
        guard let failed = client.pendingMessages(conversationUid).last(where: { $0.delivery == .failed }) else {
            throw ChatFixtureError.noFailedSend
        }
        return fixtureJSON(try await client.retry(conversationUid, message: failed))
    case "markRead":
        try await client.markRead(conversationUid, upTo: Int(args["upTo"]?.numberValue ?? 0))
        return .null
    case "typing":
        try await client.typing(conversationUid)
        return .null
    case "typingStatus":
        let first = try await firstValue(client.typingStatus(conversationUid), within: 20)
        return first.map { JSONValue.bool($0) } ?? .null
    default:
        throw ChatFixtureError.unknownCall(call)
    }
}

/// Every string of `value` under the keys `body` and `text`: the messages' and the steps' texts.
private func messageTexts(_ value: JSONValue?) -> [String] {
    switch value {
    case .object(let object)?:
        return object.flatMap { key, item -> [String] in
            if key == "body" || key == "text", let text = item.stringValue {
                return [text]
            }
            return messageTexts(item)
        }
    case .array(let items)?:
        return items.flatMap { messageTexts($0) }
    default:
        return []
    }
}

/// Checks that `actual` is `expected`, where a string `<uuid:x>` stands for a lower-case UUID v4:
/// the same label is the same value everywhere in the fixture, different labels are different values.
private func assertMatches(
    _ place: String,
    _ expected: JSONValue,
    _ actual: JSONValue,
    _ labels: inout [String: String],
    file: StaticString,
    line: UInt
) {
    if let text = expected.stringValue, let label = placeholderLabel(text) {
        assertUUID(place, label, actual.stringValue, &labels, file: file, line: line)
        return
    }
    switch (expected, actual) {
    case (.object(let expectedObject), .object(let actualObject)):
        XCTAssertEqual(Set(actualObject.keys), Set(expectedObject.keys), "\(place): keys", file: file, line: line)
        for (key, value) in expectedObject {
            if let other = actualObject[key] {
                assertMatches("\(place).\(key)", value, other, &labels, file: file, line: line)
            }
        }
    case (.array(let expectedItems), .array(let actualItems)):
        XCTAssertEqual(actualItems.count, expectedItems.count, "\(place): size", file: file, line: line)
        for (index, pair) in zip(expectedItems, actualItems).enumerated() {
            assertMatches("\(place)[\(index)]", pair.0, pair.1, &labels, file: file, line: line)
        }
    default:
        XCTAssertEqual(actual, expected, place, file: file, line: line)
    }
}

private func assertUUID(
    _ place: String,
    _ label: String,
    _ actual: String?,
    _ labels: inout [String: String],
    file: StaticString,
    line: UInt
) {
    guard let actual = actual, isUUID(actual) else {
        XCTFail("\(place): a lower-case UUID v4: \(actual ?? "nil")", file: file, line: line)
        return
    }
    let known = labels[label] ?? actual
    labels[label] = known
    XCTAssertEqual(actual, known, "\(place): the uuid labelled \(label)", file: file, line: line)
    XCTAssertEqual(labels.values.filter { $0 == actual }.count, 1, "\(place): each label is its own uuid", file: file, line: line)
}

/// Runs `fixture` through a `ChatClient` on an `RxScale` with a stubbed session, whose chat token
/// provider returns the fixture's invites, and checks every expected value: each step's result, the
/// requests per route with their query, headers and body, that no request carries a booking token,
/// the provider's calls, the SDK's events, that no event carries a path, an invite, a session, a
/// message text or another string of the fixture, and that the text of no error a step throws holds
/// an invite, a session, a message text or the conversation uid.
func runChatFixture(_ fixture: ChatFixture, file: StaticString, line: UInt) async {
    let context = "\(fixture.name): \(fixture.scenario)"
    var jwts: [String: String] = [:]
    for (name, claims) in fixture.raw["jwts"] as? [String: Any] ?? [:] {
        jwts[name] = testJWT(claims as? [String: Any] ?? [:])
    }
    let rawRoutes = fixture.raw["routes"] as? [String: Any] ?? [:]
    let queues = Shared<[String: [[String: Any]]]>([:])
    var routes: [String: [[String: Any]]] = [:]
    for (route, responses) in rawRoutes {
        routes[route] = (responses as? [Any] ?? []).map { $0 as? [String: Any] ?? [:] }
    }
    queues.value = routes

    let server = ChatServer()
    server.start()
    defer { server.stop() }
    let lock = NSLock()
    let knownJWTs = jwts
    for route in routes.keys {
        server.answer(route) { request in
            lock.lock()
            var all = queues.value
            var queue = all[route] ?? []
            let next = queue.isEmpty ? nil : queue.removeFirst()
            all[route] = queue
            queues.value = all
            lock.unlock()
            guard let response = next else {
                return .response(status: 599, headers: [:], body: Data("no response left for \(route)".utf8))
            }
            return stubAnswer(response, jwts: knownJWTs, request: request)
        }
    }
    // A route the fixture does not list answers 599, as in the other areas' runners.
    for route in [redeemRoute, messagesRoute, sendRoute, readRoute, typingRoute, typingStatusRoute] where routes[route] == nil {
        server.answer(route, .response(status: 599, headers: [:], body: Data("no response for \(route)".utf8)))
    }

    let invites = FixtureInvites(fixture.value["invites"]?.arrayValue ?? [])
    let events = Recorded<RxLogEvent>()
    let logger = RxLogger { event in events.append(event) }
    let rx = stubbedRxScale(server, logger: logger)
    let client = ChatClient(
        http: rx.http,
        chatTokenProvider: { conversationUid in try invites.next(conversationUid) },
        logger: logger,
        foreground: ChatForeground(isForeground: true),
        clock: .continuous
    )

    let steps = fixture.value["steps"]?.arrayValue ?? []
    var secrets = Set<String>()
    for invite in fixture.value["invites"]?.arrayValue ?? [] {
        if let token = invite["token"]?.stringValue {
            secrets.insert(token)
        }
    }
    secrets.formUnion(jwts.values)
    for step in steps {
        secrets.formUnion(messageTexts(step["args"]))
        if let uid = step["args"]?["conversationUid"]?.stringValue {
            secrets.insert(uid)
        }
    }
    let routeValues: [String: JSONValue] = fixture.value["routes"]?.objectValue ?? [:]
    for responses in routeValues.values {
        for response in responses.arrayValue ?? [] {
            secrets.formUnion(messageTexts(response["json"]))
        }
    }
    let errorSecrets = secrets.filter { $0.count >= 4 }

    var labels: [String: String] = [:]
    for (index, step) in steps.enumerated() {
        let call = step["call"]?.stringValue ?? ""
        let expected = substituteJWTs(step["result"] ?? .null, jwts)
        let actual: JSONValue
        do {
            let value = try await perform(call, step["args"] ?? .object([:]), on: client)
            actual = .object(["value": value])
        } catch let error as RxError {
            for text in errorTexts(error) {
                for secret in errorSecrets where text.contains(secret) {
                    XCTFail("\(context): step \(index): the error's text holds \"\(secret)\": \(text)", file: file, line: line)
                }
            }
            actual = .object(["error": fixtureJSON(error)])
        } catch {
            actual = .object(["unexpected": .string(String(describing: error))])
        }
        assertMatches("\(context): step \(index) (\(call)) result", expected, actual, &labels, file: file, line: line)
    }

    XCTAssertFalse(invites.askedTooOften, "\(context): the provider was asked more often than the fixture has invites", file: file, line: line)
    let expectedCalls = (fixture.value["expected"]?["chatTokenProviderCalls"]?.arrayValue ?? []).compactMap { $0.stringValue }
    XCTAssertEqual(invites.calls, expectedCalls, "\(context): chat token provider calls", file: file, line: line)

    // The reads of a stream that ended are cancelled; their last requests may still be on the way.
    try? await Task.sleep(nanoseconds: 50_000_000)
    let received = server.requests
    var actualByRoute: [String: [ChatStubRequest]] = [:]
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
            XCTAssertEqual(expected["bookingToken"]?.boolValue, false, "\(place): the chat never sends a booking token", file: file, line: line)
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
                } else if let text = value.stringValue, let label = placeholderLabel(text) {
                    assertUUID("\(place): \(header)", label, sent, &labels, file: file, line: line)
                } else {
                    XCTAssertEqual(sent, value.stringValue.map { withJWTs($0, jwts) }, "\(place): \(header)", file: file, line: line)
                }
            }

            if let json = expected["json"] {
                guard let sent = JSONValue(data: actual.body) else {
                    XCTFail("\(place): the body is not JSON", file: file, line: line)
                    continue
                }
                assertMatches("\(place): body", json, sent, &labels, file: file, line: line)
            }
            if let text = expected["text"]?.stringValue {
                XCTAssertEqual(String(decoding: actual.body, as: UTF8.self), text, "\(place): body", file: file, line: line)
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

    var sensitive = secrets
    for step in steps {
        sensitive.formUnion(step["args"]?.strings ?? [])
    }
    if let claims = fixture.value["jwts"] {
        sensitive.formUnion(claims.strings)
    }
    for responses in routeValues.values {
        for response in responses.arrayValue ?? [] {
            sensitive.formUnion(response["json"]?.strings ?? [])
        }
    }
    // The feature name of the 403 is the area's own word, also in the chat events' names.
    let leaks = sensitive.filter { $0.count >= 4 && $0 != "chat" }
    for event in events.values {
        let unknown = Set(event.attributes.keys).subtracting(allowedEventAttributes)
        XCTAssertTrue(unknown.isEmpty, "\(context): \(event.name) has attributes \(unknown.sorted())", file: file, line: line)
        let text = event.attributes.values.joined(separator: " ")
        XCTAssertFalse(text.contains("/v1/"), "\(context): \(event.name) leaks a path: \(text)", file: file, line: line)
        for secret in leaks where text.contains(secret) || event.name.contains(secret) {
            XCTFail("\(context): \(event.name) leaks \"\(secret)\"", file: file, line: line)
        }
    }
    _ = rx
}

/// `value` with every `$jwt:<name>` in its strings replaced by that JWT.
private func substituteJWTs(_ value: JSONValue, _ jwts: [String: String]) -> JSONValue {
    switch value {
    case .string(let text):
        return .string(withJWTs(text, jwts))
    case .array(let items):
        return .array(items.map { substituteJWTs($0, jwts) })
    case .object(let object):
        return .object(object.mapValues { substituteJWTs($0, jwts) })
    case .null, .bool, .number:
        return value
    }
}

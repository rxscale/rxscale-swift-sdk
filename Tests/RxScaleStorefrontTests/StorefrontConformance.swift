import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
import RxScaleQuestionnaire
@testable import RxScaleStorefront

/// One storefront fixture: its name, its parsed value, and the object `JSONSerialization` read,
/// which keeps whole numbers whole when a response body is sent on.
struct StorefrontFixture {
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

enum StorefrontFixtureError: Error, CustomStringConvertible {
    case missingDirectory
    case notAnObject(String)
    case unknownKeys(String, String, Set<String>)
    case missingFixture(String)
    case unknownCall(String)
    case badArgument(String)

    var description: String {
        switch self {
        case .missingDirectory:
            return "no storefront conformance fixtures in the test resources"
        case .notAnObject(let name):
            return "\(name): not a JSON object"
        case .unknownKeys(let name, let place, let keys):
            return "\(name): unknown keys in \(place): \(keys.sorted())"
        case .missingFixture(let name):
            return "fixture \(name) is missing"
        case .unknownCall(let call):
            return "unknown call \(call)"
        case .badArgument(let what):
            return "a step's argument is not as the fixtures write it: \(what)"
        }
    }
}

private let fixtureKeys: Set<String> = ["scenario", "kind", "storefront", "steps", "routes", "expected"]
private let storefrontKeys: Set<String> = ["slug", "publishableKey"]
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

/// The test target's copy of the fixtures, `conformance/storefront`, in its resource bundle.
///
/// The folder is found by looking, rather than through `Bundle.module`: the tests also see the
/// storefront module's own `Bundle.module` through `@testable import`, which would make the name
/// ambiguous. On the iOS Simulator the resource bundle is inside the test bundle; with `swift test`
/// on the Mac, SwiftPM puts it next to the test bundle, in the build folder.
func storefrontFixtureDirectory() -> URL? {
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
        let directory = candidate.appendingPathComponent("conformance").appendingPathComponent("storefront")
        if manager.fileExists(atPath: directory.path) {
            return directory
        }
    }
    return nil
}

/// Every fixture of the storefront area, read from the copy in the test resources, sorted by file
/// name. Unknown keys fail the load, so a typo in a fixture cannot silently drop an expectation.
func loadStorefrontFixtures() throws -> [StorefrontFixture] {
    guard let directory = storefrontFixtureDirectory() else {
        throw StorefrontFixtureError.missingDirectory
    }
    let files = try FileManager.default
        .contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { file -> StorefrontFixture in
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Data(contentsOf: file)
        guard let object = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            throw StorefrontFixtureError.notAnObject(name)
        }
        let fixture = StorefrontFixture(name: name, value: JSONValue(foundation: object), raw: object)
        try checkKeys(fixture)
        return fixture
    }
}

private func checkKeys(_ fixture: StorefrontFixture) throws {
    func check(_ value: JSONValue?, _ allowed: Set<String>, _ place: String) throws {
        guard let value = value else {
            return
        }
        let unknown = value.objectKeys.subtracting(allowed)
        if !unknown.isEmpty {
            throw StorefrontFixtureError.unknownKeys(fixture.name, place, unknown)
        }
    }
    let value = fixture.value
    try check(value, fixtureKeys, "the fixture")
    try check(value["storefront"], storefrontKeys, "the storefront")
    for step in value["steps"]?.arrayValue ?? [] {
        try check(step, stepKeys, "a step")
        try check(step["result"], resultKeys, "a result")
    }
    for responses in (value["routes"]?.objectValue ?? [:]).values {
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
func runStorefrontFixtures(_ names: String..., file: StaticString = #filePath, line: UInt = #line) async throws {
    let all = try loadStorefrontFixtures()
    for name in names {
        guard let fixture = all.first(where: { $0.name == name }) else {
            throw StorefrontFixtureError.missingFixture(name)
        }
        await runStorefrontFixture(fixture, file: file, line: line)
    }
}

private func stubAnswer(_ response: [String: Any]) -> StorefrontStubAnswer {
    switch response["transport"] as? String {
    case "disconnect"?:
        return .failure(.networkConnectionLost)
    case "timeout"?:
        return .failure(.timedOut)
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
        body = (try? JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])) ?? Data()
    } else if let text = response["text"] as? String {
        body = Data(text.utf8)
    }
    return .response(status: status, headers: headers, body: body)
}

/// A JSON value of a fixture as the questionnaire module's `RxJSON`.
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
        return .array(values.map(rxJSON))
    case .object(let values):
        return .object(values.mapValues(rxJSON))
    }
}

/// An `RxJSON` value in the tests' own notation.
func jsonValue(_ value: RxJSON) -> JSONValue {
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
        return .array(values.map(jsonValue))
    case .object(let values):
        return .object(values.mapValues(jsonValue))
    }
}

private func string(_ value: JSONValue?, _ what: String) throws -> String {
    guard let text = value?.stringValue else {
        throw StorefrontFixtureError.badArgument(what)
    }
    return text
}

private func optionalString(_ value: JSONValue?) -> String? {
    value?.stringValue
}

/// The `StorefrontRequest` of a step, in the fixtures' notation.
func storefrontRequest(_ json: JSONValue) throws -> StorefrontRequest {
    let address = json["deliveryAddress"]
    var lines: [StorefrontLine] = []
    for line in json["lines"]?.arrayValue ?? [] {
        let medicationText = try string(line["medicationText"], "medicationText")
        let unit = try string(line["unit"], "unit")
        lines.append(StorefrontLine(
            medicationText: medicationText,
            quantity: Int(line["quantity"]?.numberValue ?? -1),
            unit: unit,
            dosage: optionalString(line["dosage"]),
            singleDose: optionalString(line["singleDose"]),
            dailyDose: optionalString(line["dailyDose"])
        ))
    }
    var profileFields: [String: String] = [:]
    for (key, value) in json["profileFields"]?.objectValue ?? [:] {
        profileFields[key] = try string(value, "profileFields.\(key)")
    }
    var accepted: [String] = []
    for uid in json["acceptedTextUids"]?.arrayValue ?? [] {
        accepted.append(try string(uid, "acceptedTextUids"))
    }
    let deliveryAddress = StorefrontAddress(
        firstName: try string(address?["firstName"], "firstName"),
        lastName: try string(address?["lastName"], "lastName"),
        street: try string(address?["street"], "street"),
        houseNumber: try string(address?["houseNumber"], "houseNumber"),
        zipCode: try string(address?["zipCode"], "zipCode"),
        city: try string(address?["city"], "city"),
        country: try string(address?["country"], "country")
    )
    let verificationToken = try string(json["verificationToken"], "verificationToken")
    let pharmacyEmail = try string(json["pharmacyEmail"], "pharmacyEmail")
    return StorefrontRequest(
        verificationToken: verificationToken,
        questionnaireAnswers: (json["questionnaireAnswers"]?.objectValue ?? [:]).mapValues(rxJSON),
        pharmacyEmail: pharmacyEmail,
        deliveryAddress: deliveryAddress,
        lines: lines,
        acceptedTextUids: accepted,
        profileFields: profileFields
    )
}

/// `status`'s name in the fixtures: the Swift case name.
func fixtureName(_ status: StorefrontStatus) -> String {
    switch status {
    case .awaitingPayment:
        return "awaitingPayment"
    case .paymentFailed:
        return "paymentFailed"
    case .awaitingReview:
        return "awaitingReview"
    case .inReview:
        return "inReview"
    case .signed:
        return "signed"
    case .declined:
        return "declined"
    case .refunded:
        return "refunded"
    case .needsAttention:
        return "needsAttention"
    case .unknown:
        return "unknown"
    }
}

func fixtureJSON(_ configurator: StorefrontConfigurator) -> JSONValue {
    .object([
        "slug": .string(configurator.slug),
        "displayName": .string(configurator.displayName),
        "supportEmail": configurator.supportEmail.map { JSONValue.string($0) } ?? .null,
        "continueUrl": configurator.continueURL.map { JSONValue.string($0.absoluteString) } ?? .null,
        "isTestMode": .bool(configurator.isTestMode),
        "reviewFee": .object([
            "amount": .number(Double(configurator.reviewFee.amount)),
            "currency": .string(configurator.reviewFee.currency),
        ]),
        "questionnaire": .object([
            "model": jsonValue(.object(configurator.questionnaire.model)),
            "theme": configurator.questionnaire.theme.map { jsonValue(.object($0)) } ?? .null,
        ]),
        "acknowledgments": .array(configurator.acknowledgments.map { acknowledgment in
            .object([
                "key": .string(acknowledgment.key),
                "isRequired": .bool(acknowledgment.isRequired),
                "textUid": .string(acknowledgment.textUid),
                "version": .number(Double(acknowledgment.version)),
                "body": .string(acknowledgment.body),
            ])
        }),
        "profileFields": .array(configurator.profileFields.map { field in
            .object(["key": .string(field.key), "name": .string(field.name), "type": .string(field.type)])
        }),
    ])
}

func fixtureJSON(_ destination: StorefrontDestination) -> JSONValue {
    .object([
        "pharmacyEmail": destination.pharmacyEmail.map { JSONValue.string($0) } ?? .null,
        "canChange": .bool(destination.canChange),
    ])
}

func fixtureJSON(_ status: StorefrontRequestStatus) -> JSONValue {
    .object([
        "status": .string(fixtureName(status.status)),
        "submittedAt": .number(status.submittedAt.timeIntervalSince1970),
        "destination": fixtureJSON(status.destination),
    ])
}

private func perform(_ call: String, _ args: JSONValue, on client: StorefrontClient) async throws -> JSONValue {
    switch call {
    case "configurator":
        let configurator = try await client.configurator()
        return fixtureJSON(configurator)
    case "requestCode":
        let email = try string(args["email"], "email")
        try await client.requestCode(email: email)
        return .null
    case "confirm":
        let email = try string(args["email"], "email")
        let code = try string(args["code"], "code")
        let token = try await client.confirm(email: email, code: code)
        return .string(token)
    case "submitRequest":
        let request = try storefrontRequest(args["request"] ?? .null)
        let submitted = try await client.submitRequest(request)
        return .object([
            "checkoutUrl": .string(submitted.checkoutURL.absoluteString),
            "trackingToken": .string(submitted.trackingToken),
        ])
    case "status":
        let trackingToken = try string(args["trackingToken"], "trackingToken")
        let status = try await client.status(trackingToken: trackingToken)
        return fixtureJSON(status)
    case "setDestinationPharmacyEmail":
        let trackingToken = try string(args["trackingToken"], "trackingToken")
        let email = try string(args["email"], "email")
        let destination = try await client.setDestinationPharmacyEmail(trackingToken: trackingToken, email: email)
        return fixtureJSON(destination)
    case "savedTrackingToken":
        let token = try await client.savedTrackingToken()
        return token.map { JSONValue.string($0) } ?? .null
    case "forgetTrackingToken":
        try await client.forgetTrackingToken()
        return .null
    default:
        throw StorefrontFixtureError.unknownCall(call)
    }
}

/// Runs `fixture` through a `StorefrontClient` on an `RxScale` with a stubbed session, with the
/// tracking token kept in memory, and checks every expected value: each step's result; the requests
/// per route with their query (none), headers and body; that no request carries a booking token;
/// the SDK's events; that no event carries a path or any string of the fixture; and that the text
/// of no error a step throws holds a string of four or more characters of the arguments or the
/// response bodies, the storefront's public slug and the API's own words that the expected error
/// carries left aside.
func runStorefrontFixture(_ fixture: StorefrontFixture, file: StaticString, line: UInt) async {
    let context = "\(fixture.name): \(fixture.scenario)"
    let rawRoutes = fixture.raw["routes"] as? [String: Any] ?? [:]
    let queues = Shared<[String: [[String: Any]]]>([:])
    var routes: [String: [[String: Any]]] = [:]
    for (route, responses) in rawRoutes {
        routes[route] = (responses as? [Any] ?? []).map { $0 as? [String: Any] ?? [:] }
    }
    queues.value = routes

    let server = StorefrontServer()
    server.start()
    defer { server.stop() }
    let lock = NSLock()
    for route in routes.keys {
        server.answer(route) { _ in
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
            return stubAnswer(response)
        }
    }

    var storefront: RxStorefrontAddress?
    if let address = fixture.value["storefront"], !address.isNull {
        storefront = RxStorefrontAddress(
            slug: address["slug"]?.stringValue ?? "",
            publishableKey: address["publishableKey"]?.stringValue ?? ""
        )
    }
    let events = Recorded<RxLogEvent>()
    let logger = RxLogger { event in events.append(event) }
    let client = stubbedClient(server, storefront: storefront, logger: logger)

    let slug = storefront?.slug
    let steps = fixture.value["steps"]?.arrayValue ?? []
    // Everything the patient or the server gave, but the storefront's public slug.
    var secrets = Set<String>()
    for step in steps {
        secrets.formUnion(step["args"]?.strings ?? [])
    }
    let routeValues: [String: JSONValue] = fixture.value["routes"]?.objectValue ?? [:]
    for responses in routeValues.values {
        for response in responses.arrayValue ?? [] {
            secrets.formUnion(response["json"]?.strings ?? [])
        }
    }
    let leaks = secrets.filter { $0.count >= 4 && $0 != slug }

    for (index, step) in steps.enumerated() {
        let call = step["call"]?.stringValue ?? ""
        let expected = step["result"] ?? .null
        let actual: JSONValue
        do {
            let args = step["args"] ?? .object([:])
            // A call that never ends fails this fixture in seconds, not the whole test run.
            let value = try await bounded("\(context): step \(index) (\(call))", seconds: 30, file: file, line: line) {
                try await perform(call, args, on: client)
            }
            actual = .object(["value": value])
        } catch let error as RxError {
            // The API's own words that the error is to carry, such as a refusal's message, are the
            // error's content; everything else the patient or the server gave must stay out.
            var allowed = Set(expected["error"]?.strings ?? [])
            allowed.formUnion(expected["error"]?["fields"]?.objectKeys ?? [])
            for text in errorTexts(error) {
                for secret in leaks.subtracting(allowed) where text.contains(secret) {
                    XCTFail("\(context): step \(index): the error's text holds \"\(secret)\": \(text)", file: file, line: line)
                }
            }
            actual = .object(["error": fixtureJSON(error)])
        } catch {
            actual = .object(["unexpected": .string(String(describing: error))])
        }
        XCTAssertEqual(actual, expected, "\(context): step \(index) (\(call)) result", file: file, line: line)
    }

    let received = server.requests
    var actualByRoute: [String: [StorefrontStubRequest]] = [:]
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
            XCTAssertEqual(expected["bookingToken"]?.boolValue, false, "\(place): the storefront never sends a booking token", file: file, line: line)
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

            if let json = expected["json"] {
                guard let sent = JSONValue(data: actual.body) else {
                    XCTFail("\(place): the body is not JSON", file: file, line: line)
                    continue
                }
                XCTAssertEqual(sent, json, "\(place): body", file: file, line: line)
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

    for event in events.values {
        let unknown = Set(event.attributes.keys).subtracting(allowedEventAttributes)
        XCTAssertTrue(unknown.isEmpty, "\(context): \(event.name) has attributes \(unknown.sorted())", file: file, line: line)
        let text = event.attributes.values.joined(separator: " ")
        XCTAssertFalse(text.contains("/v1/"), "\(context): \(event.name) leaks a path: \(text)", file: file, line: line)
        for secret in leaks where text.contains(secret) || event.name.contains(secret) {
            XCTFail("\(context): \(event.name) leaks \"\(secret)\"", file: file, line: line)
        }
    }
}

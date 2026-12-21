import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class ErrorMappingTests: XCTestCase {
    func testDecodesEveryErrorShape() async throws {
        let fixtures = try loadFixtures("core").filter { $0.fixture.kind == "error" }
        let names = await runFixtures(fixtures)

        let cases = Set(fixtures.compactMap { $0.fixture.expected.result["error"]?["case"]?.stringValue })
        XCTAssertEqual(
            cases,
            [
                "network", "timeout", "rateLimited", "notFound", "validation",
                "conflict", "paymentRequired", "server", "unauthorized", "featureUnavailable",
            ],
            "every RxError case has an error fixture"
        )
        let shapes: Set<String> = [
            "error-400-field-map", "error-400-message-list", "error-400-message-string",
            "error-401-code-description", "error-403-feature", "error-429-html-retry-after",
        ]
        XCTAssertEqual(shapes.intersection(names), shapes, "the five body shapes plus an HTML 429 are covered")
    }

    /// The `RxError.network` that `request` fails with when every attempt meets a lost connection,
    /// and the server's record of the first attempt.
    private func networkError(of request: RxRequest) async throws -> (error: RxError, underlying: Error, sent: RecordedRequest) {
        let server = StubServer(replies: [StubReply](repeating: .failure(URLError(.networkConnectionLost)), count: 3))
        server.start()
        defer { server.stop() }
        do {
            _ = try await testClient().send(request)
        } catch RxError.network(let underlying) {
            let sent = try XCTUnwrap(server.requests.first)
            return (RxError.network(underlying: underlying), underlying, sent)
        }
        throw NoNetworkError()
    }

    private struct NoNetworkError: Error {}

    /// Every text form of `error` and of its underlying error.
    private func texts(of error: RxError, _ underlying: Error) -> [String] {
        [
            error.localizedDescription,
            String(describing: error),
            String(reflecting: error),
            String(describing: underlying),
            underlying.localizedDescription,
            String(describing: (underlying as NSError).userInfo),
        ]
    }

    func testANetworkFailureNamesTheMethodAndPathButNotTheQuery() async throws {
        let request = RxRequest(method: "GET", path: "/v1/scheduling/appointment-types", query: ["shop_uid": "shop-7c1e"])
        let (error, underlying, sent) = try await networkError(of: request)

        XCTAssertEqual(error.localizedDescription, "The network request failed: GET /v1/scheduling/appointment-types")
        XCTAssertEqual((underlying as? URLError)?.code, URLError.Code.networkConnectionLost, "the failure's code is kept")
        XCTAssertEqual(
            (underlying as? URLError)?.failingURL?.absoluteString,
            "https://api.example.com/v1/scheduling/appointment-types",
            "the failing URL without its query"
        )
        for text in texts(of: error, underlying) {
            XCTAssertFalse(text.contains("shop-7c1e") || text.contains("shop_uid"), "the query stays out of the error: \(text)")
        }
        XCTAssertEqual(sent.url.query, "shop_uid=shop-7c1e", "the request itself sent the query")
        XCTAssertEqual(
            RxError.network(underlying: URLError(.notConnectedToInternet)).localizedDescription,
            "The network request failed",
            "an app can still build one for its own tests"
        )
    }

    func testANetworkFailureNamesThePathTemplateNotItsArguments() async throws {
        let request = RxRequest(
            method: "GET",
            path: "/v1/patient/meeting-rooms/{room}/display-title",
            pathArguments: ["room": "room-7c1e"]
        )
        let (error, underlying, sent) = try await networkError(of: request)

        XCTAssertEqual(error.localizedDescription, "The network request failed: GET /v1/patient/meeting-rooms/{room}/display-title")
        XCTAssertEqual(
            (underlying as? URLError)?.failingURL?.absoluteString,
            "https://api.example.com/v1/patient/meeting-rooms/%7Broom%7D/display-title",
            "the failing URL holds the template"
        )
        for text in texts(of: error, underlying) {
            XCTAssertFalse(text.contains("room-7c1e"), "the room name stays out of the error: \(text)")
        }
        XCTAssertEqual(sent.url.path, "/v1/patient/meeting-rooms/room-7c1e/display-title", "the server still gets the room in the path")
    }

    func testKeepsTheServerMessageOfAConflict() {
        let error = mapHttpError(status: 409, retryAfterHeader: nil, body: Data("{\"error\": \"This time slot is already taken.\"}".utf8))
        guard case .conflict(let message) = error else {
            return XCTFail("expected conflict, got \(error)")
        }
        XCTAssertEqual(message, "This time slot is already taken.")
        XCTAssertEqual(error.localizedDescription, "This time slot is already taken.")
    }

    func testReadsOnlyStringCodesAndFeatures() {
        let numericFeature = mapHttpError(status: 403, retryAfterHeader: nil, body: Data("{\"feature\": 7, \"code\": \"x\"}".utf8))
        guard case .unauthorized(let code) = numericFeature else {
            return XCTFail("expected unauthorized, got \(numericFeature)")
        }
        XCTAssertEqual(code, "x")

        let featureOn401 = mapHttpError(status: 401, retryAfterHeader: nil, body: Data("{\"feature\": \"chat\"}".utf8))
        guard case .unauthorized(nil) = featureOn401 else {
            return XCTFail("a 401 never maps to featureUnavailable, got \(featureOn401)")
        }

        let negativeRetry = mapHttpError(status: 429, retryAfterHeader: "-5", body: Data())
        guard case .rateLimited(nil) = negativeRetry else {
            return XCTFail("a negative Retry-After is ignored, got \(negativeRetry)")
        }
    }
}

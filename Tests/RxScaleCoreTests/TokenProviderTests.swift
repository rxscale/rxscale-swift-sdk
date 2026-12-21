import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class TokenProviderTests: XCTestCase {
    /// What a request with a token from `provider` throws, and how many requests reached the server.
    private func outcome(
        of provider: @escaping @Sendable () async throws -> String,
        logger: RxLogger? = nil
    ) async -> (error: Error?, requests: Int) {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: Data("{}".utf8))])
        server.start()
        defer { server.stop() }
        let cache = RxTokenCache(provider: provider, now: { TimeInterval(nowEpochSeconds) })
        let request = RxRequest(
            method: "GET",
            path: "/v1/conformance",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        do {
            _ = try await testClient(logger: logger).send(request)
            return (nil, server.requests.count)
        } catch {
            return (error, server.requests.count)
        }
    }

    func testAProviderThatThrowsFailsTheCallWithTokenProvider() async {
        struct NoSignedInPatient: Error {}
        let thrown: [Error] = [URLError(.notConnectedToInternet), NoSignedInPatient(), RxError.notFound]
        for error in thrown {
            let (failure, requests) = await outcome { throw error }
            guard case .tokenProvider(let underlying)? = failure as? RxError else {
                XCTFail("\(error) becomes RxError.tokenProvider, got \(String(describing: failure))")
                continue
            }
            XCTAssertEqual(
                String(reflecting: type(of: underlying)),
                String(reflecting: type(of: error)),
                "the provider's error is underlying"
            )
            XCTAssertEqual(requests, 0, "nothing is sent without a token")
        }
    }

    func testACancellationInsideTheProviderIsTokenProviderNotACancellation() async {
        // The caller is not cancelled: the provider gave up by itself, as a timeout inside it would.
        let (failure, requests) = await outcome { throw CancellationError() }
        guard case .tokenProvider? = failure as? RxError else {
            return XCTFail("the caller was not cancelled, so it gets an RxError, got \(String(describing: failure))")
        }
        XCTAssertEqual(requests, 0)
    }

    func testATokenAnHttpHeaderCannotCarryIsRefusedWithoutItsText() async {
        let secret = "tok-7f3a9c"
        let tokens = ["\(secret)\nX-Injected: 1", "\(secret)\r", "\(secret)\u{0}", "\(secret)-\u{E9}", "\(secret)\u{7F}"]
        for token in tokens {
            let (failure, requests) = await outcome { token }
            guard let error = failure as? RxError, case .tokenProvider(let underlying) = error else {
                XCTFail("an unusable token is the provider's failure, got \(String(describing: failure))")
                continue
            }
            let texts = [
                error.localizedDescription,
                String(describing: error),
                String(reflecting: error),
                underlying.localizedDescription,
                String(describing: underlying),
                String(reflecting: underlying),
            ]
            for text in texts {
                XCTAssertFalse(text.contains(secret), "the token stays out of the error: \(text)")
            }
            XCTAssertEqual(requests, 0, "nothing is sent with the token")
        }
    }

    func testAnUnusableTokenIsNotKeptForTheNextRequest() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        // A JWT with a readable exp, so the cache would keep it if the refusal did not drop it.
        let unusable = jwt(exp: nowEpochSeconds + 600, id: 0) + "\n"
        let usable = jwt(exp: nowEpochSeconds + 600, id: 1)
        let calls = Counter()
        let cache = RxTokenCache(
            provider: { calls.next() == 0 ? unusable : usable },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let request = RxRequest(
            method: "GET",
            path: "/v1/conformance",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let client = testClient()
        do {
            _ = try await client.send(request)
            XCTFail("expected RxError.tokenProvider")
        } catch let error as RxError {
            if case .tokenProvider = error {} else {
                XCTFail("expected RxError.tokenProvider, got \(error)")
            }
        }

        _ = try await client.send(request)

        XCTAssertEqual(calls.value, 2, "the next request asks the provider again")
        XCTAssertEqual(server.requests.map { $0.header("X-RxScale-Booking-Token") }, [usable])
    }

    func testAProviderFailureIsLoggedLikeEveryOtherFailedRequest() async {
        struct BackendFailure: Error, LocalizedError {
            var errorDescription: String? {
                "the backend for tok-7f3a9c answered 500"
            }
        }
        let providers: [@Sendable () async throws -> String] = [
            { throw BackendFailure() },
            { "tok-7f3a9c\nX-Injected: 1" },
        ]
        let expected = RxLogEvent(
            name: "http_error",
            level: .warning,
            attributes: ["method": "GET", "status": "token_provider", "error": "tokenProvider"]
        )
        for provider in providers {
            let events = Recorder<RxLogEvent>()
            _ = await outcome(of: provider, logger: recordingLogger(events))
            XCTAssertEqual(events.values, [expected], "one http_error with the case name, no message and no token")
        }
    }

    func testTheCallersOwnCancellationIsNotLoggedAsAProviderFailure() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        let gate = ProviderGate()
        let cache = RxTokenCache(provider: { try await gate.provide() }, now: { TimeInterval(nowEpochSeconds) })
        let events = Recorder<RxLogEvent>()
        let client = testClient(logger: recordingLogger(events))
        let request = RxRequest(
            method: "GET",
            path: "/v1/conformance",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let pending = Task { try await client.send(request) }
        try await waitUntil("the request waits for its token") { await cache.waitingCallers() == 1 }

        pending.cancel()
        let result = await pending.result

        XCTAssertTrue(isCancellation(result), "\(result)")
        XCTAssertEqual(events.values, [], "a cancelled call is no failed request")
    }

    func testATokenWithSpacesOrTabsIsSent() async {
        let (failure, requests) = await outcome { "opaque token\twith spaces" }
        XCTAssertNil(failure)
        XCTAssertEqual(requests, 1)
    }
}

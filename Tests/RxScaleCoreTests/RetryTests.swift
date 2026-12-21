import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class RetryTests: XCTestCase {
    func testRetriesOnlyIdempotentRequests() async throws {
        let fixtures = try loadFixtures("core").filter { $0.fixture.kind == "retry" }
        XCTAssertGreaterThanOrEqual(fixtures.count, 10, "the retry fixtures are present")
        await runFixtures(fixtures)

        let byName = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.name, $0.fixture) })
        XCTAssertEqual(byName["retry-get-502-then-200"]?.expected.requests, 2)
        XCTAssertEqual(byName["retry-post-without-idempotency-key-502"]?.expected.requests, 1)
    }

    func testBacksOffHalfASecondThenOneSecond() {
        XCTAssertEqual(RxHttpClient.backoff(retry: 1), 0.5)
        XCTAssertEqual(RxHttpClient.backoff(retry: 2), 1.0)
        XCTAssertTrue(RxHttpClient.isIdempotent(method: "POST", headers: ["idempotency-key": "key-0001"]))
        XCTAssertFalse(RxHttpClient.isIdempotent(method: "POST", headers: ["Idempotency-Key": "  "]))
        XCTAssertFalse(RxHttpClient.isIdempotent(method: "PATCH", headers: ["Idempotency-Key": "key-0001"]))
    }

    func testDoesNotCacheResponsesOrCookies() {
        let configuration = RxHttpClient.defaultConfiguration()
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 30)
    }

    func testAStalledReadEndsAfterTheRequestTimeoutAsATimeout() async throws {
        // The session waits 5 s (StubServer.configuration); the request's own 1 s must win, as the
        // 5 s of the join's two soft reads win over the session's 30 s.
        let server = StubServer(replies: [.stall])
        server.start()
        defer { server.stop() }
        let started = Date()
        do {
            _ = try await testClient().send(RxRequest(method: "GET", path: "/v1/x", timeout: 1))
            XCTFail("expected RxError.timeout")
        } catch RxError.timeout {
        } catch {
            XCTFail("expected RxError.timeout from URLSession ending the stalled read, got \(error)")
        }
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertGreaterThanOrEqual(elapsed, 0.9, "the request waited for its timeout")
        XCTAssertLessThan(elapsed, 4, "the request's 1 s ended it, not the session's 5 s")
        XCTAssertEqual(server.requests.count, 1, "a timeout is not retried")
    }

    func testStopsWhenTheBackoffWaitIsCancelled() async throws {
        let server = StubServer(replies: [.response(status: 503, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        let client = RxHttpClient(
            baseURL: testBaseURL,
            configuration: StubServer.configuration(),
            sdkVersion: RxScale.sdkVersion,
            clientInfo: FakeClientInfo(),
            logger: nil,
            sleep: { _ in throw CancellationError() }
        )
        do {
            _ = try await client.send(RxRequest(method: "GET", path: "/v1/x"))
            XCTFail("expected a cancellation")
        } catch is CancellationError {
            XCTAssertEqual(server.requests.count, 1)
        }
    }
}

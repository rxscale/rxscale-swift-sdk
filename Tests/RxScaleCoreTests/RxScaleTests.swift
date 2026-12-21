import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class RxScaleTests: XCTestCase {
    /// A configuration on the example host: nothing in these tests may reach the production API.
    private func configuration(bookingTokenProvider: (@Sendable () async throws -> String)? = nil) -> RxScaleConfiguration {
        RxScaleConfiguration(environment: .custom(testBaseURL), bookingTokenProvider: bookingTokenProvider)
    }

    func testSetsUpTheBookingTokenOnlyWithAProvider() {
        let withProvider = RxScale(configuration: configuration(bookingTokenProvider: { "token" }))
        guard case let .token(headerName, scheme, _)? = withProvider.bookingAuth else {
            return XCTFail("expected a booking token")
        }
        XCTAssertEqual(headerName, "X-RxScale-Booking-Token")
        XCTAssertNil(scheme)

        XCTAssertNil(RxScale(configuration: configuration()).bookingAuth)
    }

    func testKeepsOneClientPerInstance() {
        final class ExampleClient {}
        let rx = RxScale(configuration: configuration())
        let calls = Counter()
        let first = rx.client(ExampleClient.self) { _ in
            _ = calls.next()
            return ExampleClient()
        }
        let second = rx.client(ExampleClient.self) { _ in
            _ = calls.next()
            return ExampleClient()
        }
        XCTAssertTrue(first === second)
        XCTAssertEqual(calls.value, 1)

        let other = RxScale(configuration: configuration())
        XCTAssertFalse(other.client(ExampleClient.self) { _ in ExampleClient() } === first)
    }

    func testConcurrentCallersGetTheSameClient() {
        final class SlowClient {}
        let rx = RxScale(configuration: configuration())
        let calls = Counter()
        let clients = Recorder<ObjectIdentifier>()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let client = rx.client(SlowClient.self) { _ in
                _ = calls.next()
                // Long enough for the other callers to arrive while the first one creates it.
                Thread.sleep(forTimeInterval: 0.05)
                return SlowClient()
            }
            clients.append(ObjectIdentifier(client))
        }
        XCTAssertEqual(calls.value, 1, "the client is created once")
        XCTAssertEqual(clients.values.count, 8)
        XCTAssertEqual(Set(clients.values).count, 1, "every caller gets that one client")
    }

    /// The seam the other SDK packages test their clients through: every request of the instance
    /// goes through the given protocol classes, and a retry waits with the given `sleep`. The rest
    /// of the session stays the SDK's own: ephemeral, no cache, no cookies.
    func testAnInstanceWithGivenProtocolClassesLoadsItsRequestsThroughThem() async throws {
        let server = StubServer(replies: [
            .response(status: 503, headers: [:], body: nil),
            .response(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)),
        ])
        server.start()
        defer { server.stop() }
        let waits = Recorder<TimeInterval>()
        let rx = RxScale(
            configuration: configuration(),
            protocolClasses: [StubURLProtocol.self],
            sleep: { seconds in waits.append(seconds) }
        )

        let session = rx.http.session.configuration
        XCTAssertEqual(session.protocolClasses?.map { ObjectIdentifier($0) }, [ObjectIdentifier(StubURLProtocol.self)])
        XCTAssertNil(session.urlCache, "no cache")
        XCTAssertEqual(session.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(session.httpCookieStorage, "no cookies")
        XCTAssertFalse(session.httpShouldSetCookies)
        XCTAssertEqual(session.httpCookieAcceptPolicy, .never)
        XCTAssertEqual(session.timeoutIntervalForRequest, 30, "the SDK's own timeout")

        let response = try await rx.http.send(RxRequest(method: "GET", path: "/v1/example"))

        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(server.requests.map { $0.url.absoluteString }, [
            "https://api.example.com/v1/example",
            "https://api.example.com/v1/example",
        ])
        XCTAssertEqual(waits.values, [0.5], "the retry waited with the given sleep")
    }

    func testAClientMayUseAnotherClientWhenItIsCreated() {
        final class Inner {}
        final class Outer {
            let inner: Inner

            init(inner: Inner) {
                self.inner = inner
            }
        }
        let rx = RxScale(configuration: configuration())
        let outer = rx.client(Outer.self) { rx in
            Outer(inner: rx.client(Inner.self) { _ in Inner() })
        }
        XCTAssertTrue(outer.inner === rx.client(Inner.self) { _ in Inner() })
    }
}

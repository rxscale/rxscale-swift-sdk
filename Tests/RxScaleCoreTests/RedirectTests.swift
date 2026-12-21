import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class RedirectTests: XCTestCase {
    /// The stub reports each fixture's 3xx as a redirect, so the session asks the SDK's delegate,
    /// which refuses: a followed redirect would reach the stub server as a second request.
    func testDoesNotFollowRedirects() async throws {
        let fixtures = try loadFixtures("core").filter { $0.name.contains("redirect") }
        XCTAssertEqual(
            Set(fixtures.map { $0.name }),
            ["error-307-redirect-not-followed", "token-redirect-to-other-host-not-followed"]
        )
        await runFixtures(fixtures)
    }

    /// The control for the test above: a session whose delegate follows redirects. The stub must
    /// report the 3xx as a redirect that the session asks its delegate about, or the fixtures would
    /// pass without the SDK's refusal being asked at all.
    func testTheStubReportsARedirectThatAFollowingSessionFollows() async throws {
        let server = StubServer(replies: [
            .response(status: 302, headers: ["Location": "https://elsewhere.example.com/v1/conformance"], body: nil),
            .response(status: 200, headers: [:], body: Data("{}".utf8)),
        ])
        server.start()
        defer { server.stop() }
        let follower = RedirectFollower()
        let session = URLSession(configuration: StubServer.configuration(), delegate: follower, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (_, response) = try await session.data(for: URLRequest(url: URL(string: "https://api.example.com/v1/conformance")!))

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "the redirect was followed")
        XCTAssertEqual(follower.redirects, 1, "the session asked its delegate")
        XCTAssertEqual(server.requests.map { $0.url.host }, ["api.example.com", "elsewhere.example.com"])
    }

    /// The callback itself, without a session: it is the one `URLSessionTaskDelegate` names, and it
    /// answers every redirect with `nil`. Not async, because the selector of a method that has an
    /// async variant draws a warning in an async function.
    func testTheRedirectCallbackRefusesEveryRedirect() throws {
        let client = testClient()
        let delegate = try XCTUnwrap(client.session.delegate as? RxRedirectBlocker, "the session refuses redirects")
        let selector = #selector(
            URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)
        )
        XCTAssertTrue(delegate.responds(to: selector), "the redirect callback is the URLSessionTaskDelegate method")

        let original = URL(string: "https://api.example.com/v1/conformance")!
        let target = URL(string: "https://elsewhere.example.com/v1/conformance")!
        let response = try XCTUnwrap(HTTPURLResponse(
            url: original,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": target.absoluteString]
        ))
        let task = client.session.dataTask(with: original)
        var answered = false
        var followed: URLRequest?
        delegate.urlSession(client.session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: target)) { request in
            answered = true
            followed = request
        }
        task.cancel()
        XCTAssertTrue(answered)
        XCTAssertNil(followed, "a redirect would carry the booking token to its target")
    }
}

/// Follows every redirect and counts them.
private final class RedirectFollower: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var redirects: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        count += 1
        lock.unlock()
        completionHandler(request)
    }
}

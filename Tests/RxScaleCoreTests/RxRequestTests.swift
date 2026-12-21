import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class RxRequestTests: XCTestCase {
    func testAPlaceholderIsAWholeSegmentNamedWithALetterFirst() {
        XCTAssertEqual(pathPlaceholders("/v1/patient/meeting-rooms/{room}/display-title"), ["room"])
        XCTAssertEqual(pathPlaceholders("/v1/a/{uid}/b/{other_2}"), ["uid", "other_2"])
        XCTAssertEqual(pathPlaceholders("/v1/{}/x{uid}/{uid}x/{1x}/{u-id}"), [], "no other segment is a placeholder")
        XCTAssertEqual(pathPlaceholders("/v1/patient/sdk-config"), [])
    }

    func testAPathArgumentIsSentAsOneEncodedSegment() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        _ = try await testClient().send(RxRequest(method: "GET", path: "/v1/x/{value}/y", pathArguments: ["value": "a b?c#d"]))

        let sent = try XCTUnwrap(server.requests.first)
        let path = URLComponents(url: sent.url, resolvingAgainstBaseURL: false)?.percentEncodedPath
        XCTAssertEqual(path, "/v1/x/a%20b%3Fc%23d/y", "the argument is one segment: ' ', '?' and '#' are encoded")
        XCTAssertNil(sent.url.query)
        XCTAssertNil(sent.url.fragment)
    }

    func testAPathArgumentMustBeOneRealSegment() {
        // RxRequest's init traps with this message, which XCTest cannot catch. An empty or dot
        // segment can be dropped or resolved, so appointments/{uid}/cancel would reach another
        // route; a server can decode %2F or %5C into a separator before it routes.
        for value in ["", ".", "..", "a/b", "a\\b"] {
            XCTAssertEqual(
                pathArgumentProblem(["uid": value]),
                "RxRequest.pathArguments[uid] is not one path segment",
                "refused: \(String(reflecting: value))"
            )
        }
        XCTAssertEqual(
            pathArgumentProblem(["uid": "appointment-0001", "room": ".."]),
            "RxRequest.pathArguments[room] is not one path segment",
            "the message names the placeholder, never the value"
        )
        XCTAssertNil(pathArgumentProblem(["uid": "appointment-0001", "room": "room-0001"]))
        XCTAssertNil(pathArgumentProblem([:]))
    }
}

import Foundation
import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class JoinPayloadTests: XCTestCase {
    private func token(_ claims: String) -> String {
        let header = base64URL(Data("{\"alg\":\"HS256\"}".utf8))
        return header + "." + base64URL(Data(claims.utf8)) + ".c2ln"
    }

    private func configReply(_ serverURL: String) -> StubReply {
        let body = "{\"video\":{\"provider\":\"jitsi\",\"server_url\":\"\(serverURL)\"}}"
        return .response(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
    }

    func testReadsTheVideoHostFromSub() {
        XCTAssertEqual(jwtVideoHost(token("{\"sub\":\"meet.example.com\"}")), "meet.example.com")
        XCTAssertEqual(jwtVideoHost(token("{\"sub\":\"meet.example.com:8443\"}")), "meet.example.com:8443")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"https://meet.example.com\"}")), "a scheme is not a host")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"meet.example.com/room\"}")), "a path is not a host")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"user@meet.example.com\"}")), "user info is not a host")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"meet.example.com\\n\"}")), "a trailing line break is not a host")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"meet.example.com:123456\"}")), "a port has at most 5 digits")
        XCTAssertNil(jwtVideoHost(token("{\"sub\":\"\"}")))
        XCTAssertNil(jwtVideoHost(token("{\"sub\":42}")))
        XCTAssertNil(jwtVideoHost(token("{\"room\":\"room-0001\"}")))
        XCTAssertNil(jwtVideoHost("opaque-token"))
    }

    func testAcceptsOnlyAnHttpsServerUrlWithoutPath() {
        XCTAssertEqual(serverURLAuthority("https://meet.example.com"), "meet.example.com")
        XCTAssertEqual(serverURLAuthority("https://meet.example.com/"), "meet.example.com")
        XCTAssertEqual(serverURLAuthority("https://meet.example.com:8443"), "meet.example.com:8443")
        XCTAssertEqual(serverURLAuthority("HTTPS://Meet.Example.com"), "Meet.Example.com")
        XCTAssertNil(serverURLAuthority("http://meet.example.com"))
        XCTAssertNil(serverURLAuthority("http://MEET.example.com"))
        XCTAssertNil(serverURLAuthority("https://meet.example.com/jitsi"))
        XCTAssertNil(serverURLAuthority("https://meet.example.com//"))
        XCTAssertNil(serverURLAuthority("https://user@meet.example.com"))
        XCTAssertNil(serverURLAuthority("https://meet.example.com\n"))
        XCTAssertNil(serverURLAuthority("https://"))
        XCTAssertNil(serverURLAuthority("meet.example.com"))
    }

    func testComparesHostsWithoutCaseAndSkipsTheTitleOfARoomThatIsNoPathSegment() async throws {
        let server = StubServer(replies: [configReply("https://MEET.example.com")])
        server.start()
        defer { server.stop() }
        let events = Recorder<RxLogEvent>()
        let logger = recordingLogger(events)
        let resolver = RxJoinPayloads(http: testClient(logger: logger), logger: logger)
        let payload = try await resolver.resolve(
            roomName: "../holds",
            token: token("{\"sub\":\"meet.example.com\"}"),
            expiresAt: Date(timeIntervalSince1970: TimeInterval(nowEpochSeconds))
        )

        XCTAssertEqual(payload?.serverURL.absoluteString, "https://MEET.example.com")
        XCTAssertNil(payload?.displayTitle)
        XCTAssertEqual(server.requests.map { $0.url.path }, ["/v1/patient/sdk-config"], "one read, and no title request")
        XCTAssertFalse(events.values.contains { $0.name == "video_host_mismatch" })
    }

    func testATimedOutConfigurationIsNotReadAgain() async throws {
        let server = StubServer(replies: [.failure(URLError(.timedOut)), configReply("https://meet.example.com")])
        server.start()
        defer { server.stop() }
        let resolver = RxJoinPayloads(http: testClient(), logger: nil)
        let payload = try await resolver.resolve(
            roomName: "../holds",
            token: token("{\"sub\":\"meet.example.com\"}"),
            expiresAt: Date(timeIntervalSince1970: TimeInterval(nowEpochSeconds))
        )

        XCTAssertEqual(payload?.serverURL.absoluteString, "https://meet.example.com")
        XCTAssertEqual(server.requests.count, 1, "a timeout is not retried")
    }

    func testSoftReadsWaitAtMostFiveSeconds() {
        XCTAssertEqual(RxJoinPayloads.softReadTimeout, 5)
        XCTAssertEqual(RxJoinPayloads.configRequest().timeout, 5)
        XCTAssertEqual(RxJoinPayloads.titleRequest(roomName: "room-0001").timeout, 5)
        // The room is an argument of the template, so no error of the title read names it.
        XCTAssertEqual(RxJoinPayloads.titleRequest(roomName: "room-0001").path, "/v1/patient/meeting-rooms/{room}/display-title")
        XCTAssertEqual(RxJoinPayloads.titleRequest(roomName: "room-0001").pathArguments, ["room": "room-0001"])

        let client = RxHttpClient(
            baseURL: testBaseURL,
            configuration: RxHttpClient.defaultConfiguration(),
            sdkVersion: RxScale.sdkVersion,
            clientInfo: FakeClientInfo(),
            logger: nil
        )
        let config = client.build(RxJoinPayloads.configRequest(), method: "GET", tokenHeader: nil, token: nil)
        XCTAssertEqual(config.timeoutInterval, 5, "the request's own timeout")
        XCTAssertEqual(config.url?.path, "/v1/patient/sdk-config")
        let other = client.build(RxRequest(method: "GET", path: "/v1/x"), method: "GET", tokenHeader: nil, token: nil)
        XCTAssertEqual(other.timeoutInterval, 30, "the session's timeout for every other request")
    }

    func testABodyThatDoesNotDecodeIsAServerFailure() throws {
        struct Named: Decodable {
            let name: String
        }
        XCTAssertThrowsError(try RxResponse(status: 200, headers: [:], body: Data("{\"other\":1}".utf8)).decode(Named.self)) { error in
            guard case RxError.server(let status)? = error as? RxError else {
                return XCTFail("expected a server error, got \(error)")
            }
            XCTAssertEqual(status, 200)
        }
        XCTAssertThrowsError(try RxResponse(status: 201, headers: [:], body: Data("<html>".utf8)).decode(Named.self)) { error in
            guard case RxError.server(let status)? = error as? RxError else {
                return XCTFail("expected a server error, got \(error)")
            }
            XCTAssertEqual(status, 201)
        }
        let named = try RxResponse(status: 200, headers: [:], body: Data("{\"name\":\"Jane\",\"extra\":true}".utf8)).decode(Named.self)
        XCTAssertEqual(named.name, "Jane")
    }

    func testDescriptionLeavesOutTheRoomAndTheToken() throws {
        let joinToken = token("{\"sub\":\"meet.example.com\",\"room\":\"room-0001\"}")
        let payload = JoinPayload(
            roomName: "room-0001",
            token: joinToken,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(nowEpochSeconds)),
            serverURL: try XCTUnwrap(URL(string: "https://meet.example.com")),
            displayTitle: "Example Clinic"
        )
        var dumped = ""
        dump(payload, to: &dumped)
        let optional: JoinPayload? = payload
        let texts = [
            payload.description,
            payload.debugDescription,
            String(describing: payload),
            String(reflecting: payload),
            "\(payload)",
            String(describing: [payload]),
            String(describing: optional),
            dumped,
        ]
        let header = String(joinToken.prefix { $0 != "." })
        for text in texts {
            XCTAssertFalse(text.contains(joinToken), text)
            XCTAssertFalse(text.contains(header), "no part of the token either: \(text)")
            // The room name opens the consultation room on the video server, like the token.
            XCTAssertFalse(text.contains("room-0001"), "the room name stays out: \(text)")
            XCTAssertTrue(text.contains("<redacted>"), text)
            XCTAssertTrue(text.contains("Example Clinic"), "the other fields stay readable: \(text)")
        }
        XCTAssertTrue(payload.description.contains("roomName: <redacted>, token: <redacted>"), payload.description)
        XCTAssertTrue(payload.description.contains("serverURL: https://meet.example.com"), payload.description)

        var otherToken = payload
        otherToken.token = "another-token"
        XCTAssertNotEqual(payload, otherToken, "equality still compares the token")
        var otherRoom = payload
        otherRoom.roomName = "room-0002"
        XCTAssertNotEqual(payload, otherRoom, "and the room")
    }
}

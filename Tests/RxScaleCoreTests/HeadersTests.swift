import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class HeadersTests: XCTestCase {
    func testSendsSdkVersionHeaders() async throws {
        XCTAssertNotNil(
            RxScale.sdkVersion.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression),
            "sdkVersion is a semantic version"
        )
        let server = StubServer(replies: [.response(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))])
        server.start()
        defer { server.stop() }
        let info = FakeClientInfo(appId: "com.example.clinic", appVersion: "3.2.1", osVersion: "17.4", languageTag: "de-DE")
        _ = try await testClient(info: info).send(RxRequest(method: "GET", path: "/v1/patient/sdk-config"))

        let request = try XCTUnwrap(server.requests.first)
        let version = RxScale.sdkVersion
        XCTAssertEqual(request.header("X-RxScale-SDK"), "ios/\(version)")
        XCTAssertEqual(request.header("User-Agent"), "RxScaleSDK/\(version) (ios 17.4; com.example.clinic/3.2.1)")
        XCTAssertEqual(request.header("Accept-Language"), "de-DE")
        XCTAssertEqual(request.header("Accept"), "application/json")
        XCTAssertEqual(request.url.path, "/v1/patient/sdk-config")
        XCTAssertEqual(request.url.host, "api.example.com")
    }

    func testReadsTheAppIdAndVersionFromTheBundle() {
        let info = BundleClientInfo(
            info: ["CFBundleIdentifier": "com.example.clinic", "CFBundleShortVersionString": "3.2.1"],
            osVersion: "17.4",
            languageTag: "de-DE"
        )
        XCTAssertEqual(info.appId, "com.example.clinic")
        XCTAssertEqual(info.appVersion, "3.2.1")
        XCTAssertEqual(userAgent(sdkVersion: "0.1.0", info: info), "RxScaleSDK/0.1.0 (ios 17.4; com.example.clinic/3.2.1)")

        let empty = BundleClientInfo(info: nil, osVersion: "17.4", languageTag: "en")
        XCTAssertEqual(empty.appId, "unknown")
        XCTAssertEqual(empty.appVersion, "unknown")

        let system = BundleClientInfo.systemVersion()
        XCTAssertNotNil(system.range(of: "^[0-9]+\\.[0-9]+(\\.[0-9]+)?$", options: .regularExpression), system)
    }

    func testKeepsTheUserAgentAscii() {
        let info = FakeClientInfo(appId: "com.example.app", appVersion: "2.0 \u{03B2}\n", osVersion: "15")
        XCTAssertEqual(userAgent(sdkVersion: "9.8.7", info: info), "RxScaleSDK/9.8.7 (ios 15; com.example.app/2.0 ??)")
        XCTAssertEqual(sdkHeader(sdkVersion: "9.8.7"), "ios/9.8.7")
    }

    func testSdkHeadersWinOverRequestHeaders() async throws {
        let server = StubServer(replies: [.response(status: 204, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        _ = try await testClient().send(RxRequest(method: "GET", path: "/v1/x", headers: ["User-Agent": "other", "X-Extra": "1"]))

        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.header("User-Agent")?.hasPrefix("RxScaleSDK/"), true)
        XCTAssertEqual(request.header("X-Extra"), "1")
    }

    func testSendsQueryParametersEncoded() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        _ = try await testClient().send(RxRequest(method: "GET", path: "v1/slots", query: ["from": "2026-01-01T10:00:00+01:00", "a": "x y", "q": "\u{00E4}"]))

        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.url.path, "/v1/slots")
        XCTAssertEqual(request.url.query, "a=x%20y&from=2026-01-01T10%3A00%3A00%2B01%3A00&q=%C3%A4")
    }
}

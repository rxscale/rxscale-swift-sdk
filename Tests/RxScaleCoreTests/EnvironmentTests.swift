import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class EnvironmentTests: XCTestCase {
    func testProductionIsTheRxScaleApi() {
        XCTAssertEqual(RxEnvironment.production.baseURL.absoluteString, "https://api.rxscale.com")
        XCTAssertEqual(RxScaleConfiguration().environment, .production)
    }

    func testCustomTakesAnHttpUrlWithoutTrailingSlash() {
        XCTAssertEqual(RxEnvironment.custom(URL(string: "http://localhost:8080/")!).baseURL.absoluteString, "http://localhost:8080")
        XCTAssertEqual(
            RxEnvironment.custom(URL(string: "https://api.example.com/base/")!).baseURL.absoluteString,
            "https://api.example.com/base"
        )
    }
}

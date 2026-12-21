import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

/// The one rule of a read failure that may pass, which the chat's and the storefront's reads share.
final class PassingTests: XCTestCase {
    func testTheConnectionATimeoutTooManyRequestsAndTheServersOwnFailurePass() {
        let passing: [RxError] = [
            .network(underlying: URLError(.networkConnectionLost)),
            .timeout,
            .rateLimited(retryAfter: nil),
            .server(status: 500),
            .server(status: 503),
        ]
        for error in passing {
            XCTAssertTrue(error.isPassingRead, "\(error.caseName) passes")
        }
    }

    func testTheAPIsFixedBadRequestPassesAndNoOtherRefusal() {
        XCTAssertTrue(RxError.validation(fields: [:], messages: ["Bad request"]).isPassingRead)
        XCTAssertFalse(RxError.validation(fields: [:], messages: ["Bad request", "Other"]).isPassingRead)
        XCTAssertFalse(RxError.validation(fields: ["field": ["Bad request"]], messages: ["Bad request"]).isPassingRead)
        XCTAssertFalse(RxError.validation(fields: [:], messages: ["Invalid or expired code"]).isPassingRead)
    }

    func testAnAnswerTheSDKCannotReadAndEveryOtherErrorDoNotPass() {
        let ending: [RxError] = [
            .server(status: 200),
            .server(status: 201),
            .notFound,
            .featureUnavailable(feature: "storefront"),
            .unauthorized(code: nil),
            .conflict(message: "taken"),
            .paymentRequired,
            .tokenProvider(underlying: URLError(.cancelled)),
        ]
        for error in ending {
            XCTAssertFalse(error.isPassingRead, "\(error.caseName) does not pass")
        }
    }
}

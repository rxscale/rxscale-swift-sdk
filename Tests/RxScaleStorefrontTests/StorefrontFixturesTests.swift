import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleStorefront

/// The shared storefront fixtures through the real `StorefrontClient`, and the guards no single
/// fixture shows. The named groups below run the fixtures of one rule each, so that a failure names
/// the rule; `testEveryFixtureRuns` runs all of them.
final class StorefrontFixturesTests: XCTestCase {
    func testEveryFixtureRuns() async throws {
        let fixtures = try loadStorefrontFixtures()
        XCTAssertEqual(fixtures.count, 47, "every storefront fixture is in the test resources")
        XCTAssertEqual(Set(fixtures.map { $0.kind }), ["client"], "every storefront fixture is a client fixture")
        for fixture in fixtures {
            await runStorefrontFixture(fixture, file: #filePath, line: #line)
        }
    }

    /// A failing request's URL can end up in an error and in a crash report: the storefront's
    /// requests carry everything in the body or, as an opaque token, in the path.
    func testNoRequestHasAQuery() throws {
        for fixture in try loadStorefrontFixtures() {
            let expected = fixture.value["expected"]?["requests"]?.arrayValue ?? []
            let routes = Array((fixture.value["routes"]?.objectValue ?? [:]).keys) + expected.compactMap { $0["route"]?.stringValue }
            for route in routes {
                XCTAssertFalse(route.contains("?"), "\(fixture.name): a route is a path without a query: \(route)")
            }
            for request in expected {
                XCTAssertNil(request["query"], "\(fixture.name): \(request["route"]?.stringValue ?? "") has no query")
            }
        }
    }

    func testEveryRequestNamesTheStorefrontByItsSlugAndKeyAndNoOtherCredential() throws {
        var checked = 0
        for fixture in try loadStorefrontFixtures() {
            guard let storefront = fixture.value["storefront"], !storefront.isNull else {
                continue
            }
            let slug = storefront["slug"]?.stringValue ?? ""
            let key = storefront["publishableKey"]?.stringValue ?? ""
            for request in fixture.value["expected"]?["requests"]?.arrayValue ?? [] {
                let route = request["route"]?.stringValue ?? ""
                let path = route.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
                let headers = request["headers"]
                XCTAssertTrue(path.hasPrefix("/v1/storefront/\(slug)/"), "\(fixture.name): \(route) is under the storefront's slug")
                XCTAssertEqual(headers?["X-Storefront-Key"], .string(key), "\(fixture.name): \(route) sends the publishable key")
                XCTAssertEqual(headers?["Authorization"], .null, "\(fixture.name): \(route) sends no Authorization")
                XCTAssertEqual(request["bookingToken"], .bool(false), "\(fixture.name): \(route) sends no booking token")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 30, "the guard sees requests")
    }

    func testTheConfiguratorIsReadByTheSlugWithTheKeyAndAModelThatIsNoObjectCannotBeShown() async throws {
        try await runStorefrontFixtures(
            "configurator",
            "configurator-test-payments-and-nothing-optional",
            "configurator-unknown-values-kept-or-read-as-live",
            "configurator-without-a-questionnaire-model",
            "configurator-not-found",
            "configurator-cannot-take-payments",
            "configurator-retried-after-502"
        )
    }

    func testACodeRequestSendsTheCodeMethodAndIsNotRepeated() async throws {
        try await runStorefrontFixtures(
            "request-code",
            "request-code-invalid-address",
            "request-code-rate-limited",
            "request-code-not-repeated"
        )
    }

    func testTheCodeIsConfirmedAsGivenAndEveryRefusalIsOneValidation() async throws {
        try await runStorefrontFixtures(
            "confirm",
            "confirm-answer-without-token",
            "confirm-wrong-code",
            "confirm-expired-code",
            "confirm-code-used-before",
            "confirm-after-five-wrong-codes",
            "confirm-rate-limited",
            "confirm-connection-lost"
        )
    }

    func testTheRequestBodyIsExactlyWhatTheServerTakes() async throws {
        try await runStorefrontFixtures("submit-request", "submit-request-with-medicines")
    }

    func testASubmittedRequestKeepsItsTokenAndAFailedOneKeepsNone() async throws {
        try await runStorefrontFixtures(
            "submit-request",
            "submit-request-keeps-the-newest-token",
            "submit-request-answer-without-tracking-token",
            "submit-request-not-repeated",
            "submit-request-connection-lost",
            "submit-request-verification-not-usable",
            "submit-request-over-the-cart-limit",
            "forget-tracking-token"
        )
    }

    func testTheServersRefusalsOfARequestKeepTheirFields() async throws {
        try await runStorefrontFixtures(
            "submit-request-over-the-cart-limit",
            "submit-request-invalid-address",
            "submit-request-own-address-as-pharmacy",
            "submit-request-too-large",
            "submit-request-cannot-take-payments"
        )
    }

    func testAStatusThisVersionDoesNotKnowIsUnknownAndNoFailure() async throws {
        try await runStorefrontFixtures("status", "status-unknown-state", "status-pharmacy-address-fixed")
    }

    func testASubmissionTimeNoCalendarCanHoldIsAnAnswerTheSDKCannotRead() async throws {
        try await runStorefrontFixtures("status-submitted-at-out-of-range")
    }

    func testStatusReadsAreRetriedAndAnUnknownTokenIsNotFound() async throws {
        try await runStorefrontFixtures("status-not-found", "status-retried-after-503", "status-connection-lost")
    }

    func testThePharmacyAddressChangesWithTheTrackingToken() async throws {
        try await runStorefrontFixtures(
            "set-destination-pharmacy-email",
            "set-destination-pharmacy-email-own-address",
            "set-destination-pharmacy-email-too-late",
            "set-destination-pharmacy-email-not-repeated"
        )
    }

    func testWithoutAStorefrontEveryCallIsFeatureUnavailable() async throws {
        try await runStorefrontFixtures("storefront-not-configured")
    }

    func testASlugKeyOrTokenThatCannotBeSentNamesNoStorefrontAndSendsNothing() async throws {
        try await runStorefrontFixtures(
            "slug-not-a-path-segment",
            "publishable-key-outside-visible-ascii",
            "tracking-token-not-a-path-segment"
        )
    }

    /// The range of a readable submission time, on its own: one second past it is refused, both ways.
    func testTheReadableSubmissionTimesStopWhereTheOtherPlatformsClockStops() {
        func status(_ seconds: Int64) -> StorefrontRequestStatus? {
            StatusWire(status: "signed", submittedAt: seconds, pharmacyEmail: nil, change: nil).model()
        }
        XCTAssertNotNil(status(31_556_889_864_403_199))
        XCTAssertNotNil(status(-31_556_889_864_403_199))
        XCTAssertNil(status(31_556_889_864_403_200), "one second past the last readable time")
        XCTAssertNil(status(-31_556_889_864_403_200))
        XCTAssertNil(status(Int64.min), "the smallest number cannot crash the check")
        XCTAssertEqual(status(1_800_000_000)?.submittedAt, Date(timeIntervalSince1970: 1_800_000_000))
    }

    /// The bodies are written with their keys sorted and numbers as the questionnaire page writes
    /// them, so the same request always sends the same bytes.
    func testTheSameRequestAlwaysSendsTheSameBytes() throws {
        let request = StorefrontRequest(
            verificationToken: verificationToken0001,
            questionnaireAnswers: ["height_cm": .number(172), "takes_medication": .bool(false)],
            pharmacyEmail: "pharmacy@example.org",
            deliveryAddress: StorefrontAddress(
                firstName: "Example",
                lastName: "Patient",
                street: "street-placeholder",
                houseNumber: "1",
                zipCode: "00000",
                city: "city-placeholder",
                country: "DE"
            ),
            lines: [StorefrontLine(medicationText: "Example Medicine", quantity: 2, unit: "g")],
            acceptedTextUids: ["acknowledgment-text-0001"],
            profileFields: ["insurance_company": "Example Insurance"]
        )
        let expected = #"{"accepted_text_uids":["acknowledgment-text-0001"],"delivery_address":{"city":"city-placeholder","country":"DE","first_name":"Example","house_number":"1","last_name":"Patient","street":"street-placeholder","zip_code":"00000"},"lines":[{"medication_text":"Example Medicine","quantity":2,"unit":"g"}],"pharmacy_email":"pharmacy@example.org","profile_fields":{"insurance_company":"Example Insurance"},"questionnaire_answers":{"height_cm":172,"takes_medication":false},"verification_token":"verification-token-0001"}"#
        XCTAssertEqual(String(decoding: request.body(), as: UTF8.self), expected)
        XCTAssertEqual(request.body(), request.body())
    }
}

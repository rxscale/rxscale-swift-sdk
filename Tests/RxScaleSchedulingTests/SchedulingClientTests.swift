import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore
@testable import RxScaleScheduling

final class SchedulingClientTests: XCTestCase {
    func testKeepsOneSchedulingClientPerRxScale() {
        let rx = stubbedRxScale(bookingTokenProvider: { "token" })
        XCTAssertTrue(rx.scheduling === rx.scheduling)
        XCTAssertFalse(stubbedRxScale().scheduling === rx.scheduling)
    }

    func testListsAppointmentTypesAndSearchesSlotsWithoutABookingTokenProvider() async throws {
        XCTAssertNil(stubbedRxScale().bookingAuth, "the RxScale the runner uses here has no booking token")
        let received = try await runSchedulingFixtures("appointment-types-list", "slots-search", bookingTokenProvider: false)
        XCTAssertEqual(received["appointment-types-list"]?.map { $0.route }, ["GET /v1/scheduling/appointment-types"])
        XCTAssertEqual(received["slots-search"]?.map { $0.route }, ["POST /v1/scheduling/slots/search"])
        for request in received.values.flatMap({ $0 }) {
            XCTAssertNil(request.header(bookingHeader), "\(request.route) sends no booking token")
            XCTAssertEqual(request.url.host, "api.example.com")
        }
    }
}

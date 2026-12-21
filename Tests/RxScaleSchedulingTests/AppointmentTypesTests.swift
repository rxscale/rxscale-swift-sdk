import XCTest

final class AppointmentTypesTests: XCTestCase {
    func testListsAppointmentTypesOfAShop() async throws {
        try await runSchedulingFixtures("appointment-types-list")
    }

    func testAnUndecodableBodyIsAServerFailure() async throws {
        try await runSchedulingFixtures("appointment-types-undecodable")
    }
}

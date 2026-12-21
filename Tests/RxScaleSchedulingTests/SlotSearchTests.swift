import XCTest

final class SlotSearchTests: XCTestCase {
    func testSendsTheQueryAndDecodesSlots() async throws {
        try await runSchedulingFixtures("slots-search", "slots-search-optional-fields-omitted")
    }

    func testRejectsAWindowOver31DaysBeforeTheRequest() async throws {
        try await runSchedulingFixtures("slots-search-window-over-31-days", "slots-search-window-of-31-days")
    }

    func testRejectsAWindowThatDoesNotEndAfterItStarts() async throws {
        try await runSchedulingFixtures("slots-search-window-must-end-after-start")
    }

    func testKeepsTheServerFieldErrors() async throws {
        try await runSchedulingFixtures("slots-search-unknown-time-zone")
    }
}

import XCTest

final class HoldTests: XCTestCase {
    func testSendsAnIdempotencyKeyAndTheBookingToken() async throws {
        try await runSchedulingFixtures("hold-created", "hold-without-visit-reason")
    }

    func testAReplayOfTheSameIntentSendsTheSameKeyAndGetsTheSameHold() async throws {
        try await runSchedulingFixtures("hold-replay-reuses-key")
    }

    func testA409IsAConflictAndTheNextHoldUsesANewKey() async throws {
        try await runSchedulingFixtures("hold-409-expired-key-then-new-key")
    }

    func testAnotherIntentUsesANewKey() async throws {
        try await runSchedulingFixtures("hold-new-key-after-success", "hold-other-reason-new-key")
    }
}

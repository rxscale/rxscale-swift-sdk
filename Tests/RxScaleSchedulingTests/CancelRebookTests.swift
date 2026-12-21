import XCTest

final class CancelRebookTests: XCTestCase {
    func testCancelSendsTheReason() async throws {
        try await runSchedulingFixtures("cancel-with-reason", "cancel-without-reason", "cancel-too-close-to-start")
    }

    func testAUidThatIsNoPathSegmentIsNotSent() async throws {
        try await runSchedulingFixtures("cancel-uid-not-a-path-segment")
    }

    func testRebookReturnsTheNewAppointment() async throws {
        try await runSchedulingFixtures("rebook-to-new-time", "rebook-with-new-doctor")
    }

    func testRebookReplaysItsKeyUntilItSucceedsOrConflicts() async throws {
        try await runSchedulingFixtures("rebook-replay-reuses-key", "rebook-409-then-new-key")
    }
}

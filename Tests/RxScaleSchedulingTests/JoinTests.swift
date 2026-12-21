import RxScaleCore
import RxScaleScheduling
import XCTest

final class JoinTests: XCTestCase {
    func testUsesServerUrlFromConfig() async throws {
        try await runSchedulingFixtures("join-uses-server-url-from-config")
    }

    func testRefetchesConfigOnHostMismatch() async throws {
        try await runSchedulingFixtures("join-refetches-config-on-host-mismatch")
    }

    func testUsesTokenHostWhenStillMismatched() async throws {
        try await runSchedulingFixtures("join-uses-token-host-when-still-mismatched")
    }

    func testFallsBackToTokenHostWhenConfigUnreachable() async throws {
        try await runSchedulingFixtures(
            "join-falls-back-to-token-host-when-config-unreachable",
            "join-falls-back-to-token-host-when-config-not-found",
            "join-falls-back-to-token-host-when-config-malformed",
            "join-ignores-config-without-https"
        )
    }

    func testLogsTheMismatchWhenTheSecondReadIsUnreachable() async throws {
        try await runSchedulingFixtures("join-logs-mismatch-when-second-read-unreachable")
    }

    func testAcceptsTheConfiguredHostInAnotherCase() async throws {
        try await runSchedulingFixtures("join-accepts-config-host-in-another-case")
    }

    func testSoftReadsWaitAtMostFiveSeconds() async throws {
        let name = "join-falls-back-when-soft-reads-time-out"
        let received = try await runSchedulingFixtures(name)[name] ?? []
        let timeouts = Dictionary(received.map { ($0.route, $0.timeoutInterval) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(
            timeouts,
            [
                "POST /v1/scheduling/appointments/appointment-0001/join": 30,
                "GET /v1/patient/sdk-config": 5,
                "GET /v1/patient/meeting-rooms/room-0001/display-title": 5,
            ],
            "the configuration and the title each wait 5 s; the join itself keeps the session's 30 s"
        )
    }

    func testAMissingRoomTitleDoesNotFailTheJoin() async throws {
        try await runSchedulingFixtures("join-without-display-title")
    }

    func testATokenWithoutVideoHostIsAServerFailure() async throws {
        try await runSchedulingFixtures("join-token-without-host")
    }

    func testOutsideTheJoinWindowIsAValidationErrorFlaggedAsSuch() async throws {
        try await runSchedulingFixtures("join-outside-window")
        XCTAssertTrue(RxError.validation(fields: [:], messages: ["Appointment is outside the join window"]).isOutsideJoinWindow)
        XCTAssertFalse(RxError.validation(fields: [:], messages: ["Appointment is too close to start time to be cancelled"]).isOutsideJoinWindow)
        XCTAssertFalse(RxError.validation(fields: ["to": ["Appointment is outside the join window"]], messages: []).isOutsideJoinWindow)
        XCTAssertFalse(RxError.conflict(message: "Appointment is outside the join window").isOutsideJoinWindow)
        XCTAssertFalse(RxError.notFound.isOutsideJoinWindow)
    }

    func testCanJoinFrom600SecondsBeforeStartUntil3600SecondsAfterEnd() async throws {
        try await runSchedulingFixtures("join-window")
    }
}

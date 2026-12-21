import XCTest

final class ConfirmTests: XCTestCase {
    func testPaymentRequiredIsAResult() async throws {
        try await runSchedulingFixtures("confirm-payment-required")
    }

    func testDecodesEveryFieldOfTheConfirmResponse() async throws {
        try await runSchedulingFixtures("confirm-confirmed", "confirm-decodes-every-field")
        let fixture = try XCTUnwrap(loadSchedulingFixtures().first { $0.name == "confirm-decodes-every-field" })
        let appointment = try XCTUnwrap(fixture.value["steps"]?.arrayValue?.first?["result"]?["value"]?["appointment"]?.objectValue)
        XCTAssertEqual(
            Set(appointment.keys),
            [
                "uid", "status", "patientProfileUid", "doctorUid", "appointmentTypeUid", "start", "end",
                "estimatedDurationMinutes", "expiresAt", "confirmedAt", "cancelledAt", "cancellationReason",
                "visitReason", "previousAppointmentUid",
            ],
            "the fixture expects every field of Appointment"
        )
        XCTAssertEqual(appointment.filter { $0.value.isNull }.map { $0.key }, [], "and sets every one of them")
    }

    func testATakenSlotIsAConflict() async throws {
        try await runSchedulingFixtures("confirm-slot-taken")
    }

    func testAReplayOfTheSameHoldSendsTheSameKeyAndBooksOnce() async throws {
        try await runSchedulingFixtures("confirm-replay-reuses-key")
    }
}

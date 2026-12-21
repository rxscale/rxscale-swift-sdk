import RxScaleScheduling
import XCTest

final class RedactionTests: XCTestCase {
    private let slot = Slot(
        doctorUid: "doctor-0001",
        doctorName: "Dr. Jane Doe",
        appointmentTypeUid: "appointment-type-0001",
        start: Date(timeIntervalSince1970: 1_800_003_600),
        end: Date(timeIntervalSince1970: 1_800_004_500),
        durationMinutes: 15,
        timeZone: "Europe/Berlin"
    )

    private func appointment(visitReason: String?, cancellationReason: String?) -> Appointment {
        Appointment(
            uid: "appointment-0001",
            status: "cancelled",
            patientProfileUid: "patient-0001",
            doctorUid: "doctor-0001",
            appointmentTypeUid: "appointment-type-0001",
            start: Date(timeIntervalSince1970: 1_800_003_600),
            end: Date(timeIntervalSince1970: 1_800_004_500),
            estimatedDurationMinutes: 15,
            expiresAt: nil,
            confirmedAt: Date(timeIntervalSince1970: 1_800_000_120),
            cancelledAt: Date(timeIntervalSince1970: 1_800_000_500),
            cancellationReason: cancellationReason,
            visitReason: visitReason,
            previousAppointmentUid: nil
        )
    }

    /// Every way a value is commonly turned into text: print, string interpolation, debugPrint,
    /// inside a collection or an optional, and dump.
    private func texts<Value>(of value: Value) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        let optional: Value? = value
        return [
            String(describing: value),
            String(reflecting: value),
            "\(value)",
            String(describing: [value]),
            String(describing: optional),
            dumped,
        ]
    }

    func testHoldLeavesOutTheVisitReason() {
        let hold = Hold(
            uid: "appointment-0001",
            slot: slot,
            expiresAt: Date(timeIntervalSince1970: 1_800_000_900),
            ttlSeconds: 900,
            status: "held",
            visitReason: "Medication review"
        )
        for text in texts(of: hold) {
            XCTAssertFalse(text.contains("Medication review"), text)
            XCTAssertTrue(text.contains("<redacted>"), text)
            XCTAssertTrue(text.contains("appointment-0001") && text.contains("doctor-0001"), "the other fields stay readable: \(text)")
        }
        XCTAssertEqual(hold.description, hold.debugDescription)

        var unset = hold
        unset.visitReason = nil
        XCTAssertTrue(unset.description.contains("visitReason: nil"), unset.description)
        XCTAssertNotEqual(hold, unset, "equality still compares the visit reason")
    }

    func testAppointmentLeavesOutTheVisitAndCancellationReasons() {
        let booked = appointment(visitReason: "Repeat prescription", cancellationReason: "Cannot make it")
        let results: [ConfirmResult] = [.confirmed(booked)]
        for text in texts(of: booked) + texts(of: results) {
            XCTAssertFalse(text.contains("Repeat prescription"), text)
            XCTAssertFalse(text.contains("Cannot make it"), text)
            XCTAssertTrue(text.contains("<redacted>"), text)
            XCTAssertTrue(text.contains("appointment-0001"), "the other fields stay readable: \(text)")
        }
        XCTAssertTrue(booked.description.contains("visitReason: <redacted>"), booked.description)
        XCTAssertTrue(booked.description.contains("cancellationReason: <redacted>"), booked.description)

        let unset = appointment(visitReason: nil, cancellationReason: nil)
        XCTAssertTrue(unset.description.contains("visitReason: nil"), unset.description)
        XCTAssertTrue(unset.description.contains("cancellationReason: nil"), unset.description)
    }
}

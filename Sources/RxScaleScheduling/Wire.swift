import Foundation

// The JSON the scheduling API answers with and the bodies the client sends. Fields the SDK does not
// use are ignored; optional fields that are not set are left out of the bodies.

/// Whole Unix seconds, rounded down, as the API sends and reads times.
func epochSeconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded(.down))
}

func date(epochSeconds: Int64) -> Date {
    Date(timeIntervalSince1970: TimeInterval(epochSeconds))
}

struct AppointmentTypesWire: Decodable {
    let data: [AppointmentTypeWire]
}

struct AppointmentTypeWire: Decodable {
    let uid: String
    let name: String
    let durationMinutes: Int

    enum CodingKeys: String, CodingKey {
        case uid
        case name
        case durationMinutes = "duration_minutes"
    }

    func model() -> AppointmentType {
        AppointmentType(uid: uid, name: name, durationMinutes: durationMinutes)
    }
}

struct SlotsWire: Decodable {
    let slots: [SlotWire]
}

struct SlotWire: Decodable {
    let doctorUid: String
    let doctorName: String?
    let appointmentTypeUid: String
    let startDate: Int64
    let endDate: Int64
    let durationMinutes: Int
    let timezone: String?

    enum CodingKeys: String, CodingKey {
        case doctorUid = "doctor_uid"
        case doctorName = "doctor_name"
        case appointmentTypeUid = "appointment_type_uid"
        case startDate = "start_date"
        case endDate = "end_date"
        case durationMinutes = "duration_minutes"
        case timezone
    }

    func model() -> Slot {
        Slot(
            doctorUid: doctorUid,
            doctorName: doctorName,
            appointmentTypeUid: appointmentTypeUid,
            start: date(epochSeconds: startDate),
            end: date(epochSeconds: endDate),
            durationMinutes: durationMinutes,
            timeZone: timezone
        )
    }
}

struct HoldWire: Decodable {
    let holdUid: String
    let expiresAt: Int64
    let ttlSeconds: Int
    let status: String
    let visitReason: String?

    enum CodingKeys: String, CodingKey {
        case holdUid = "hold_uid"
        case expiresAt = "expires_at"
        case ttlSeconds = "ttl_seconds"
        case status
        case visitReason = "visit_reason"
    }

    func model(slot: Slot) -> Hold {
        Hold(
            uid: holdUid,
            slot: slot,
            expiresAt: date(epochSeconds: expiresAt),
            ttlSeconds: ttlSeconds,
            status: status,
            visitReason: visitReason
        )
    }
}

struct AppointmentWire: Decodable {
    let uid: String
    let status: String
    let patientProfileUid: String?
    let doctorUid: String
    let appointmentTypeUid: String?
    let startDate: Int64
    let endDate: Int64?
    let estimatedDurationMinutes: Int?
    let expiresAt: Int64?
    let confirmedAt: Int64?
    let cancelledAt: Int64?
    let cancellationReason: String?
    let visitReason: String?
    let previousMeetingUid: String?

    enum CodingKeys: String, CodingKey {
        case uid
        case status
        case patientProfileUid = "patient_profile_uid"
        case doctorUid = "doctor_uid"
        case appointmentTypeUid = "appointment_type_uid"
        case startDate = "start_date"
        case endDate = "end_date"
        case estimatedDurationMinutes = "estimated_duration_minutes"
        case expiresAt = "expires_at"
        case confirmedAt = "confirmed_at"
        case cancelledAt = "cancelled_at"
        case cancellationReason = "cancellation_reason"
        case visitReason = "visit_reason"
        case previousMeetingUid = "previous_meeting_uid"
    }

    func model() -> Appointment {
        Appointment(
            uid: uid,
            status: status,
            patientProfileUid: patientProfileUid,
            doctorUid: doctorUid,
            appointmentTypeUid: appointmentTypeUid,
            start: date(epochSeconds: startDate),
            end: endDate.map { date(epochSeconds: $0) },
            estimatedDurationMinutes: estimatedDurationMinutes,
            expiresAt: expiresAt.map { date(epochSeconds: $0) },
            confirmedAt: confirmedAt.map { date(epochSeconds: $0) },
            cancelledAt: cancelledAt.map { date(epochSeconds: $0) },
            cancellationReason: cancellationReason,
            visitReason: visitReason,
            previousAppointmentUid: previousMeetingUid
        )
    }
}

struct RebookWire: Decodable {
    let appointmentUid: String

    enum CodingKeys: String, CodingKey {
        case appointmentUid = "appointment_uid"
    }
}

struct JoinWire: Decodable {
    let roomName: String
    let token: String
    let expiresAt: Int64

    enum CodingKeys: String, CodingKey {
        case roomName = "room_name"
        case token
        case expiresAt = "expires_at"
    }
}

struct SlotSearchBody: Encodable {
    let shopUid: String
    let appointmentTypeUid: String
    let from: Int64
    let to: Int64
    let doctorUid: String?
    let timeZone: String?

    enum CodingKeys: String, CodingKey {
        case shopUid = "shop_uid"
        case appointmentTypeUid = "appointment_type_uid"
        case from
        case to
        case doctorUid = "doctor_uid"
        case timeZone = "timezone"
    }
}

struct HoldBody: Encodable {
    let doctorUid: String
    let appointmentTypeUid: String
    let startDate: Int64
    let visitReason: String?

    enum CodingKeys: String, CodingKey {
        case doctorUid = "doctor_uid"
        case appointmentTypeUid = "appointment_type_uid"
        case startDate = "start_date"
        case visitReason = "visit_reason"
    }
}

struct CancelBody: Encodable {
    let reason: String?
}

struct RebookBody: Encodable {
    let newStartDate: Int64
    let newDoctorUid: String?

    enum CodingKeys: String, CodingKey {
        case newStartDate = "new_start_date"
        case newDoctorUid = "new_doctor_uid"
    }
}

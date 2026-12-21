import Foundation

/// A kind of appointment a shop offers, e.g. a 15-minute video consultation.
public struct AppointmentType: Equatable, Hashable, Sendable {
    public var uid: String
    public var name: String
    public var durationMinutes: Int

    public init(uid: String, name: String, durationMinutes: Int) {
        self.uid = uid
        self.name = name
        self.durationMinutes = durationMinutes
    }
}

/// A slot search: free slots of `appointmentTypeUid` in `shopUid` that start between `from` and
/// `to`. The window may be at most 31 days long.
public struct SlotQuery: Equatable, Hashable, Sendable {
    public var shopUid: String
    public var appointmentTypeUid: String
    public var from: Date
    public var to: Date

    /// Only this doctor's slots; all doctors when `nil`.
    public var doctorUid: String?

    /// The IANA time zone the server describes the slots in, e.g. `Europe/Berlin`; the server's
    /// default when `nil`. It does not change `Slot.start` and `Slot.end`.
    public var timeZone: String?

    public init(
        shopUid: String,
        appointmentTypeUid: String,
        from: Date,
        to: Date,
        doctorUid: String? = nil,
        timeZone: String? = nil
    ) {
        self.shopUid = shopUid
        self.appointmentTypeUid = appointmentTypeUid
        self.from = from
        self.to = to
        self.doctorUid = doctorUid
        self.timeZone = timeZone
    }
}

/// A free slot with one doctor.
public struct Slot: Equatable, Hashable, Sendable {
    public var doctorUid: String

    /// The doctor's display name, when the doctor has one.
    public var doctorName: String?
    public var appointmentTypeUid: String
    public var start: Date
    public var end: Date
    public var durationMinutes: Int

    /// The IANA time zone of the search that found the slot.
    public var timeZone: String?

    public init(
        doctorUid: String,
        doctorName: String?,
        appointmentTypeUid: String,
        start: Date,
        end: Date,
        durationMinutes: Int,
        timeZone: String?
    ) {
        self.doctorUid = doctorUid
        self.doctorName = doctorName
        self.appointmentTypeUid = appointmentTypeUid
        self.start = start
        self.end = end
        self.durationMinutes = durationMinutes
        self.timeZone = timeZone
    }
}

/// A slot reserved for the patient until `expiresAt`. `SchedulingClient.confirm(_:)` turns it into
/// an appointment.
///
/// Its `description`, `debugDescription` and mirror leave out `visitReason`, so printing or logging
/// a hold does not log what the patient wrote.
public struct Hold: Equatable, Hashable, Sendable {
    /// The hold's uid; it becomes the appointment's uid when confirmed.
    public var uid: String
    public var slot: Slot
    public var expiresAt: Date

    /// The seconds left until `expiresAt` when the server answered.
    public var ttlSeconds: Int

    /// `held`.
    public var status: String

    /// The visit reason as the API returned it (trimmed; `nil` when blank).
    public var visitReason: String?

    public init(uid: String, slot: Slot, expiresAt: Date, ttlSeconds: Int, status: String, visitReason: String?) {
        self.uid = uid
        self.slot = slot
        self.expiresAt = expiresAt
        self.ttlSeconds = ttlSeconds
        self.status = status
        self.visitReason = visitReason
    }
}

/// A booked appointment.
///
/// Its `description`, `debugDescription` and mirror leave out `visitReason` and
/// `cancellationReason`, so printing or logging an appointment does not log what the patient wrote.
public struct Appointment: Equatable, Hashable, Sendable {
    public var uid: String

    /// `confirmed` after booking; later also `cancelled`, `completed` or `no_show`.
    public var status: String
    public var patientProfileUid: String?
    public var doctorUid: String
    public var appointmentTypeUid: String?
    public var start: Date

    /// The end; when `nil`, the appointment lasts `estimatedDurationMinutes`.
    public var end: Date?
    public var estimatedDurationMinutes: Int?

    /// When an unconfirmed hold lapses; `nil` once confirmed.
    public var expiresAt: Date?
    public var confirmedAt: Date?
    public var cancelledAt: Date?
    public var cancellationReason: String?
    public var visitReason: String?

    /// The appointment this one was rebooked from.
    public var previousAppointmentUid: String?

    public init(
        uid: String,
        status: String,
        patientProfileUid: String?,
        doctorUid: String,
        appointmentTypeUid: String?,
        start: Date,
        end: Date?,
        estimatedDurationMinutes: Int?,
        expiresAt: Date?,
        confirmedAt: Date?,
        cancelledAt: Date?,
        cancellationReason: String?,
        visitReason: String?,
        previousAppointmentUid: String?
    ) {
        self.uid = uid
        self.status = status
        self.patientProfileUid = patientProfileUid
        self.doctorUid = doctorUid
        self.appointmentTypeUid = appointmentTypeUid
        self.start = start
        self.end = end
        self.estimatedDurationMinutes = estimatedDurationMinutes
        self.expiresAt = expiresAt
        self.confirmedAt = confirmedAt
        self.cancelledAt = cancelledAt
        self.cancellationReason = cancellationReason
        self.visitReason = visitReason
        self.previousAppointmentUid = previousAppointmentUid
    }
}

/// The outcome of `SchedulingClient.confirm(_:)`.
public enum ConfirmResult: Equatable, Hashable, Sendable {
    /// The hold is now this appointment.
    case confirmed(Appointment)

    /// The appointment type has a price, so the hold is confirmed by its payment, not by this call.
    /// This version of the SDK books unpriced appointment types only.
    case paymentRequired
}

extension Hold: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let fields: [String] = [
            "uid: \(quoted(uid))",
            "slot: \(slot)",
            "expiresAt: \(expiresAt)",
            "ttlSeconds: \(ttlSeconds)",
            "status: \(quoted(status))",
            "visitReason: \(redacted(visitReason))",
        ]
        return "Hold(" + fields.joined(separator: ", ") + ")"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "uid": uid,
                "slot": slot,
                "expiresAt": expiresAt,
                "ttlSeconds": ttlSeconds,
                "status": status,
                "visitReason": redactedValue(visitReason),
            ],
            displayStyle: .struct
        )
    }
}

extension Appointment: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let fields: [String] = [
            "uid: \(quoted(uid))",
            "status: \(quoted(status))",
            "patientProfileUid: \(quoted(patientProfileUid))",
            "doctorUid: \(quoted(doctorUid))",
            "appointmentTypeUid: \(quoted(appointmentTypeUid))",
            "start: \(start)",
            "end: \(described(end))",
            "estimatedDurationMinutes: \(described(estimatedDurationMinutes))",
            "expiresAt: \(described(expiresAt))",
            "confirmedAt: \(described(confirmedAt))",
            "cancelledAt: \(described(cancelledAt))",
            "cancellationReason: \(redacted(cancellationReason))",
            "visitReason: \(redacted(visitReason))",
            "previousAppointmentUid: \(quoted(previousAppointmentUid))",
        ]
        return "Appointment(" + fields.joined(separator: ", ") + ")"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "uid": uid,
                "status": status,
                "patientProfileUid": patientProfileUid as Any,
                "doctorUid": doctorUid,
                "appointmentTypeUid": appointmentTypeUid as Any,
                "start": start,
                "end": end as Any,
                "estimatedDurationMinutes": estimatedDurationMinutes as Any,
                "expiresAt": expiresAt as Any,
                "confirmedAt": confirmedAt as Any,
                "cancelledAt": cancelledAt as Any,
                "cancellationReason": redactedValue(cancellationReason),
                "visitReason": redactedValue(visitReason),
                "previousAppointmentUid": previousAppointmentUid as Any,
            ],
            displayStyle: .struct
        )
    }
}

/// `"text"` (quoted), or `nil`.
private func quoted(_ text: String?) -> String {
    guard let text = text else {
        return "nil"
    }
    return String(reflecting: text)
}

/// The value as `print` shows it, or `nil`.
private func described<Value>(_ value: Value?) -> String {
    guard let value = value else {
        return "nil"
    }
    return String(describing: value)
}

/// `<redacted>` for a text the patient wrote, `nil` when there is none.
private func redacted(_ text: String?) -> String {
    text == nil ? "nil" : "<redacted>"
}

/// The mirror child of a text the patient wrote: `"<redacted>"`, or `nil` when there is none.
private func redactedValue(_ text: String?) -> Any {
    if text == nil {
        return Optional<String>.none as Any
    }
    return "<redacted>"
}

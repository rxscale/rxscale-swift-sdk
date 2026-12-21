import Foundation
@_spi(RxScaleInternal) @testable import RxScaleCore
@testable import RxScaleScheduling

// The scheduling fixtures' notation for the SDK's models, both ways: a fixture's arguments as
// models, and the models a call returned as the JSON a fixture's result names.

func jsonDate(_ date: Date?) -> JSONValue {
    guard let date = date else {
        return .null
    }
    return .number(date.timeIntervalSince1970)
}

func jsonString(_ text: String?) -> JSONValue {
    guard let text = text else {
        return .null
    }
    return .string(text)
}

func jsonInt(_ number: Int?) -> JSONValue {
    guard let number = number else {
        return .null
    }
    return .number(Double(number))
}

func dateFrom(_ value: JSONValue?) -> Date? {
    guard let seconds = value?.numberValue else {
        return nil
    }
    return Date(timeIntervalSince1970: seconds)
}

func intFrom(_ value: JSONValue?) -> Int? {
    guard let number = value?.numberValue else {
        return nil
    }
    return Int(number)
}

let epochZero = Date(timeIntervalSince1970: 0)

func slotFrom(_ json: JSONValue?) -> Slot {
    Slot(
        doctorUid: json?["doctorUid"]?.stringValue ?? "",
        doctorName: json?["doctorName"]?.stringValue,
        appointmentTypeUid: json?["appointmentTypeUid"]?.stringValue ?? "",
        start: dateFrom(json?["start"]) ?? epochZero,
        end: dateFrom(json?["end"]) ?? epochZero,
        durationMinutes: intFrom(json?["durationMinutes"]) ?? 0,
        timeZone: json?["timeZone"]?.stringValue
    )
}

func holdFrom(_ json: JSONValue?) -> Hold {
    Hold(
        uid: json?["uid"]?.stringValue ?? "",
        slot: slotFrom(json?["slot"]),
        expiresAt: dateFrom(json?["expiresAt"]) ?? epochZero,
        ttlSeconds: intFrom(json?["ttlSeconds"]) ?? 0,
        status: json?["status"]?.stringValue ?? "",
        visitReason: json?["visitReason"]?.stringValue
    )
}

func queryFrom(_ json: JSONValue?) -> SlotQuery {
    SlotQuery(
        shopUid: json?["shopUid"]?.stringValue ?? "",
        appointmentTypeUid: json?["appointmentTypeUid"]?.stringValue ?? "",
        from: dateFrom(json?["from"]) ?? epochZero,
        to: dateFrom(json?["to"]) ?? epochZero,
        doctorUid: json?["doctorUid"]?.stringValue,
        timeZone: json?["timeZone"]?.stringValue
    )
}

func fixtureJSON(_ appointmentType: AppointmentType) -> JSONValue {
    .object([
        "uid": .string(appointmentType.uid),
        "name": .string(appointmentType.name),
        "durationMinutes": jsonInt(appointmentType.durationMinutes),
    ])
}

func fixtureJSON(_ slot: Slot) -> JSONValue {
    .object([
        "doctorUid": .string(slot.doctorUid),
        "doctorName": jsonString(slot.doctorName),
        "appointmentTypeUid": .string(slot.appointmentTypeUid),
        "start": jsonDate(slot.start),
        "end": jsonDate(slot.end),
        "durationMinutes": jsonInt(slot.durationMinutes),
        "timeZone": jsonString(slot.timeZone),
    ])
}

func fixtureJSON(_ hold: Hold) -> JSONValue {
    .object([
        "uid": .string(hold.uid),
        "slot": fixtureJSON(hold.slot),
        "expiresAt": jsonDate(hold.expiresAt),
        "ttlSeconds": jsonInt(hold.ttlSeconds),
        "status": .string(hold.status),
        "visitReason": jsonString(hold.visitReason),
    ])
}

func fixtureJSON(_ appointment: Appointment) -> JSONValue {
    .object([
        "uid": .string(appointment.uid),
        "status": .string(appointment.status),
        "patientProfileUid": jsonString(appointment.patientProfileUid),
        "doctorUid": .string(appointment.doctorUid),
        "appointmentTypeUid": jsonString(appointment.appointmentTypeUid),
        "start": jsonDate(appointment.start),
        "end": jsonDate(appointment.end),
        "estimatedDurationMinutes": jsonInt(appointment.estimatedDurationMinutes),
        "expiresAt": jsonDate(appointment.expiresAt),
        "confirmedAt": jsonDate(appointment.confirmedAt),
        "cancelledAt": jsonDate(appointment.cancelledAt),
        "cancellationReason": jsonString(appointment.cancellationReason),
        "visitReason": jsonString(appointment.visitReason),
        "previousAppointmentUid": jsonString(appointment.previousAppointmentUid),
    ])
}

func fixtureJSON(_ result: ConfirmResult) -> JSONValue {
    switch result {
    case .confirmed(let appointment):
        return .object(["case": .string("confirmed"), "appointment": fixtureJSON(appointment)])
    case .paymentRequired:
        return .object(["case": .string("paymentRequired")])
    }
}

func fixtureJSON(_ payload: JoinPayload) -> JSONValue {
    .object([
        "roomName": .string(payload.roomName),
        "token": .string(payload.token),
        "expiresAt": jsonDate(payload.expiresAt),
        "serverUrl": .string(payload.serverURL.absoluteString),
        "displayTitle": jsonString(payload.displayTitle),
    ])
}

/// An `RxError` in the fixtures' notation, e.g. `{"case": "server", "status": 502}`.
func fixtureJSON(_ error: RxError) -> JSONValue {
    var object: [String: JSONValue] = ["case": .string(error.caseName)]
    switch error {
    case .network, .timeout, .notFound, .paymentRequired, .tokenProvider:
        break
    case .rateLimited(let retryAfter):
        object["retryAfter"] = retryAfter.map { JSONValue.number($0) } ?? .null
    case .validation(let fields, let messages):
        object["fields"] = JSONValue.object(fields.mapValues { list in JSONValue.array(list.map { JSONValue.string($0) }) })
        object["messages"] = .array(messages.map { JSONValue.string($0) })
    case .conflict(let message):
        object["message"] = .string(message)
    case .server(let status):
        object["status"] = .number(Double(status))
    case .unauthorized(let code):
        object["code"] = code.map { JSONValue.string($0) } ?? .null
    case .featureUnavailable(let feature):
        object["feature"] = .string(feature)
    }
    return .object(object)
}

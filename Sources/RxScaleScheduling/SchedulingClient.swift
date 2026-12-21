import Foundation
@_spi(RxScaleInternal) import RxScaleCore

extension RxScale {
    /// The scheduling client of this `RxScale`: one instance per `RxScale`.
    public var scheduling: SchedulingClient {
        client(SchedulingClient.self) { rx in
            SchedulingClient(http: rx.http, bookingAuth: rx.bookingAuth, joinPayloads: rx.joinPayloads)
        }
    }
}

/// Finds appointment types and free slots, books, cancels and rebooks appointments, and gets what a
/// video call needs to join. Every call throws an `RxError` when it fails, and `CancellationError`
/// when the calling task is cancelled.
///
/// `appointmentTypes(shopUid:)` and `searchSlots(_:)` need no patient. The other calls act for the
/// signed-in patient and need `RxScaleConfiguration.bookingTokenProvider`; without one they stop the
/// app with a precondition failure before sending anything, because that is a configuration
/// mistake.
public final class SchedulingClient: Sendable {
    private static let base = "/v1/scheduling"
    private static let idempotencyKey = "Idempotency-Key"
    private static let maxSlotWindowSeconds: Int64 = 31 * 24 * 60 * 60

    private let http: RxHttpClient
    private let bookingAuth: RxAuth?
    private let joinPayloads: RxJoinPayloads
    private let holdKeys = IntentKeys<HoldIntent>()
    private let confirmKeys = IntentKeys<ConfirmIntent>()
    private let rebookKeys = IntentKeys<RebookIntent>()

    init(http: RxHttpClient, bookingAuth: RxAuth?, joinPayloads: RxJoinPayloads) {
        self.http = http
        self.bookingAuth = bookingAuth
        self.joinPayloads = joinPayloads
    }

    /// The active appointment types of `shopUid`, by name.
    public func appointmentTypes(shopUid: String) async throws -> [AppointmentType] {
        let request = RxRequest(method: "GET", path: Self.base + "/appointment-types", query: ["shop_uid": shopUid])
        return try await http.send(request).decode(AppointmentTypesWire.self).data.map { $0.model() }
    }

    /// The free slots matching `query`. A window longer than 31 days, or one that does not end
    /// after it starts, is refused with `RxError.validation` without a request.
    public func searchSlots(_ query: SlotQuery) async throws -> [Slot] {
        let from = epochSeconds(query.from)
        let to = epochSeconds(query.to)
        // The server's own rules and messages, so the app sees one error whichever side refuses.
        if to <= from {
            throw RxError.validation(fields: ["to": ["Slot search 'to' must be after 'from'."]], messages: [])
        }
        if to - from > Self.maxSlotWindowSeconds {
            throw RxError.validation(fields: ["to": ["Slot search window cannot exceed 31 days."]], messages: [])
        }
        let body = SlotSearchBody(
            shopUid: query.shopUid,
            appointmentTypeUid: query.appointmentTypeUid,
            from: from,
            to: to,
            doctorUid: query.doctorUid,
            timeZone: query.timeZone
        )
        let request = RxRequest(method: "POST", path: Self.base + "/slots/search", body: try jsonBody(body))
        return try await http.send(request).decode(SlotsWire.self).slots.map { $0.model() }
    }

    /// Reserves `slot` for the patient. Calling it again for the same slot and `visitReason` after a
    /// failure repeats the same request, so it cannot reserve the slot twice.
    public func hold(_ slot: Slot, visitReason: String? = nil) async throws -> Hold {
        let auth = requireBookingAuth()
        let start = epochSeconds(slot.start)
        let body = try jsonBody(HoldBody(
            doctorUid: slot.doctorUid,
            appointmentTypeUid: slot.appointmentTypeUid,
            startDate: start,
            visitReason: visitReason
        ))
        let intent = HoldIntent(
            doctorUid: slot.doctorUid,
            appointmentTypeUid: slot.appointmentTypeUid,
            start: start,
            visitReason: visitReason
        )
        let path = Self.base + "/holds"
        let response = try await send(intent, keys: holdKeys) { key in
            RxRequest(method: "POST", path: path, headers: [Self.idempotencyKey: key], body: body, auth: auth)
        }
        return try response.decode(HoldWire.self).model(slot: slot)
    }

    /// Books `hold`. `.paymentRequired` when its appointment type has a price.
    ///
    /// Sends an `Idempotency-Key` and keeps it for every retry of this hold until the server
    /// answers. A lost answer, for example `RxError.network` or `RxError.timeout`, is safe to
    /// repeat: calling `confirm` again returns the appointment the first call booked.
    public func confirm(_ hold: Hold) async throws -> ConfirmResult {
        let auth = requireBookingAuth()
        let uid = try Self.uidArgument(hold.uid)
        let response: RxResponse
        do {
            response = try await send(ConfirmIntent(holdUid: hold.uid), keys: confirmKeys) { key in
                RxRequest(
                    method: "POST",
                    path: Self.base + "/holds/{uid}/confirm",
                    pathArguments: uid,
                    headers: [Self.idempotencyKey: key],
                    auth: auth
                )
            }
        } catch RxError.paymentRequired {
            return .paymentRequired
        }
        return .confirmed(try response.decode(AppointmentWire.self).model())
    }

    /// Cancels the appointment, with an optional `reason` for the practice.
    public func cancel(appointmentUid: String, reason: String? = nil) async throws {
        let auth = requireBookingAuth()
        let uid = try Self.uidArgument(appointmentUid)
        let request = RxRequest(
            method: "POST",
            path: Self.base + "/appointments/{uid}/cancel",
            pathArguments: uid,
            body: try jsonBody(CancelBody(reason: reason)),
            auth: auth
        )
        _ = try await http.send(request)
    }

    /// Moves the appointment to `newStartDate`, with `newDoctorUid` or the same doctor, and returns
    /// the new appointment's uid. The old appointment is cancelled.
    public func rebook(appointmentUid: String, newStartDate: Date, newDoctorUid: String? = nil) async throws -> String {
        let auth = requireBookingAuth()
        let uid = try Self.uidArgument(appointmentUid)
        let path = Self.base + "/appointments/{uid}/rebook"
        let start = epochSeconds(newStartDate)
        let body = try jsonBody(RebookBody(newStartDate: start, newDoctorUid: newDoctorUid))
        let intent = RebookIntent(appointmentUid: appointmentUid, start: start, doctorUid: newDoctorUid)
        let response = try await send(intent, keys: rebookKeys) { key in
            RxRequest(method: "POST", path: path, pathArguments: uid, headers: [Self.idempotencyKey: key], body: body, auth: auth)
        }
        return try response.decode(RebookWire.self).appointmentUid
    }

    /// What the video call of the appointment needs. The server allows it from 10 minutes before
    /// the start until 60 minutes after the end; outside that window this throws an `RxError` whose
    /// `isOutsideJoinWindow` is `true`. A cancelled appointment fails with `RxError.notFound`.
    public func join(appointmentUid: String) async throws -> JoinPayload {
        let auth = requireBookingAuth()
        let uid = try Self.uidArgument(appointmentUid)
        let response = try await http.send(
            RxRequest(method: "POST", path: Self.base + "/appointments/{uid}/join", pathArguments: uid, auth: auth)
        )
        let join = try response.decode(JoinWire.self)
        let payload = try await joinPayloads.resolve(
            roomName: join.roomName,
            token: join.token,
            expiresAt: date(epochSeconds: join.expiresAt)
        )
        // A token that names no video host cannot be joined: the answer is unusable, as if undecodable.
        guard let resolved = payload else {
            throw RxError.server(status: response.status)
        }
        return resolved
    }

    private func requireBookingAuth() -> RxAuth {
        guard let auth = bookingAuth else {
            preconditionFailure("Set RxScaleConfiguration.bookingTokenProvider to book, cancel, rebook or join appointments")
        }
        return auth
    }

    /// Sends the request of `intent` with its key and drops the key once the server answered for it.
    private func send<Intent: Hashable>(
        _ intent: Intent,
        keys: IntentKeys<Intent>,
        request: (String) -> RxRequest
    ) async throws -> RxResponse {
        let key = keys.key(for: intent)
        let built = request(key)
        let response: RxResponse
        do {
            response = try await http.send(built)
        } catch let error as RxError {
            if case .conflict = error {
                keys.finish(intent, key: key)
            }
            throw error
        }
        keys.finish(intent, key: key)
        return response
    }

    /// `uid` as the `{uid}` of a route. A uid that cannot be one path segment names no appointment:
    /// `notFound`, as the server would say.
    private static func uidArgument(_ uid: String) throws -> [String: String] {
        guard isPathSegment(uid) else {
            throw RxError.notFound
        }
        return ["uid": uid]
    }

    private struct ConfirmIntent: Hashable {
        let holdUid: String
    }

    private struct HoldIntent: Hashable {
        let doctorUid: String
        let appointmentTypeUid: String
        let start: Int64
        let visitReason: String?
    }

    private struct RebookIntent: Hashable {
        let appointmentUid: String
        let start: Int64
        let doctorUid: String?
    }
}

private func jsonBody<Body: Encodable>(_ body: Body) throws -> RxRequestBody {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return RxRequestBody(data: try encoder.encode(body), contentType: "application/json")
}

import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore
@testable import RxScaleScheduling

/// Cancelling a call: the task that waits for it ends with `CancellationError`, not an `RxError`,
/// and the call does nothing more once it is cancelled.
///
/// The held answers come from another queue after `release()`, so a call that went on after the
/// cancel could still send, and the server would see it.
final class CancellationTests: XCTestCase {
    private let joinRoute = "POST /v1/scheduling/appointments/appointment-0001/join"
    private let configRoute = "GET /v1/patient/sdk-config"
    private let titleRoute = "GET /v1/patient/meeting-rooms/room-0001/display-title"
    private let holdRoute = "POST /v1/scheduling/holds"

    private let slot = Slot(
        doctorUid: "doctor-0001",
        doctorName: "Dr. Jane Doe",
        appointmentTypeUid: "appointment-type-0001",
        start: Date(timeIntervalSince1970: 1_800_003_600),
        end: Date(timeIntervalSince1970: 1_800_004_500),
        durationMinutes: 15,
        timeZone: "Europe/Berlin"
    )

    private func client() -> SchedulingClient {
        let http = routeClient(logger: nil)
        let bookingToken = testJWT(claims: ["exp": Int(Date().timeIntervalSince1970) + 600])
        let auth = RxAuth.token(headerName: bookingHeader, scheme: nil, tokens: RxTokenCache(provider: { bookingToken }))
        return SchedulingClient(http: http, bookingAuth: auth, joinPayloads: RxJoinPayloads(http: http, logger: nil))
    }

    private func json(_ text: String) -> RouteReply {
        .response(status: 200, headers: ["Content-Type": "application/json"], body: Data(text.utf8))
    }

    private func joinAnswer() -> RouteReply {
        let token = testJWT(claims: ["sub": "meet.example.com", "exp": 1_800_010_800])
        return json("{\"room_name\": \"room-0001\", \"token\": \"\(token)\", \"expires_at\": 1800010800}")
    }

    /// Answers the held requests, then gives a call that went on time to send more.
    private func releaseAndWait(_ server: RouteServer) async throws -> [String] {
        server.release()
        try await Task.sleep(nanoseconds: 300_000_000)
        return server.requests.map { $0.route }
    }

    private func waitForHeld(_ server: RouteServer, _ count: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while server.heldArrivals < count {
            if Date() > deadline {
                return XCTFail("only \(server.heldArrivals) of \(count) held requests arrived")
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func isCancellation<Value>(_ result: Result<Value, Error>) -> Bool {
        if case .failure(let error) = result {
            return error is CancellationError
        }
        return false
    }

    func testAJoinCancelledWhileItWaitsForTheServerRequestsNothingMore() async throws {
        let server = RouteServer(routes: [joinRoute: [joinAnswer()]], held: [joinRoute])
        server.start()
        defer { server.stop() }
        let scheduling = client()
        let join = Task { try await scheduling.join(appointmentUid: "appointment-0001") }
        try await waitForHeld(server, 1)

        join.cancel()
        let result = await join.result

        XCTAssertTrue(isCancellation(result), "a cancelled join throws CancellationError: \(result)")
        let routes = try await releaseAndWait(server)
        XCTAssertEqual(routes, [joinRoute], "the answer after the cancel starts neither the configuration nor the title read")
    }

    func testAJoinCancelledDuringItsTwoReadsStopsThemBoth() async throws {
        let server = RouteServer(
            routes: [
                joinRoute: [joinAnswer()],
                // Another host than the token's: a join that went on would read the configuration again.
                configRoute: [
                    json("{\"video\": {\"provider\": \"jitsi\", \"server_url\": \"https://other.example.com\"}}"),
                    json("{\"video\": {\"provider\": \"jitsi\", \"server_url\": \"https://other.example.com\"}}"),
                ],
                titleRoute: [json("{\"display_title\": \"Example Clinic\"}")],
            ],
            held: [configRoute, titleRoute]
        )
        server.start()
        defer { server.stop() }
        let scheduling = client()
        let join = Task { try await scheduling.join(appointmentUid: "appointment-0001") }
        try await waitForHeld(server, 2)

        join.cancel()
        let result = await join.result

        XCTAssertTrue(isCancellation(result), "a cancelled join throws CancellationError: \(result)")
        let routes = try await releaseAndWait(server)
        XCTAssertEqual(routes.count, 3, "no second configuration read after the cancel: \(routes)")
        XCTAssertEqual(Set(routes), [joinRoute, configRoute, titleRoute])
    }

    func testACancelledHoldKeepsItsIdempotencyKeyForTheNextTry() async throws {
        let holdAnswer = json(
            "{\"hold_uid\": \"appointment-0001\", \"expires_at\": 1800000900, \"ttl_seconds\": 900, "
                + "\"status\": \"held\", \"visit_reason\": \"Medication review\"}"
        )
        let server = RouteServer(routes: [holdRoute: [holdAnswer, holdAnswer]], held: [holdRoute])
        server.start()
        defer { server.stop() }
        let scheduling = client()
        let slot = self.slot
        let first = Task { try await scheduling.hold(slot, visitReason: "Medication review") }
        try await waitForHeld(server, 1)

        first.cancel()
        let result = await first.result
        XCTAssertTrue(isCancellation(result), "a cancelled hold throws CancellationError: \(result)")
        let routes = try await releaseAndWait(server)
        XCTAssertEqual(routes, [holdRoute], "the cancelled hold is not retried")

        let hold = try await scheduling.hold(slot, visitReason: "Medication review")

        XCTAssertEqual(hold.uid, "appointment-0001")
        let keys = server.requests.map { $0.header("Idempotency-Key") }
        XCTAssertEqual(keys.count, 2)
        XCTAssertTrue(keys.allSatisfy { $0.map(isUUIDv4) ?? false }, "each try sends a UUID: \(keys)")
        XCTAssertEqual(keys.first, keys.last, "the try after the cancel sends the cancelled try's key")
    }
}

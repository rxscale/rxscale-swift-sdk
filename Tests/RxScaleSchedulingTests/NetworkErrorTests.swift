import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore
@testable import RxScaleScheduling

/// A failed call's `RxError.network` names the route with its placeholders, never the uid it was
/// called with: an error can end up in a crash report.
final class NetworkErrorTests: XCTestCase {
    private let uid = "appointment-7c1e"

    func testANetworkFailureNamesTheRouteButNotTheUid() async throws {
        let uid = self.uid
        let lost = [RouteReply](repeating: .failure(URLError(.networkConnectionLost)), count: 3)
        let routes = [
            "POST /v1/scheduling/holds/\(uid)/confirm",
            "POST /v1/scheduling/appointments/\(uid)/cancel",
            "POST /v1/scheduling/appointments/\(uid)/rebook",
            "POST /v1/scheduling/appointments/\(uid)/join",
        ]
        let server = RouteServer(routes: Dictionary(uniqueKeysWithValues: routes.map { ($0, lost) }))
        server.start()
        defer { server.stop() }
        let http = routeClient(logger: nil)
        let bookingToken = testJWT(claims: ["exp": Int(Date().timeIntervalSince1970) + 600])
        let auth = RxAuth.token(headerName: bookingHeader, scheme: nil, tokens: RxTokenCache(provider: { bookingToken }))
        let client = SchedulingClient(http: http, bookingAuth: auth, joinPayloads: RxJoinPayloads(http: http, logger: nil))
        let slot = Slot(
            doctorUid: "doctor-0001",
            doctorName: nil,
            appointmentTypeUid: "appointment-type-0001",
            start: Date(timeIntervalSince1970: 1_800_003_600),
            end: Date(timeIntervalSince1970: 1_800_004_500),
            durationMinutes: 15,
            timeZone: nil
        )
        let hold = Hold(uid: uid, slot: slot, expiresAt: Date(timeIntervalSince1970: 1_800_000_900), ttlSeconds: 900, status: "held", visitReason: nil)
        let calls: [(route: String, call: () async throws -> Void)] = [
            ("POST /v1/scheduling/holds/{uid}/confirm", { _ = try await client.confirm(hold) }),
            ("POST /v1/scheduling/appointments/{uid}/cancel", { try await client.cancel(appointmentUid: uid) }),
            ("POST /v1/scheduling/appointments/{uid}/rebook", {
                _ = try await client.rebook(appointmentUid: uid, newStartDate: Date(timeIntervalSince1970: 1_800_090_000))
            }),
            ("POST /v1/scheduling/appointments/{uid}/join", { _ = try await client.join(appointmentUid: uid) }),
        ]
        for (route, call) in calls {
            do {
                try await call()
                XCTFail("\(route): expected RxError.network")
            } catch RxError.network(let underlying) {
                let error = RxError.network(underlying: underlying)
                XCTAssertEqual(error.localizedDescription, "The network request failed: \(route)")
                let texts = [
                    String(describing: error),
                    String(reflecting: error),
                    String(describing: underlying),
                    String(describing: (underlying as NSError).userInfo),
                ]
                for text in texts {
                    XCTAssertFalse(text.contains(uid), "\(route): the uid stays out of the error: \(text)")
                }
            } catch {
                XCTFail("\(route): expected RxError.network, got \(error)")
            }
        }
        let sent = Set(server.requests.map { $0.route })
        XCTAssertEqual(sent, Set(routes), "the uid did go to the server, in the path")
    }
}

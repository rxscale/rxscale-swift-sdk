import XCTest

final class SchedulingFixturesTests: XCTestCase {
    func testEveryFixtureRuns() async throws {
        let fixtures = try loadSchedulingFixtures()
        XCTAssertGreaterThanOrEqual(fixtures.count, 30, "the scheduling fixtures are present")
        XCTAssertEqual(Set(fixtures.map { $0.kind }), ["client", "join-window"], "every fixture has a kind this runner knows")
        for fixture in fixtures {
            await runSchedulingFixture(fixture)
        }
    }

    func testNoRequestHasAQueryParameterThatCouldCarryPatientData() throws {
        // The runner checks that each request sends exactly the query of its fixture. A failing
        // request's URL can end up in an error and in a crash report, so its query may only name
        // what is not about the patient.
        let allowed: Set<String> = ["shop_uid"]
        var keys = Set<String>()
        for fixture in try loadSchedulingFixtures() where fixture.kind == "client" {
            let expected = fixture.value["expected"]?["requests"]?.arrayValue ?? []
            let routes = Array((fixture.value["routes"]?.objectValue ?? [:]).keys)
                + expected.compactMap { $0["route"]?.stringValue }
            for route in routes {
                XCTAssertFalse(route.contains("?"), "\(fixture.name): a route is a path without a query: \(route)")
            }
            for request in expected {
                if let query = request["query"]?.objectValue {
                    keys.formUnion(query.keys)
                }
            }
        }
        XCTAssertEqual(keys.subtracting(allowed), [], "query parameters outside the allowlist")
        XCTAssertTrue(keys.contains("shop_uid"), "the guard sees the one query the client sends")
    }
}

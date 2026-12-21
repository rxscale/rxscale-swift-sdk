import XCTest

final class FixturesTests: XCTestCase {
    func testEveryFixtureHasAKindThatATestRuns() throws {
        // ErrorMappingTests, RetryTests and TokenTests each run one kind; any other kind would run
        // nowhere.
        let kinds: Set<String> = ["error", "retry", "token"]
        let unknown = try loadFixtures("core").filter { !kinds.contains($0.fixture.kind) }
        XCTAssertEqual(unknown.map { "\($0.name): \($0.fixture.kind)" }, [], "fixtures whose kind no test runs")
    }

    func testEveryRetryAndTokenFixturePinsItsBackoff() throws {
        // Without `backoff` a fixture would not notice a wait the SDK must not make, or a missing one.
        let kinds: Set<String> = ["retry", "token"]
        let unpinned = try loadFixtures("core").filter { kinds.contains($0.fixture.kind) && $0.fixture.expected.backoff == nil }
        XCTAssertEqual(unpinned.map { $0.name }, [], "retry and token fixtures without expected.backoff")
    }
}

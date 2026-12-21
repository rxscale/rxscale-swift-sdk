import XCTest
@testable import RxScaleScheduling

final class IntentKeysTests: XCTestCase {
    private func countingKeys() -> IntentKeys<String> {
        var next = 0
        return IntentKeys<String> {
            defer { next += 1 }
            return "key-\(next)"
        }
    }

    func testRemembersTheSixteenNewestIntents() {
        let keys = countingKeys()
        let first = (0..<17).map { keys.key(for: "intent-\($0)") }
        XCTAssertEqual((1..<17).map { keys.key(for: "intent-\($0)") }, Array(first.dropFirst()), "the 16 newest keep their keys")
        XCTAssertNotEqual(keys.key(for: "intent-0"), first[0], "the oldest was forgotten")
    }

    func testFinishingAnOlderKeyKeepsTheCurrentOne() {
        let keys = countingKeys()
        let current = keys.key(for: "intent")
        keys.finish("intent", key: "an-older-key")
        XCTAssertEqual(keys.key(for: "intent"), current)
        keys.finish("intent", key: current)
        XCTAssertNotEqual(keys.key(for: "intent"), current)
    }

    func testMakesLowerCaseUuidV4Keys() {
        let key = IntentKeys<String>().key(for: "intent")
        XCTAssertNotNil(
            key.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression),
            key
        )
    }
}

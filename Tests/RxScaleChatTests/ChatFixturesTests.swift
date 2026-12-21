import Foundation
import XCTest
@testable import RxScaleChat

/// The chat's conformance fixtures, which the Android SDK runs too: every one of them, the rules
/// they share, and the fixtures of each rule by name.
final class ChatFixturesTests: ChatTestCase {
    func testEveryFixtureRuns() async throws {
        let fixtures = try loadChatFixtures()
        XCTAssertEqual(fixtures.count, 44, "the chat fixtures are all here")
        XCTAssertEqual(Set(fixtures.map { $0.kind }), ["client"], "every fixture is a client fixture")
        for fixture in fixtures {
            await runChatFixture(fixture, file: #filePath, line: #line)
        }
    }

    /// A failing request's URL can end up in an error and in a crash report, so its query may only
    /// name what is not about the patient: a sequence number and a page size.
    func testNoRequestHasAQueryParameterThatCouldCarryPatientData() throws {
        let allowed: Set<String> = ["after_sequence", "limit"]
        var keys = Set<String>()
        for fixture in try loadChatFixtures() {
            let expected = fixture.value["expected"]?["requests"]?.arrayValue ?? []
            let routes = Array((fixture.value["routes"]?.objectValue ?? [:]).keys) + expected.compactMap { $0["route"]?.stringValue }
            for route in routes {
                XCTAssertFalse(route.contains("?"), "\(fixture.name): a route is a path without a query: \(route)")
            }
            for request in expected {
                keys.formUnion(request["query"]?.objectKeys ?? [])
            }
        }
        XCTAssertEqual(keys.subtracting(allowed), [], "query parameters outside the allowlist")
        XCTAssertTrue(keys.contains("limit"), "the guard sees the query the client sends")
    }

    func testEveryConversationRouteCarriesTheSessionAndRedeemCarriesNone() throws {
        for fixture in try loadChatFixtures() {
            for request in fixture.value["expected"]?["requests"]?.arrayValue ?? [] {
                let route = request["route"]?.stringValue ?? ""
                let headers = request["headers"]?.objectValue ?? [:]
                XCTAssertNotNil(headers["Authorization"], "\(fixture.name): \(route) checks Authorization")
                let credential = headers["Authorization"]?.stringValue
                if route.hasSuffix("/v1/patient/chat/token/redeem") {
                    XCTAssertNil(credential, "\(fixture.name): \(route) sends no credential")
                } else {
                    XCTAssertTrue(credential?.hasPrefix("Bearer $jwt:") == true, "\(fixture.name): \(route) sends the session as a Bearer token")
                }
            }
        }
    }

    func testOpensWithAnInviteFromTheProvider() async throws {
        try await runChatFixtures("open", "open-reuses-the-session")
    }

    func testARefusedInviteIsFollowedByOneMoreThenUnauthorized() async throws {
        try await runChatFixtures("open-invite-refused-once", "open-invite-refused-twice", "open-invite-for-another-conversation")
    }

    func testASessionWithoutExpiryIsAServerFailure() async throws {
        try await runChatFixtures("open-session-without-expiry", "messages-session-without-expiry")
    }

    func testASessionThatCannotGoIntoAHeaderIsAServerFailure() async throws {
        try await runChatFixtures("open-session-outside-visible-ascii")
    }

    func testTheRedeemIsNotRepeatedAndAFailingProviderIsTokenProvider() async throws {
        try await runChatFixtures("open-redeem-not-retried", "open-token-provider-fails")
    }

    func testASessionAboutToExpireIsReplacedBeforeARequest() async throws {
        try await runChatFixtures("open-expired-session-is-redeemed-again")
    }

    func testAConversationUidThatCannotBeSentIsNotFoundWithoutARequest() async throws {
        try await runChatFixtures("conversation-uid-not-a-path-segment")
    }

    func testMessagesStartWithTheLatestWindow() async throws {
        try await runChatFixtures("messages-latest-window", "messages-empty", "messages-text-not-available")
    }

    /// The second read follows 4 s after the first, on the real clock.
    func testTheAPIsOwnFailureOnAReadPassesAndARefusedQueryEndsTheRead() async throws {
        try await runChatFixtures("messages-api-failure-is-read-again", "messages-refused-query-ends-the-read")
    }

    func testAnUnknownSenderIsSomeoneOtherAndAnUnknownMessageTypeHasNoText() async throws {
        try await runChatFixtures("messages-unknown-sender", "messages-unknown-message-type")
    }

    func testTheFeatureGateIsFeatureUnavailableAndAnUnknownConversationNotFound() async throws {
        try await runChatFixtures("messages-feature-unavailable", "send-feature-unavailable", "typing-status-feature-unavailable", "messages-not-found")
    }

    func testARefusedSessionIsRenewedOnceAndOnlyForTheAPIsCode() async throws {
        try await runChatFixtures(
            "messages-session-refused-redeems-again",
            "messages-session-refused-twice",
            "messages-refused-without-the-session-code"
        )
    }

    func testSendsTheTrimmedTextWithAClientMessageUuid() async throws {
        try await runChatFixtures("send", "send-trims-the-text", "send-keeps-what-is-not-white-space", "send-two-messages-two-uuids")
    }

    func testABlankTextIsRefusedWithoutARequest() async throws {
        try await runChatFixtures("send-blank-text-refused")
    }

    func testARepeatedSendReusesTheUuidAndTheAnswerWithTheMessageIsSuccess() async throws {
        try await runChatFixtures("send-repeated-after-disconnect-with-the-same-uuid", "send-retry-reuses-the-uuid")
    }

    func testAnAnswerForAnotherMessageAndTheAPIsOwnFailureFailTheSend() async throws {
        try await runChatFixtures("send-answer-for-another-message", "send-api-failure-fails-the-send")
    }

    func testTheReadMarkerNeverMovesBackwards() async throws {
        try await runChatFixtures(
            "mark-read",
            "mark-read-never-moves-backwards",
            "mark-read-failure-does-not-move-the-marker",
            "mark-read-before-the-first-message"
        )
    }

    func testTypingIsThrottledUnlessItFailed() async throws {
        try await runChatFixtures("typing", "typing-throttled", "typing-failure-is-not-throttled")
    }

    func testTypingStatusReadsTheDoctorsState() async throws {
        try await runChatFixtures("typing-status", "typing-status-not-typing")
    }
}

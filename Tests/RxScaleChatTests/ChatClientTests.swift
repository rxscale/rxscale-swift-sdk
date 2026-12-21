import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// What one reader of `messages(_:)` saw: every list, and the error the stream ended with.
final class MessageReader: @unchecked Sendable {
    let lists = Recorded<[ChatMessage]>()
    let ending = Shared<Error?>(nil)
    let ended = Shared(false)
    private var task: Task<Void, Never>?

    init(_ stream: AsyncThrowingStream<[ChatMessage], Error>) {
        task = Task.detached { [lists, ending, ended] in
            do {
                for try await list in stream {
                    lists.append(list)
                }
            } catch {
                ending.value = error
            }
            ended.value = true
        }
    }

    var last: [ChatMessage]? {
        lists.values.last
    }

    func stop() {
        task?.cancel()
    }
}

/// `ChatClient` against a scripted server, in real time with short intervals.
final class ChatClientTests: ChatTestCase {
    private var server: ChatServer!

    override func setUp() {
        super.setUp()
        server = ChatServer()
        server.start()
        server.messages([message(1), message(2, .patient)])
        server.answer(typingRoute, .json("{\"ok\":true}"))
        server.answer(typingStatusRoute, .json("{\"typing\":false,\"poll_interval_ms\":5000}"))
        server.answer(readRoute, .json("{\"ok\":true}"))
    }

    override func tearDown() {
        server.stop()
        super.tearDown()
    }

    private func windowReads() -> Int {
        server.count(messagesRoute) { $0 == "limit=100" }
    }

    private func afterReads() -> Int {
        server.count(messagesRoute) { $0?.hasPrefix("after_sequence=") == true }
    }

    @MainActor
    func testTheReadsAfterTheWindowAskForWhatCameAfterTheNewestMessage() async {
        let client = stubbedChat(server)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("a read after the window") { self.afterReads() > 0 }
        let after = server.requests.first { $0.rawQuery?.hasPrefix("after_sequence=") == true }
        XCTAssertEqual(after?.query, ["after_sequence": "2", "limit": "100"])
        XCTAssertEqual(after?.header("Authorization"), "Bearer " + sessionToken)
    }

    @MainActor
    func testReadingStartsOnlyWhenTheStreamIsRead() async {
        let client = stubbedChat(server)
        let stream = client.messages(chatConversation)
        await letOthersRun()
        XCTAssertEqual(server.requests.count, 0, "nothing before the first read")
        let reader = MessageReader(stream)
        defer { reader.stop() }
        await eventually("the first list") { reader.last != nil }
    }

    @MainActor
    func testStreamsShareOneSyncWhichStopsWithTheLastOne() async {
        let client = stubbedChat(server)
        let first = MessageReader(client.messages(chatConversation))
        await eventually("the first read") { self.windowReads() == 1 && first.last != nil }
        // A second reader joins the reads that run: it does not start reads of its own.
        let second = MessageReader(client.messages(chatConversation))
        await eventually("several reads") { self.afterReads() >= 3 && second.last != nil }
        XCTAssertEqual(windowReads(), 1, "one window for both readers")

        first.stop()
        let reads = afterReads()
        await eventually("reads go on for the second reader") { self.afterReads() > reads + 1 }

        second.stop()
        await letOthersRun()
        let stopped = server.requests.count
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(server.requests.count, stopped, "no read after the last reader stopped")
    }

    @MainActor
    func testANewStreamStartsWithTheMessagesInMemory() async throws {
        let client = stubbedChat(server)
        let first = try await firstValue(client.messages(chatConversation))
        server.messages([], delay: 3)
        let again = try await firstValue(client.messages(chatConversation), within: 1)
        XCTAssertEqual(again, first)
        XCTAssertEqual(again, [message(1), message(2, .patient)])
    }

    @MainActor
    func testASentMessageIsInTheListAtOnceAndThenTakesItsPlace() async throws {
        let client = stubbedChat(server)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window") { reader.last != nil }
        server.accepts(3, delay: 0.3)

        let sending = Task { try await client.send(chatConversation, text: "  Thank you.  ") }
        await eventually("the message being sent") { reader.last?.last?.delivery == .sending }
        let shown = try XCTUnwrap(reader.last?.last)
        XCTAssertEqual(shown.body, "Thank you.")
        XCTAssertNil(shown.uid)
        XCTAssertNil(shown.sequenceNumber)

        let accepted = try await sending.value
        await eventually("the accepted message") { reader.last?.last?.delivery == .sent && reader.last?.count == 3 }
        XCTAssertEqual(reader.last?.last, accepted)
        XCTAssertEqual(accepted.sequenceNumber, 3)
        XCTAssertEqual(accepted.clientMessageUuid, shown.clientMessageUuid)
    }

    @MainActor
    func testAFailedSendStaysInTheListAsFailedUntilRetrySendsIt() async throws {
        let client = stubbedChat(server)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window") { reader.last != nil }
        server.answer(sendRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))

        do {
            _ = try await client.send(chatConversation, text: "Thank you.")
            XCTFail("the send should fail")
        } catch RxError.featureUnavailable {
        }
        await eventually("the failed message") { reader.last?.last?.delivery == .failed }
        let failed = try XCTUnwrap(reader.last?.last)
        await letOthersRun(seconds: 0.3)
        XCTAssertEqual(server.count(sendRoute), 1, "the SDK does not send it again by itself")

        server.accepts(3)
        let accepted = try await client.retry(chatConversation, message: failed)
        XCTAssertEqual(accepted.clientMessageUuid, failed.clientMessageUuid)
        await eventually("the accepted message") { reader.last?.last?.delivery == .sent }
        XCTAssertEqual(reader.last?.map { $0.sequenceNumber }, [1, 2, 3])
        let sends = server.requests.filter { $0.route == sendRoute }
        let uuid = try XCTUnwrap(failed.clientMessageUuid)
        XCTAssertEqual(
            sends.map { $0.json as? [String: String] },
            [["client_message_uuid": uuid, "body": "Thank you."], ["client_message_uuid": uuid, "body": "Thank you."]],
            "the retry sends the same message"
        )
        // The keys are sorted, so the same body is the same bytes every time.
        XCTAssertEqual(
            sends.map { String(decoding: $0.body, as: UTF8.self) },
            ["{\"body\":\"Thank you.\",\"client_message_uuid\":\"\(uuid)\"}", "{\"body\":\"Thank you.\",\"client_message_uuid\":\"\(uuid)\"}"]
        )
    }

    @MainActor
    func testOnlyAFailedMessageCanBeSentAgain() async throws {
        let client = stubbedChat(server)
        server.accepts(3)
        let accepted = try await client.send(chatConversation, text: "Thank you.")
        do {
            _ = try await client.retry(chatConversation, message: accepted)
            XCTFail("an accepted message cannot be sent again")
        } catch RxError.validation(let fields, let messages) {
            XCTAssertEqual(fields, [:])
            XCTAssertEqual(messages, ["Only a message of this conversation whose send failed can be sent again"])
        }
        XCTAssertEqual(server.count(sendRoute), 1)
    }

    @MainActor
    func testAReadThatBroughtTheSentMessageFirstLeavesItOnce() async throws {
        let client = stubbedChat(server)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window") { reader.last != nil }
        // The API took the message, a read brings it, and only then the send's answer arrives.
        server.accepts(3, delay: 0.6)
        server.answer(messagesRoute) { request in
            let brought = request.query["after_sequence"] == "2" ? [message(3, .patient, body: "Thank you.")] : []
            return .json(serverJSON(brought))
        }
        let accepted = try await client.send(chatConversation, text: "Thank you.")
        await eventually("the accepted message") { reader.last?.allSatisfy { $0.delivery == .sent } == true && reader.last?.count == 3 }
        XCTAssertEqual(reader.last?.map { $0.sequenceNumber }, [1, 2, 3])
        XCTAssertEqual(reader.last?.last?.clientMessageUuid, accepted.clientMessageUuid, "the device's id stays on its message")
    }

    @MainActor
    func testASentMessageKeepsItsIdWhenTheNextReadBringsItAgain() async throws {
        let client = stubbedChat(server)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window") { reader.last != nil }
        // The send's answer comes first; the next read brings the message again, without the device's id.
        let accepted = Shared(false)
        server.answer(messagesRoute) { request in
            let brought = accepted.value && request.query["after_sequence"] == "2" ? [message(3, .patient, body: "Thank you.")] : []
            return .json(serverJSON(brought))
        }
        server.accepts(3)
        let sent = try await client.send(chatConversation, text: "Thank you.")
        accepted.value = true
        await eventually("the read after the one that brought it again") {
            self.server.count(messagesRoute) { $0?.hasPrefix("after_sequence=3") == true } >= 1
        }
        XCTAssertEqual(reader.last?.map { $0.sequenceNumber }, [1, 2, 3])
        XCTAssertEqual(reader.last?.last?.clientMessageUuid, sent.clientMessageUuid, "the device's id stays on its message")
    }

    @MainActor
    func testASendThatIsCancelledEndsAsFailedAndCanBeSentAgain() async throws {
        let client = stubbedChat(server)
        server.accepts(3, delay: 2)
        let sending = Task.detached { try await client.send(chatConversation, text: "Thank you.") }
        await eventually("the send under way") { self.server.count(sendRoute) == 1 }
        sending.cancel()
        _ = try? await sending.value
        let failed = try XCTUnwrap(client.pendingMessages(chatConversation).first)
        XCTAssertEqual(client.pendingMessages(chatConversation).count, 1)
        XCTAssertEqual(failed.delivery, .failed, "never left as sending")
        server.accepts(3)
        let retried = try await client.retry(chatConversation, message: failed)
        XCTAssertEqual(retried.delivery, .sent)
        XCTAssertEqual(client.pendingMessages(chatConversation), [])
    }

    @MainActor
    func testAConsumerThatComesAfterAFailureStartsOverWhileAnotherStillWatchesTheFailure() async throws {
        let client = stubbedChat(server)
        server.answer(messagesRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))
        let snapshots = Recorded<ChatSnapshot>()
        let stream = client.snapshots(chatConversation)
        let screen = Task.detached {
            for await snapshot in stream {
                snapshots.append(snapshot)
            }
        }
        defer { screen.cancel() }
        await eventually("the failure") { snapshots.values.last?.failure != nil }
        server.messages([message(1)])
        let first = try await firstValue(client.messages(chatConversation))
        XCTAssertEqual(first, [message(1)])
    }

    @MainActor
    func testAResyncTurnsADeletedMessageIntoItsPlaceholder() async {
        let client = stubbedChat(server, timings: ChatTimings(poll: .milliseconds(100), resync: .milliseconds(300), typingThrottle: .seconds(4), maxBackoff: .seconds(60)))
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window") { reader.last != nil }
        server.messages([message(1, deleted: true), message(2, .patient)])
        await eventually("the placeholder") { reader.last?.first?.isDeleted == true }
        XCTAssertEqual(reader.last?.first?.body, "")
        XCTAssertEqual(reader.last?.count, 2)
    }

    @MainActor
    func testAFailureEndsTheStreamAndTheNextStreamStartsOver() async throws {
        let client = stubbedChat(server)
        server.answer(messagesRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))
        do {
            _ = try await firstValue(client.messages(chatConversation))
            XCTFail("the feature gate ends the stream")
        } catch RxError.featureUnavailable(let feature) {
            XCTAssertEqual(feature, "chat")
        }
        server.messages([message(1)])
        let again = try await firstValue(client.messages(chatConversation))
        XCTAssertEqual(again, [message(1)])
    }

    @MainActor
    func testNothingIsReadInTheBackground() async {
        let foreground = ChatForeground(isForeground: false)
        let client = stubbedChat(server, foreground: foreground)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        let typing = Task.detached {
            for try await _ in client.typingStatus(chatConversation) {}
        }
        defer { typing.cancel() }
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(server.count(messagesRoute), 0)
        XCTAssertEqual(server.count(typingStatusRoute), 0)
        foreground.set(true)
        await eventually("reads in the foreground") { self.server.count(messagesRoute) > 0 && self.server.count(typingStatusRoute) > 0 }
    }

    @MainActor
    func testCallsAtTheSameTimeShareOneInvite() async throws {
        let invites = InviteProvider()
        server.answer(redeemRoute, .json("{\"session_token\":\"\(sessionToken)\",\"conversation_uid\":\"\(chatConversation)\"}"), delay: 0.3)
        let client = stubbedChat(server, invites: invites)
        async let first = client.open(chatConversation)
        async let second = client.open(chatConversation)
        async let third: Void = client.typing(chatConversation)
        _ = try await (first, second, third)
        XCTAssertEqual(invites.count, 1)
        XCTAssertEqual(server.count(redeemRoute), 1)
    }

    @MainActor
    func testTheTextIsCountedInUnicodeScalarsAfterTrimming() async throws {
        let client = stubbedChat(server)
        server.accepts(3)
        // 8192 emoji are 8192 code points: 16384 UTF-16 units, 8192 characters.
        let longest = String(repeating: "\u{1F600}", count: maxMessageLength)
        let sent = try await client.send(chatConversation, text: "  " + longest + "\n")
        XCTAssertEqual(sent.body, longest)
        // An emoji with a skin tone is one character and two code points.
        let toned = String(repeating: "\u{1F44D}\u{1F3FD}", count: maxMessageLength / 2 + 1)
        XCTAssertEqual(toned.count, maxMessageLength / 2 + 1, "fewer characters than the limit")
        do {
            _ = try await client.send(chatConversation, text: toned)
            XCTFail("more code points than the API takes")
        } catch RxError.validation(let fields, _) {
            XCTAssertEqual(fields, ["body": ["Length must be between 1 and 8192."]])
        }
        XCTAssertEqual(server.count(sendRoute), 1, "the long text was not sent")
    }

    /// The clock the chat makes from a system clock reads and waits on that one clock, so the app's
    /// clock, whose source is `ContinuousClock`, also sleeps on it.
    @MainActor
    func testAClockMadeFromASystemClockReadsAndWaitsOnThatClock() async throws {
        let manual = ManualClock()
        let counted = ChatClock.counting(on: SteppedClock(manual))
        XCTAssertEqual(counted.source, ObjectIdentifier(SteppedClock.self))
        manual.advance(by: .seconds(5))
        XCTAssertEqual(counted.now(), Duration.seconds(5), "the time on that clock since the chat's clock was made")
        let slept = Task {
            try await counted.sleep(Duration.seconds(10))
        }
        await eventually("the wait") { manual.sleeping == 1 }
        XCTAssertEqual(manual.nextDeadline, Duration.seconds(15), "a wait on that clock")
        manual.set(to: .seconds(15))
        try await slept.value
        XCTAssertNil(ChatClock(now: { .zero }, sleep: { _ in }).source, "a clock made of closures counts on no system clock")
    }

    func testTheAppsClientIsOneInstanceOnTheSleepCountingClock() {
        let rx = stubbedRxScale(ChatServer(), provider: { _ in "invite-0001" })
        XCTAssertTrue(rx.chat === rx.chat, "one client per RxScale")
        let continuous = ObjectIdentifier(ContinuousClock.self)
        XCTAssertEqual(rx.chat.clock.source, continuous)
        XCTAssertEqual(ChatClock.continuous.source, continuous)
        XCTAssertNotEqual(ChatClock.counting(on: SuspendingClock()).source, continuous, "the check tells the clocks apart")
        XCTAssertTrue(rx.chat.foreground === ChatForeground.shared, "the app's own foreground")
        XCTAssertEqual(rx.chat.timings, ChatTimings(poll: .seconds(4), resync: .seconds(15), typingThrottle: .seconds(4), maxBackoff: .seconds(60)))
    }

    /// The reads count on the client's clock: after more than 15 s away (a lock that put the device
    /// to sleep counts in full), the first read on return is the latest window.
    @MainActor
    func testAfterALongTimeAwayTheFirstReadOnReturnIsTheLatestWindow() async {
        let clock = ManualClock()
        let foreground = ChatForeground(isForeground: true)
        let client = stubbedChat(server, timings: ChatTimings(), foreground: foreground, clock: clock.clock)
        let reader = MessageReader(client.messages(chatConversation))
        defer { reader.stop() }
        await eventually("the window, and the wait for the next read") { reader.last != nil && clock.sleeping == 1 }
        foreground.set(false)
        await eventually("the reads wait for the foreground") { clock.sleeping == 0 }
        clock.advance(by: .seconds(16))
        let before = windowReads()
        foreground.set(true)
        await eventually("the read on return") { self.windowReads() > before }
        XCTAssertEqual(afterReads(), 0, "the window, not what came after")
    }

    @MainActor
    func testTheTypingThrottleCountsOnTheClientsClock() async throws {
        let clock = ManualClock()
        let client = stubbedChat(server, timings: ChatTimings(), clock: clock.clock)
        try await client.typing(chatConversation)
        clock.advance(by: .milliseconds(3_999))
        try await client.typing(chatConversation)
        XCTAssertEqual(server.count(typingRoute), 1, "throttled")
        clock.advance(by: .milliseconds(1))
        try await client.typing(chatConversation)
        XCTAssertEqual(server.count(typingRoute), 2, "4 s after the last one")
    }

    @MainActor
    func testAFailureTheReadsDoNotExpectEndsThemAsAnAnswerTheSDKCannotUse() async {
        let events = Recorded<RxLogEvent>()
        let logger = RxLogger { event in events.append(event) }
        let client = stubbedChat(server, logger: logger)
        // One message with a sequence number a read cannot hold, as an answer the SDK cannot read.
        server.answer(messagesRoute, .json("[{\"uid\":\"message-0001\",\"sequence_number\":1e40,\"sender_type\":\"DOCTOR\",\"is_deleted\":false,\"created_at\":1800000060,\"body\":\"Good morning.\"}]"))
        do {
            _ = try await firstValue(client.messages(chatConversation))
            XCTFail("an answer the SDK cannot read ends the stream")
        } catch RxError.server(let status) {
            XCTAssertEqual(status, 200)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(events.values.map { $0.name }.filter { $0 == "chat_sync_failed" }, [], "an answer it cannot read, not a failure it did not expect")
    }
}

/// A message's text forms leave out its text.
final class ChatMessageRedactionTests: ChatTestCase {
    private func texts<Value>(of value: Value) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        let optional: Value? = value
        return [
            String(describing: value),
            String(reflecting: value),
            "\(value)",
            String(describing: [value]),
            String(describing: optional),
            dumped,
        ]
    }

    func testAMessagesTextStaysOutOfItsTextForms() {
        let written = message(1, body: "My blood pressure is high")
        for text in texts(of: written) {
            XCTAssertFalse(text.contains("blood pressure"), text)
            XCTAssertTrue(text.contains("<redacted>"), text)
            XCTAssertTrue(text.contains("message-0001"), "the other fields stay readable: \(text)")
        }
        XCTAssertEqual(written.description, written.debugDescription)
        XCTAssertTrue(message(2, deleted: true).description.contains("body: \"\""), "an empty body shows as empty")
        XCTAssertNotEqual(written, message(1, body: "Another text"), "equality still compares the text")
    }
}

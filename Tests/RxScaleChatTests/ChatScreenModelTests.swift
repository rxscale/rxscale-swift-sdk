import Combine
import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// The name of a chat event, as the demo apps name them; `failed_<case>` for a failure.
func chatEventName(_ event: RxChatEvent) -> String {
    switch event {
    case .opened:
        return "opened"
    case .messageSent:
        return "message_sent"
    case .sendFailed(let error):
        return "send_failed_" + errorCase(error)
    case .failed(let error):
        return "failed_" + errorCase(error)
    }
}

/// What one chat screen did: its events, what VoiceOver heard, and every state it showed.
@MainActor
final class ScreenRecord {
    var events: [String] = []
    var failures: [RxError] = []
    var announcements: [String] = []
    var phases: [ChatPhase] = []

    /// How many snapshots showed the conversation with "Connection problem. Trying again…".
    var notices = 0
    var keep: AnyCancellable?

    /// The states it showed since `index`, in order.
    func phases(since index: Int) -> [ChatPhase] {
        Array(phases.dropFirst(index))
    }
}

/// The chat screen's state machine against a scripted server, in real time with short intervals,
/// or, for the screen's own tries, on a clock the test moves:
/// which state shows, which events reach the app and how often, what VoiceOver hears, and what the
/// screen asks of the client. The view itself only draws this state.
final class ChatScreenModelTests: ChatTestCase {
    private var server: ChatServer!

    override func setUp() {
        super.setUp()
        server = ChatServer()
        server.start()
        server.messages([message(1, body: "Good morning."), message(2, .patient, body: "Much better, thank you.")])
        server.answer(typingRoute, .json("{\"ok\":true}"))
        server.answer(typingStatusRoute, .json("{\"typing\":false,\"poll_interval_ms\":5000}"))
        server.answer(readRoute, .json("{\"ok\":true}"))
    }

    override func tearDown() {
        server.stop()
        super.tearDown()
    }

    /// A shown screen for `client`, in English, in Berlin, with times written as in the US.
    @MainActor
    private func show(
        _ client: ChatClient,
        _ record: ScreenRecord,
        times: @escaping () -> ChatTimes = { ChatTimes(locale: Locale(identifier: "en_US"), timeZone: berlin) },
        localeChanges: NotificationCenter = NotificationCenter()
    ) throws -> ChatScreenModel {
        let model = ChatScreenModel(
            conversationUid: chatConversation,
            client: client,
            announce: { text in record.announcements.append(text) },
            bundle: try chatLanguage("en"),
            times: times,
            localeChanges: localeChanges,
            onEvent: { event in
                record.events.append(chatEventName(event))
                if case .failed(let error) = event {
                    record.failures.append(error)
                }
            }
        )
        record.keep = model.$snapshot.sink { snapshot in
            let state = chatScreenState(snapshot, doctorTyping: false)
            record.phases.append(state.phase)
            if state.reconnecting {
                record.notices += 1
            }
        }
        model.appeared()
        return model
    }

    @MainActor
    func testItLoadsAndThenShowsTheConversationAndReportsOpenedOnce() async throws {
        server.messages([message(1, body: "Good morning.")], delay: 0.3)
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        XCTAssertEqual(model.state.phase, .loading)
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertEqual(model.state.messages.map { $0.body }, ["Good morning."])
        XCTAssertEqual(model.rows.map { $0.key }, ["day 2027-01-15", "uid message-0001"])
        await letOthersRun()
        XCTAssertEqual(record.events, ["opened"])
        model.disappeared()
    }

    @MainActor
    func testAConversationWithoutMessagesSaysSo() async throws {
        server.messages([])
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the empty conversation") { model.state.phase == .empty }
        XCTAssertEqual(record.events, ["opened"])
        model.disappeared()
    }

    private func readSequences() -> [Int] {
        server.requests.filter { $0.route == readRoute }.compactMap { $0.json?["up_to_sequence"] as? Int }
    }

    /// The messages the screen shows, as the list reports them.
    @MainActor
    private func showOnScreen(_ model: ChatScreenModel, _ sequences: Int...) {
        for sequence in sequences {
            model.setMessageOnScreen(sequence, true)
        }
    }

    @MainActor
    func testReadingMarksTheNewestMessageTheScreenShows() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        showOnScreen(model, 1, 2)
        await eventually("the read marker") { self.server.count(readRoute) == 1 }
        XCTAssertEqual(server.requests.first { $0.route == readRoute }?.json?["up_to_sequence"] as? Int, 2)
        server.messages([message(1), message(2, .patient), message(3)])
        await eventually("the new message") { model.state.messages.count == 3 }
        model.setMessageOnScreen(3, true)
        await eventually("the next read marker") { self.server.count(readRoute) == 2 }
        XCTAssertEqual(server.requests.last { $0.route == readRoute }?.json?["up_to_sequence"] as? Int, 3)
        model.disappeared()
    }

    @MainActor
    func testAMessageBelowTheFoldIsNotMarkedRead() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        showOnScreen(model, 1, 2)
        await eventually("the read marker") { self.readSequences() == [2] }
        // The list does not show its newest message: the patient scrolled up. A row for the new
        // message can still be composed.
        model.listShowsNewest = false
        server.messages([message(1), message(2, .patient), message(3)])
        await eventually("the new message") { model.state.messages.count == 3 }
        model.setMessageOnScreen(3, true)
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(readSequences(), [2])
        model.listShowsNewest = true
        await eventually("the read marker moves") { self.readSequences() == [2, 3] }
        model.disappeared()
    }

    @MainActor
    func testAScreenThatIsNotShowingDoesNotMarkRead() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        showOnScreen(model, 1, 2)
        await eventually("the read marker") { self.readSequences() == [2] }
        // The app stays in the foreground, so the conversation keeps being read. The screen itself
        // is not showing.
        model.setSceneActive(false)
        server.messages([message(1), message(2, .patient), message(3)])
        await eventually("the new message") { model.state.messages.count == 3 }
        model.listShowsNewest = true
        model.setMessageOnScreen(3, true)
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(readSequences(), [2])
        model.setSceneActive(true)
        await eventually("the read marker moves") { self.readSequences() == [2, 3] }
        model.disappeared()
    }

    @MainActor
    func testAScreenThatLeftDoesNotMarkRead() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        showOnScreen(model, 1, 2)
        await eventually("the read marker") { self.readSequences() == [2] }
        model.disappeared()
        server.messages([message(1), message(2, .patient), message(3)])
        model.setMessageOnScreen(3, true)
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(readSequences(), [2])
    }

    @MainActor
    func testAFailedMarkReadIsRetried() async throws {
        let attempts = Shared(0)
        server.answer(readRoute) { _ in
            let attempt = attempts.value + 1
            attempts.value = attempt
            if attempt == 1 {
                return .html(503)
            }
            return .json("{\"ok\":true}")
        }
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        showOnScreen(model, 1, 2)
        await eventually("the read is sent again") { self.server.count(readRoute) == 2 }
        XCTAssertEqual(readSequences(), [2, 2])
        model.disappeared()
    }

    @MainActor
    func testTypingTellsTheDoctorOnlyForText() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        model.updateDraft("\u{85}")
        model.updateDraft(" \u{1F}\u{3000}")
        await letOthersRun()
        XCTAssertEqual(server.count(typingRoute), 0, "white space is nothing the patient could send")
        XCTAssertFalse(model.composer.canSend)
        model.updateDraft("Hello")
        await eventually("the typing call") { self.server.count(typingRoute) == 1 }
        XCTAssertTrue(model.composer.canSend)
        model.disappeared()
    }

    @MainActor
    func testATextThatIsTooLongCannotBeSentAndVoiceOverHearsIt() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        model.updateDraft(String(repeating: "a", count: maxMessageLength + 1))
        XCTAssertTrue(model.composer.tooLong)
        XCTAssertFalse(model.composer.canSend)
        XCTAssertEqual(record.announcements.filter { $0 == "This message is too long to send." }.count, 1)
        model.send()
        await letOthersRun()
        XCTAssertEqual(server.count(sendRoute), 0)
        model.disappeared()
    }

    @MainActor
    func testASentMessageShowsAtOnceAndBringsTheListDown() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        server.accepts(3, delay: 0.3)
        // The patient had scrolled up to read older messages.
        model.listShowsNewest = false
        let follows = model.followRequests
        model.updateDraft("  Thank you.  ")
        model.send()
        XCTAssertEqual(model.draft, "", "the field is empty again")
        await eventually("the message being sent") { model.state.messages.last?.delivery == .sending }
        XCTAssertEqual(model.state.messages.last?.body, "Thank you.")
        XCTAssertEqual(model.followRequests, follows + 1, "the patient's own message brings the list down")
        await eventually("the sent message") { model.state.messages.last?.delivery == .sent }
        XCTAssertEqual(model.followRequests, follows + 1, "the same row once sent does not move the list again")
        await eventually("the event") { record.events == ["opened", "message_sent"] }
        model.disappeared()
    }

    @MainActor
    func testANewMessageFollowsOnlyWhenTheListShowedTheNewestOne() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        let follows = model.followRequests
        model.listShowsNewest = false
        server.messages([message(1), message(2, .patient), message(3)])
        await eventually("the new message") { model.state.messages.count == 3 }
        XCTAssertEqual(model.followRequests, follows, "the patient reads older ones: the list stays")
        model.listShowsNewest = true
        server.messages([message(1), message(2, .patient), message(3), message(4)])
        await eventually("the next message") { model.state.messages.count == 4 }
        XCTAssertEqual(model.followRequests, follows + 1, "at the bottom, the list follows")
        model.disappeared()
    }

    @MainActor
    func testAMessageThatWasNotSentOffersToSendItAgainAndASecondTapDoesNothing() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        server.answer(sendRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))
        model.updateDraft("Thank you.")
        model.send()
        await eventually("the failed message") { model.state.messages.last?.delivery == .failed }
        await eventually("the event") { record.events == ["opened", "send_failed_featureUnavailable"] }
        let failed = try XCTUnwrap(model.state.messages.last)
        server.accepts(3, delay: 0.3)
        model.sendAgain(failed)
        model.sendAgain(failed)
        await eventually("sent again") { model.state.messages.last?.delivery == .sent }
        XCTAssertEqual(server.count(sendRoute), 2, "one send, one send again")
        await eventually("the event") { record.events == ["opened", "send_failed_featureUnavailable", "message_sent"] }
        model.disappeared()
    }

    /// A send runs in a task of its own: leaving the screen (a swipe-down included) does not cancel
    /// it, and the screen that left reports nothing.
    @MainActor
    func testASendGoesOnWhenThePatientLeavesTheScreenAndNothingIsReportedAfterwards() async throws {
        let client = stubbedChat(server)
        let record = ScreenRecord()
        var model: ChatScreenModel? = try show(client, record)
        await eventually("the conversation") { model?.state.phase == .ready }
        server.accepts(3, delay: 0.5)
        model?.updateDraft("Thank you.")
        model?.send()
        await eventually("the send under way") { self.server.count(sendRoute) == 1 }
        model?.disappeared()
        model = nil
        await eventually("the message was sent") { client.pendingMessages(chatConversation).isEmpty }
        await letOthersRun()
        XCTAssertEqual(server.count(sendRoute), 1, "the send went on")
        XCTAssertEqual(record.events, ["opened"], "and reported nothing once the screen was gone")
    }

    @MainActor
    func testTheDoctorTypingShowsAndVoiceOverHearsItOnce() async throws {
        server.answer(typingStatusRoute, .json("{\"typing\":true,\"poll_interval_ms\":1500}"))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the doctor is typing") { model.state.doctorTyping }
        await letOthersRun()
        XCTAssertEqual(record.announcements.filter { $0 == "Your doctor is typing…" }.count, 1)
        model.disappeared()
        XCTAssertFalse(model.typing, "nothing shows of a screen that left")
    }

    @MainActor
    func testAMessageThatArrivesWhileTheScreenShowsIsAnnouncedOnceAndTheFirstOnesAreNot() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        await letOthersRun()
        XCTAssertEqual(record.announcements, [], "the first messages are not announced")
        server.messages([message(1), message(2, .patient), message(3, body: "See you soon.")])
        await eventually("the announcement") { !record.announcements.isEmpty }
        // A few more reads bring the same list again.
        await letOthersRun(seconds: 0.4)
        XCTAssertEqual(record.announcements.count, 1, "once, not again for the same message")
        let announced = try XCTUnwrap(record.announcements.first)
        XCTAssertTrue(announced.hasPrefix("Your doctor, 9:03"), announced)
        XCTAssertTrue(announced.hasSuffix(": See you soon."), announced)
        server.messages([message(1), message(2, .patient), message(3, body: "See you soon."), message(4, .patient)])
        await eventually("the patient's own message") { model.state.messages.count == 4 }
        await letOthersRun()
        XCTAssertEqual(record.announcements.count, 1, "the patient's own message is not announced")
        model.disappeared()
    }

    /// Back from another screen, the newest message from the other side that came meanwhile is
    /// announced once, so a VoiceOver user hears that something new is there; the ones before it are
    /// not, and with nothing new, nothing is.
    @MainActor
    func testBackFromAnotherScreenOnlyTheNewestMessageThatCameMeanwhileIsAnnouncedOnce() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        model.disappeared()
        model.appeared()
        await letOthersRun(seconds: 0.4)
        XCTAssertEqual(record.announcements, [], "nothing came meanwhile, so nothing is announced")
        model.disappeared()
        server.messages([
            message(1, body: "Good morning."),
            message(2, .patient, body: "Much better, thank you."),
            message(3, body: "How did you sleep?"),
            message(4, body: "Please call the practice."),
        ])
        model.appeared()
        await eventually("the announcement") { !record.announcements.isEmpty }
        // A few more reads bring the same list again.
        await letOthersRun(seconds: 0.4)
        XCTAssertEqual(record.announcements.count, 1, "once, and only the newest: \(record.announcements)")
        let announced = try XCTUnwrap(record.announcements.first)
        XCTAssertTrue(announced.hasPrefix("Your doctor, 9:04"), announced)
        XCTAssertTrue(announced.hasSuffix(": Please call the practice."), announced)
        model.disappeared()
    }

    @MainActor
    func testWithoutChatForTheOrganisationTheChatIsNotAvailableAndDoesNotTryAgain() async throws {
        server.answer(messagesRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("not available") { model.state.phase == .unavailable }
        await letOthersRun(seconds: 1)
        XCTAssertEqual(server.count(messagesRoute), 1, "no try by itself")
        XCTAssertEqual(record.events, ["failed_featureUnavailable"])
        XCTAssertEqual(record.announcements, ["This chat is not available"])
        model.disappeared()
    }

    @MainActor
    func testRefusedAccessOffersToTryAgainWhichAsksTheProviderAgain() async throws {
        let invites = InviteProvider()
        server.answer(redeemRoute, .json("{\"error\":\"Invalid token\"}", status: 400))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, invites: invites), record)
        await eventually("refused") { model.state.phase == .unauthorized }
        await letOthersRun(seconds: 1)
        XCTAssertEqual(invites.count, 2, "two invites, and no try by itself")
        XCTAssertEqual(record.events, ["failed_unauthorized"])
        server.answer(redeemRoute, .json("{\"session_token\":\"\(sessionToken)\",\"conversation_uid\":\"\(chatConversation)\"}"))
        model.tryAgain()
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertEqual(invites.count, 3)
        XCTAssertEqual(record.events, ["failed_unauthorized", "opened"])
        model.disappeared()
    }

    @MainActor
    func testOpenedIsReportedOnceAlsoAfterAFailureAndTryAgain() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        server.answer(messagesRoute, .json("{\"error\":\"Feature not available in your plan\",\"feature\":\"chat\"}", status: 403))
        await eventually("not available") { model.state.phase == .unavailable }
        server.messages([message(1)])
        model.tryAgain()
        await eventually("the conversation again") { model.state.phase == .ready }
        await letOthersRun()
        XCTAssertEqual(record.events, ["opened", "failed_featureUnavailable"])
        model.disappeared()
    }

    @MainActor
    func testOfflineItSaysSoAndLoadsByItselfOnceTheConnectionIsBackWithoutAFailure() async throws {
        server.answer(messagesRoute, .failure(.notConnectedToInternet))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("offline") { model.state.phase == .offline }
        server.messages([message(1)])
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertEqual(record.events, ["opened"], "offline is not reported")
        XCTAssertEqual(record.announcements, ["You are offline"])
        model.disappeared()
    }

    @MainActor
    func testAFirstReadThatFailsOnTheServersSideIsReportedOnceWhileItReadsAgainByItself() async throws {
        server.answer(messagesRoute, .html(500))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("could not be loaded") { model.state.phase == .loadFailed }
        await eventually("a few more reads") { self.server.count(messagesRoute) >= 4 }
        server.messages([message(1)])
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertEqual(record.events, ["failed_server", "opened"])
        if case .server(let status)? = record.failures.first {
            XCTAssertEqual(status, 500)
        } else {
            XCTFail("a server failure: \(record.failures)")
        }
        model.disappeared()
    }

    @MainActor
    func testAChatThatCouldNotBeLoadedTriesAgainByItselfAndKeepsSayingSo() async throws {
        let asked = Shared(0)
        let fails = Shared(true)
        let provider: @Sendable (String) async throws -> String = { _ in
            asked.value += 1
            try await Task.sleep(nanoseconds: 100_000_000)
            if fails.value {
                throw URLError(.notConnectedToInternet)
            }
            return "invite-0001"
        }
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, timings: ChatTimings(poll: .milliseconds(300), resync: .seconds(1_000)), provider: provider), record)
        await eventually("could not be loaded") { model.state.phase == .loadFailed }
        let shown = record.phases.count
        await eventually("two tries by itself", timeout: 15) { asked.value >= 3 }
        XCTAssertFalse(record.phases(since: shown).contains(.loading), "no \"Loading…\" while it tries again")
        XCTAssertEqual(record.events, ["failed_tokenProvider"], "reported once")
        fails.value = false
        await eventually("the conversation", timeout: 15) { model.state.phase == .ready }
        XCTAssertEqual(record.events, ["failed_tokenProvider", "opened"])
        model.disappeared()
    }

    @MainActor
    func testBackInTheForegroundAChatThatCouldNotBeLoadedTriesAgainAtOnce() async throws {
        let asked = Shared(0)
        let provider: @Sendable (String) async throws -> String = { _ in
            asked.value += 1
            if asked.value <= 1 {
                throw URLError(.notConnectedToInternet)
            }
            return String(format: "invite-%04d", asked.value)
        }
        let foreground = ChatForeground(isForeground: true)
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, timings: ChatTimings(poll: .seconds(60)), foreground: foreground, provider: provider), record)
        await eventually("could not be loaded") { model.state.phase == .loadFailed }
        foreground.set(false)
        await letOthersRun(seconds: 0.3)
        XCTAssertEqual(asked.value, 1, "nothing in the background")
        foreground.set(true)
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertEqual(asked.value, 2)
        model.disappeared()
    }

    /// Shown again (back from a screen the app pushed over it), the screen watches the failure it
    /// showed: it does not ask the provider again, and does not report it again.
    @MainActor
    func testShownAgainTheScreenWatchesItsFailureWithoutAskingTheProviderAgain() async throws {
        let invites = InviteProvider()
        server.answer(redeemRoute, .json("{\"error\":\"Invalid token\"}", status: 400))
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, invites: invites), record)
        await eventually("refused") { model.state.phase == .unauthorized }
        model.disappeared()
        model.appeared()
        await letOthersRun(seconds: 0.5)
        XCTAssertEqual(model.state.phase, .unauthorized)
        XCTAssertEqual(invites.count, 2, "the provider is not asked again")
        XCTAssertEqual(record.events, ["failed_unauthorized"], "nor reported again")
        model.disappeared()
    }

    @MainActor
    func testEventsReachTheAppOnlyWhileTheScreenIsShown() async throws {
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record)
        await eventually("the conversation") { model.state.phase == .ready }
        server.accepts(3, delay: 0.3)
        model.updateDraft("Thank you.")
        model.send()
        model.disappeared()
        await letOthersRun(seconds: 0.6)
        XCTAssertEqual(record.events, ["opened"])
        model.appeared()
        await letOthersRun()
        XCTAssertEqual(record.events, ["opened"], "neither the send nor opened again")
        model.disappeared()
    }

    @MainActor
    func testAChangeOfTheLocaleOrItsHoursShowsInTheTimes() async throws {
        let locale = Shared(Locale(identifier: "en_US"))
        let center = NotificationCenter()
        let record = ScreenRecord()
        let model = try show(stubbedChat(server), record, times: { ChatTimes(locale: locale.value, timeZone: berlin) }, localeChanges: center)
        await eventually("the conversation") { model.state.phase == .ready }
        XCTAssertTrue(model.times.time(message(1).createdAt).hasSuffix("AM"))
        // The device switched to 24 hours: iOS says so with a change of the current locale.
        locale.value = Locale(identifier: "en_GB")
        center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        await eventually("the 24-hour times") { model.times.time(message(1).createdAt) == "09:01" }
        locale.value = Locale(identifier: "en_US")
        model.localeChanged()
        XCTAssertTrue(model.times.time(message(1).createdAt).hasSuffix("AM"), "and again when the app becomes active")
        model.disappeared()
    }

    /// The doctor's typing is not read here: its route answers 404, which ends its reads at the
    /// first. So only the reads of the messages and the screen's own tries wait on the clock.
    private func readNoTyping() {
        server.answer(typingStatusRoute, .json("{\"error\":\"Resource not found\"}", status: 404))
    }

    /// Moves `clock` to its earliest deadline once `settled` holds: what the last move started has
    /// come to its next wait. Only the test moves the clock, so each read and each try happens at
    /// the time it is due on it, however slow the machine.
    @MainActor
    private func moveToTheNextDeadline(
        _ clock: ManualClock,
        once what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ settled: () -> Bool
    ) async {
        await eventually(what, file: file, line: line, settled)
        guard let next = clock.nextDeadline else {
            XCTFail("nothing waits on the clock once \(what)", file: file, line: line)
            return
        }
        clock.set(to: next)
    }

    /// Ends the reads at their next poll, then moves `clock` from one try of the screen to the next,
    /// each once the screen waits for it, up to `seconds` after the reads ended: the clock times of
    /// the tries `tries` gives, and whether the conversation showed again in between.
    @MainActor
    private func watchTheRestarts(
        _ model: ChatScreenModel,
        _ record: ScreenRecord,
        _ clock: ManualClock,
        seconds: Int64,
        tries: @escaping () -> [Duration]
    ) async -> ([Duration], Bool) {
        // After the first read only the reads wait on the clock: their next poll ends them.
        await moveToTheNextDeadline(clock, once: "the reads wait for their next poll") { clock.sleeping == 1 }
        await eventually("could not be loaded") { model.state.phase == .loadFailed }
        let shown = record.phases.count
        let end = clock.now + Duration.seconds(seconds)
        var expected = 1
        while true {
            // The try failed, and the screen's wait for the next one is the only wait on the clock.
            await eventually("try \(expected) failed, and the screen waits for the next one") {
                tries().count == expected && clock.sleeping == 1 && model.state.phase == .loadFailed
            }
            guard let next = clock.nextDeadline, next <= end else {
                break
            }
            clock.set(to: next)
            expected += 1
        }
        clock.set(to: end)
        await letOthersRun()
        return (tries(), record.phases(since: shown).contains(.ready))
    }

    /// Five tries in 6 s, each wait twice the one before: 0.3, 0.6, 1.2 and 2.4 s on the test's
    /// shorter interval, as 4, 8, 16 and 32 s in the app.
    private func assertTheWaitsDouble(_ tries: [Duration], file: StaticString = #filePath, line: UInt = #line) {
        let waits = zip(tries, tries.dropFirst()).map { $1 - $0 }
        XCTAssertEqual(tries.count, 5, "tries in 6 s: \(tries)", file: file, line: line)
        XCTAssertEqual(
            waits,
            [Duration.milliseconds(300), .milliseconds(600), .milliseconds(1_200), .milliseconds(2_400)],
            "the waits double: \(waits)",
            file: file,
            line: line
        )
    }

    private let restartTimings = ChatTimings(poll: .milliseconds(300), resync: .seconds(1_000))

    @MainActor
    func testAfterTheConversationShowedAnAnswerItCannotReadIsTriedAgainLessAndLessOftenAndReportedOnce() async throws {
        let clock = ManualClock()
        readNoTyping()
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, timings: restartTimings, clock: clock.clock), record)
        await eventually("opened") { record.events == ["opened"] }
        let reads = Recorded<Duration>()
        server.answer(messagesRoute) { _ in
            reads.append(clock.now)
            return .json("{\"unexpected\":true}")
        }
        let (tries, showed) = await watchTheRestarts(model, record, clock, seconds: 6) { reads.values }
        XCTAssertFalse(showed, "the conversation does not flash up between the tries")
        // 0.3, 0.6, 1.2, 2.4 and 4.8 s on the clock: five reads, not one every few hundred milliseconds.
        assertTheWaitsDouble(tries)
        XCTAssertEqual(record.events, ["opened", "failed_server"])
        model.disappeared()
    }

    @MainActor
    func testAfterTheConversationShowedARefusedSessionWithAFailingProviderIsTriedAgainLessAndLessOftenAndReportedOnce() async throws {
        let clock = ManualClock()
        readNoTyping()
        let failing = Shared(false)
        let calls = Recorded<Duration>()
        let invites = InviteProvider()
        let provider: @Sendable (String) async throws -> String = { _ in
            if failing.value {
                calls.append(clock.now)
                throw URLError(.notConnectedToInternet)
            }
            return invites.next()
        }
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, timings: restartTimings, clock: clock.clock, provider: provider), record)
        await eventually("opened") { record.events == ["opened"] }
        // The typing read ends on its 404. It has to finish first: a session it asks for while the
        // messages are refused is another try, and the waits would no longer be only the screen's.
        await eventually("the typing read ended") { self.server.count(typingStatusRoute) >= 1 }
        failing.value = true
        server.answer(messagesRoute, .json("{\"code\":\"invalid_token\",\"description\":\"Invalid chat session token\"}", status: 401))
        let (tries, showed) = await watchTheRestarts(model, record, clock, seconds: 6) { calls.values }
        XCTAssertFalse(showed, "the conversation does not flash up between the tries")
        assertTheWaitsDouble(tries)
        XCTAssertEqual(record.events, ["opened", "failed_tokenProvider"])
        model.disappeared()
    }

    /// After the conversation showed, the reads end; the restart's read fails with an error that
    /// passes, so the kept conversation shows with the notice; the next read ends them again. That
    /// is no read that worked: the second end is not reported again, and its restart waits longer.
    @MainActor
    func testARestartWhoseReadFailsForAMomentIsNoReadThatWorkedSoTheNextEndIsNotReportedAgainAndWaitsLonger() async throws {
        let clock = ManualClock()
        readNoTyping()
        let record = ScreenRecord()
        let model = try show(stubbedChat(server, timings: restartTimings, clock: clock.clock), record)
        await eventually("opened") { record.events == ["opened"] }
        let reads = Recorded<Duration>()
        // A 500 passes and the HTTP stack does not repeat it; the other answers are unreadable.
        server.answer(messagesRoute) { _ in
            reads.append(clock.now)
            return reads.count == 2 ? .html(500) : .json("{\"unexpected\":true}")
        }
        await moveToTheNextDeadline(clock, once: "the reads wait for their next poll") { clock.sleeping == 1 }
        await eventually("could not be loaded, and the screen waits to try again") {
            reads.count == 1 && clock.sleeping == 1 && model.state.phase == .loadFailed
        }
        let failedAt = record.phases.count
        let restart = try XCTUnwrap(clock.nextDeadline, "the screen's wait to try again")
        clock.set(to: restart)
        await moveToTheNextDeadline(clock, once: "the restart's read failed for a moment, and the reads wait to read again") {
            reads.count == 2 && clock.sleeping == 1 && record.notices > 0
        }
        await moveToTheNextDeadline(clock, once: "the reads ended again, and the screen waits to try again") {
            reads.count == 3 && clock.sleeping == 1 && model.state.phase == .loadFailed
        }
        await eventually("the second restart's read ended them too, and the screen waits once more") {
            reads.count == 4 && clock.sleeping == 1 && model.state.phase == .loadFailed
        }
        // 0.3 s: the reads end; 0.6 s: the restart reads, 500; 0.9 s: the reads end again; 1.5 s: the
        // second restart, which waits twice as long as the first because no read worked in between.
        XCTAssertEqual(
            reads.values,
            [Duration.milliseconds(300), .milliseconds(600), .milliseconds(900), .milliseconds(1_500)],
            "the second restart waits twice as long as the first"
        )
        XCTAssertTrue(
            record.notices > 0 && record.phases(since: failedAt).contains(.ready),
            "the restart's read showed the kept conversation with the notice"
        )
        XCTAssertEqual(record.events, ["opened", "failed_server"])
        model.disappeared()
    }
}

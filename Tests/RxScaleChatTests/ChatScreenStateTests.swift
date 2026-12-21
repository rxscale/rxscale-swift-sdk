import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

let berlin = TimeZone(identifier: "Europe/Berlin")!

/// A calendar in Berlin.
func berlinCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = berlin
    return calendar
}

/// The time of `text` (ISO 8601 in UTC, "2027-01-14T21:30:00Z").
func instant(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

private func day(_ month: Int, _ day: Int) -> ChatRow {
    .day(ChatDay(year: 2027, month: month, day: day))
}

/// What the chat screen shows for each snapshot, as view state rather than as images.
final class ChatScreenStateTests: ChatTestCase {
    private func phase(_ snapshot: ChatSnapshot?) -> ChatPhase {
        chatScreenState(snapshot, doctorTyping: false).phase
    }

    func testItLoadsUntilTheFirstReadArrives() {
        XCTAssertEqual(phase(nil), .loading)
        XCTAssertEqual(phase(ChatSnapshot(messages: nil)), .loading)
    }

    func testAConversationIsReadyAndOneWithoutMessagesIsEmpty() {
        let ready = chatScreenState(ChatSnapshot(messages: [message(1)]), doctorTyping: false)
        XCTAssertEqual(ready.phase, .ready)
        XCTAssertEqual(ready.messages, [message(1)])
        XCTAssertEqual(phase(ChatSnapshot(messages: [])), .empty)
    }

    func testAFailedReadWhileTheConversationShowsIsAReconnectingNotice() {
        let state = chatScreenState(ChatSnapshot(messages: [message(1)], readError: .server(status: 503)), doctorTyping: false)
        XCTAssertEqual(state.phase, .ready)
        XCTAssertTrue(state.reconnecting)
        XCTAssertFalse(chatScreenState(ChatSnapshot(messages: [message(1)]), doctorTyping: false).reconnecting)
    }

    func testAFirstReadThatFailsIsOfflineForTheConnectionAndLoadFailedOtherwise() {
        XCTAssertEqual(phase(ChatSnapshot(messages: nil, readError: .network(underlying: URLError(.notConnectedToInternet)))), .offline)
        XCTAssertEqual(phase(ChatSnapshot(messages: nil, readError: .timeout)), .offline)
        XCTAssertEqual(phase(ChatSnapshot(messages: nil, readError: .server(status: 503))), .loadFailed)
        XCTAssertEqual(phase(ChatSnapshot(messages: nil, readError: .rateLimited(retryAfter: nil))), .loadFailed)
    }

    func testAFailureEndsInItsState() {
        let cases: [(RxError, ChatPhase)] = [
            (.unauthorized(code: nil), .unauthorized),
            (.unauthorized(code: "invalid_token"), .unauthorized),
            (.featureUnavailable(feature: "chat"), .unavailable),
            (.notFound, .unavailable),
            (.tokenProvider(underlying: URLError(.notConnectedToInternet)), .loadFailed),
            (.server(status: 200), .loadFailed),
            (.validation(fields: ["limit": ["Not a valid integer."]], messages: []), .loadFailed),
        ]
        for (error, expected) in cases {
            let state = chatScreenState(ChatSnapshot(messages: [message(1)], failure: error), doctorTyping: true)
            XCTAssertEqual(state.phase, expected, errorCase(error))
            XCTAssertEqual(state.messages, [], "the conversation kept in memory does not show")
            XCTAssertFalse(state.doctorTyping)
        }
    }

    func testOnlyAConversationShowsTheTypingIndicator() {
        XCTAssertTrue(chatScreenState(ChatSnapshot(messages: [message(1)]), doctorTyping: true).doctorTyping)
        XCTAssertTrue(chatScreenState(ChatSnapshot(messages: []), doctorTyping: true).doctorTyping)
        XCTAssertFalse(chatScreenState(nil, doctorTyping: true).doctorTyping)
    }

    func testTheStatesThatCanBeTriedAgain() {
        XCTAssertEqual(ChatPhase.allCases.filter { $0.offersRetry }, [.offline, .loadFailed, .unauthorized])
        XCTAssertEqual(ChatPhase.allCases.filter { $0.showsConversation }, [.ready, .empty])
        XCTAssertEqual(statusHeadline(.unavailable), .unavailable)
        XCTAssertNil(statusHeadline(.ready))
    }

    func testADaySeparatorComesBeforeTheFirstMessageOfEachDay() {
        var late = message(1)
        late.createdAt = instant("2027-01-14T21:30:00Z")
        var night = message(2)
        night.createdAt = instant("2027-01-14T23:30:00Z")
        var morning = message(3, .patient)
        morning.createdAt = instant("2027-01-15T08:00:00Z")
        let pending = unsent("uuid-a", at: instant("2027-01-15T08:00:00Z"), .failed)
        // 21:30 and 23:30 UTC on the 14th are the 14th and the 15th in Berlin.
        XCTAssertEqual(
            chatRows([late, night, morning, pending], calendar: berlinCalendar()),
            [day(1, 14), .message(late), day(1, 15), .message(night), .message(morning), .message(pending)]
        )
        XCTAssertEqual(chatRows([], calendar: berlinCalendar()), [])
    }

    private func assertEveryRowOnce(_ messages: [ChatMessage], _ rows: [ChatRow], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Set(rows.map { $0.key }).count, rows.count, "every key once: \(rows.map { $0.key })", file: file, line: line)
        let shown = rows.compactMap { row -> ChatMessage? in
            if case .message(let message) = row {
                return message
            }
            return nil
        }
        XCTAssertEqual(shown, messages, "every message once", file: file, line: line)
    }

    /// A doctor message on 14 January, one on 15 January, and a send that failed on the evening of
    /// the 14th: the list keeps unsent messages at the end, so its date goes back.
    func testASendThatFailedTheEveningBeforeJoinsTheLastDayAndNoDayComesTwice() {
        var first = message(1)
        first.createdAt = instant("2027-01-14T10:00:00Z")
        var second = message(2)
        second.createdAt = instant("2027-01-15T08:00:00Z")
        let failed = unsent("uuid-a", at: instant("2027-01-14T21:30:00Z"), .failed)
        let rows = chatRows([first, second, failed], calendar: berlinCalendar())
        XCTAssertEqual(rows, [day(1, 14), .message(first), day(1, 15), .message(second), .message(failed)])
        assertEveryRowOnce([first, second, failed], rows)
    }

    func testWithADeviceClockADayBehindAMessageBeingSentJoinsTheLastDay() {
        let sending = unsent("uuid-a", at: message(2).createdAt.addingTimeInterval(-86_400), .sending)
        let all = [message(1), message(2), sending]
        let rows = chatRows(all, calendar: berlinCalendar())
        XCTAssertEqual(rows, [day(1, 15), .message(message(1)), .message(message(2)), .message(sending)])
        assertEveryRowOnce(all, rows)
    }

    /// Every order of five dates on three days: every key once, every message once, days only forward.
    func testTheDaysOnlyGoForwardSoEveryKeyIsUniqueWhateverOrderTheDatesComeIn() {
        let dates = [
            instant("2027-01-13T09:00:00Z"),
            instant("2027-01-14T09:00:00Z"),
            instant("2027-01-14T18:00:00Z"),
            instant("2027-01-15T09:00:00Z"),
            instant("2027-01-15T18:00:00Z"),
        ]
        func orders(_ items: [Int]) -> [[Int]] {
            guard items.count > 1 else {
                return [items]
            }
            return items.indices.flatMap { index -> [[Int]] in
                var rest = items
                let first = rest.remove(at: index)
                return orders(rest).map { [first] + $0 }
            }
        }
        let all = orders(Array(0..<5))
        XCTAssertEqual(all.count, 120)
        for order in all {
            let list = order.enumerated().map { position, index -> ChatMessage in
                var written = message(position + 1)
                written.createdAt = dates[index]
                return written
            }
            let rows = chatRows(list, calendar: berlinCalendar())
            assertEveryRowOnce(list, rows)
            let days = rows.compactMap { row -> ChatDay? in
                if case .day(let shown) = row {
                    return shown
                }
                return nil
            }
            XCTAssertEqual(days, days.sorted(), "days only go forward")
        }
    }

    func testEachRowHasAKeyOfItsOwnThatAMessageKeepsWhenTheAPIAcceptsIt() {
        var sending = unsent("6f1c2a9e-0d4b-4c8e-9a51-3b7e2f6d8c10", at: message(1).createdAt, .sending)
        XCTAssertEqual(ChatRow.message(sending).key, "sent 6f1c2a9e-0d4b-4c8e-9a51-3b7e2f6d8c10")
        sending.uid = "message-0003"
        sending.sequenceNumber = 3
        sending.delivery = .sent
        XCTAssertEqual(ChatRow.message(sending).key, "sent 6f1c2a9e-0d4b-4c8e-9a51-3b7e2f6d8c10", "the key stays when it is sent")
        XCTAssertEqual(ChatRow.message(message(1)).key, "uid message-0001")
        var dayLike = message(2)
        dayLike.uid = "2027-01-15"
        XCTAssertNotEqual(ChatRow.message(dayLike).key, ChatRow.day(ChatDay(year: 2027, month: 1, day: 15)).key, "a uid cannot look like a day")
    }

    func testTheComposerSendsOnlyWhatTheAPIAccepts() {
        XCTAssertEqual(composerState(""), ComposerState(canSend: false, tooLong: false))
        XCTAssertEqual(composerState(" \n\t "), ComposerState(canSend: false, tooLong: false))
        XCTAssertEqual(composerState("Thank you."), ComposerState(canSend: true, tooLong: false))
        XCTAssertEqual(composerState(String(repeating: "a", count: maxMessageLength)), ComposerState(canSend: true, tooLong: false))
        XCTAssertEqual(composerState(String(repeating: "a", count: maxMessageLength + 1)), ComposerState(canSend: false, tooLong: true))
        XCTAssertEqual(composerState(" " + String(repeating: "\u{1F600}", count: maxMessageLength) + " "), ComposerState(canSend: true, tooLong: false))
    }

    /// The same 29 on every platform of the SDK, all in the Basic Multilingual Plane.
    func testTheWhiteSpaceAroundATextIsExactlyThe29CharactersTheSDKTrims() {
        var expected: [UInt32] = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x85, 0xA0, 0x1680]
        expected.append(contentsOf: Array(UInt32(0x2000)...UInt32(0x200A)))
        expected.append(contentsOf: [0x2028, 0x2029, 0x202F, 0x205F, 0x3000])
        XCTAssertEqual(expected.count, 29)
        var blank: [UInt32] = []
        for value in UInt32(0)...UInt32(0xFFFF) {
            guard let scalar = Unicode.Scalar(value) else {
                continue
            }
            if !composerState(String(Character(scalar))).canSend {
                blank.append(value)
            }
        }
        XCTAssertEqual(blank.map { String(format: "U+%04X", $0) }, expected.map { String(format: "U+%04X", $0) })
        // Around a text, and only around it.
        XCTAssertEqual(trimMessage("\u{1C}\u{85}\u{A0} x \u{3000}\u{1F}"), "x")
        XCTAssertEqual(trimMessage("a \u{85} b"), "a \u{85} b")
        XCTAssertTrue(composerState("\u{200B}\u{FEFF}").canSend, "a zero-width space and a byte order mark are text")
    }

    func testTheAnnouncementIsTheNewestMessageFromTheOtherSideThatArrivedWhileTheScreenShows() {
        let first: Set<String> = ["message-0001", "message-0002"]
        XCTAssertNil(announcement([message(1), message(2)], firstShown: first), "the first ones are not announced")
        XCTAssertEqual(announcement([message(1), message(2), message(3)], firstShown: first), message(3))
        XCTAssertEqual(announcement([message(1), message(3, .other)], firstShown: first), message(3, .other), "someone this version does not name")
        XCTAssertEqual(announcement([message(3), message(4, .patient)], firstShown: first), message(3), "the patient's own does not replace it")
        XCTAssertEqual(announcement([message(3), message(4)], firstShown: first), message(4), "a newer one does")
        XCTAssertNil(announcement([message(3), message(4, deleted: true)], firstShown: first), "once deleted, nothing: the one before is not announced again")
    }

    func testEachMessageReadsAsItsSenderItsTimeOrStatusAndItsText() throws {
        let english = try chatLanguage("en")
        let times = ChatTimes(locale: Locale(identifier: "en_US"), timeZone: berlin)
        let doctor = chatMessageText(message(1, body: "Good morning."), times: times, bundle: english)
        // 9:01 AM, with the space Foundation puts before AM (a narrow no-break space on newer systems).
        XCTAssertTrue(doctor.status.hasPrefix("9:01") && doctor.status.hasSuffix("AM"), doctor.status)
        XCTAssertEqual(doctor.description, "Your doctor, " + doctor.status + ": Good morning.")
        XCTAssertEqual(doctor.textIdentifier, ChatIdentifier.messageText)
        XCTAssertEqual(chatMessageText(message(2, .patient), times: times, bundle: english).sender, "You")
        XCTAssertEqual(chatMessageText(message(3, .other), times: times, bundle: english).sender, "Message", "not the doctor")
        XCTAssertEqual(chatMessageText(message(4, deleted: true), times: times, bundle: english).text, "This message was deleted.")
        XCTAssertEqual(chatMessageText(message(4, deleted: true), times: times, bundle: english).textIdentifier, ChatIdentifier.messageDeleted)
        var hidden = message(5)
        hidden.body = ""
        XCTAssertEqual(chatMessageText(hidden, times: times, bundle: english).text, "This message cannot be shown.")
        XCTAssertEqual(chatMessageText(hidden, times: times, bundle: english).textIdentifier, ChatIdentifier.messageUnavailable)
        let failed = unsent("uuid-a", at: message(6).createdAt, .failed)
        XCTAssertEqual(chatMessageText(failed, times: times, bundle: english).description, "You, Not sent: Thank you.")
        let sending = unsent("uuid-b", at: message(6).createdAt, .sending)
        XCTAssertEqual(chatMessageText(sending, times: times, bundle: english).description, "You, Sending…: Thank you.")
        let german = try chatLanguage("de")
        XCTAssertEqual(chatMessageText(message(1, body: "Guten Morgen."), times: ChatTimes(locale: Locale(identifier: "de_DE"), timeZone: berlin), bundle: german).description, "Ihre Ärztin oder Ihr Arzt, 09:01: Guten Morgen.")
    }

    /// Times follow the locale's hours: 12 with AM and PM where the locale writes them so, 24
    /// otherwise. iOS puts the device's 24-hour setting into the locale, which the screen reads again
    /// when it can have changed.
    func testTimesFollowTheHoursOfTheLocale() {
        let nine = message(1).createdAt
        XCTAssertTrue(ChatTimes(locale: Locale(identifier: "en_US"), timeZone: berlin).time(nine).hasSuffix("AM"))
        XCTAssertEqual(ChatTimes(locale: Locale(identifier: "en_GB"), timeZone: berlin).time(nine), "09:01")
        XCTAssertEqual(ChatTimes(locale: Locale(identifier: "de_DE"), timeZone: berlin).time(nine), "09:01")
    }

    func testDaysAreTodayYesterdayOrTheirDate() throws {
        let english = try chatLanguage("en")
        let times = ChatTimes(locale: Locale(identifier: "en_US"), timeZone: berlin)
        let today = ChatDay(year: 2027, month: 1, day: 15)
        XCTAssertEqual(times.dayLabel(today, today: today, bundle: english), "Today")
        XCTAssertEqual(times.dayLabel(ChatDay(year: 2027, month: 1, day: 14), today: today, bundle: english), "Yesterday")
        XCTAssertEqual(times.dayLabel(ChatDay(year: 2027, month: 1, day: 1), today: ChatDay(year: 2027, month: 1, day: 2), bundle: english), "Yesterday", "across a month")
        XCTAssertEqual(times.dayLabel(ChatDay(year: 2027, month: 1, day: 13), today: today, bundle: english), "January 13, 2027")
        let german = try chatLanguage("de")
        XCTAssertEqual(ChatTimes(locale: Locale(identifier: "de_DE"), timeZone: berlin).dayLabel(ChatDay(year: 2027, month: 1, day: 13), today: today, bundle: german), "13. Januar 2027")
        XCTAssertEqual(times.dayLabel(today, today: today, bundle: german), "Heute")
    }
}

/// The language bundles of the chat module, for literal texts in English and German.
func chatLanguage(_ code: String) throws -> Bundle {
    let path = try XCTUnwrap(chatBundle.path(forResource: code, ofType: "lproj"), "\(code).lproj is in the bundle")
    return try XCTUnwrap(Bundle(path: path))
}

/// The screen's texts in English and German: the Android module's strings, literally.
final class ChatStringsTests: ChatTestCase {
    private let english: [ChatString: String] = [
        .title: "Messages",
        .loading: "Loading the conversation…",
        .empty: "No messages yet. Write to your doctor here.",
        .offline: "You are offline",
        .offlineMessage: "Connect to the internet. The conversation loads as soon as you are back online.",
        .loadFailed: "The conversation could not be loaded",
        .loadFailedMessage: "Try again in a moment.",
        .unavailable: "This chat is not available",
        .unavailableMessage: "Please contact your practice.",
        .unauthorized: "Your access to this chat has ended",
        .unauthorizedMessage: "Try again to open the chat once more.",
        .tryAgain: "Try again",
        .reconnecting: "Connection problem. Trying again…",
        .typing: "Your doctor is typing…",
        .inputLabel: "Message",
        .send: "Send",
        .tooLong: "This message is too long to send.",
        .sending: "Sending…",
        .notSent: "Not sent",
        .sendAgain: "Send again",
        .deleted: "This message was deleted.",
        .textUnavailable: "This message cannot be shown.",
        .today: "Today",
        .yesterday: "Yesterday",
        .senderPatient: "You",
        .senderDoctor: "Your doctor",
        .senderOther: "Message",
        .messageDescription: "%1$@, %2$@: %3$@",
    ]

    private let german: [ChatString: String] = [
        .title: "Nachrichten",
        .loading: "Die Unterhaltung wird geladen …",
        .empty: "Noch keine Nachrichten. Schreiben Sie hier Ihrer Ärztin oder Ihrem Arzt.",
        .offline: "Keine Internetverbindung",
        .offlineMessage: "Verbinden Sie sich mit dem Internet. Die Unterhaltung wird geladen, sobald Sie wieder online sind.",
        .loadFailed: "Die Unterhaltung konnte nicht geladen werden",
        .loadFailedMessage: "Versuchen Sie es gleich noch einmal.",
        .unavailable: "Dieser Chat ist nicht verfügbar",
        .unavailableMessage: "Bitte wenden Sie sich an Ihre Praxis.",
        .unauthorized: "Ihr Zugang zu diesem Chat ist abgelaufen",
        .unauthorizedMessage: "Versuchen Sie es erneut, um den Chat noch einmal zu öffnen.",
        .tryAgain: "Erneut versuchen",
        .reconnecting: "Verbindungsproblem. Neuer Versuch …",
        .typing: "Ihre Ärztin oder Ihr Arzt schreibt …",
        .inputLabel: "Nachricht",
        .send: "Senden",
        .tooLong: "Diese Nachricht ist zu lang zum Senden.",
        .sending: "Wird gesendet …",
        .notSent: "Nicht gesendet",
        .sendAgain: "Erneut senden",
        .deleted: "Diese Nachricht wurde gelöscht.",
        .textUnavailable: "Diese Nachricht kann nicht angezeigt werden.",
        .today: "Heute",
        .yesterday: "Gestern",
        .senderPatient: "Sie",
        .senderDoctor: "Ihre Ärztin oder Ihr Arzt",
        .senderOther: "Nachricht",
        .messageDescription: "%1$@, %2$@: %3$@",
    ]

    func testEveryTextIsInEnglish() throws {
        let bundle = try chatLanguage("en")
        XCTAssertEqual(Set(english.keys), Set(ChatString.allCases))
        for (key, text) in english {
            XCTAssertEqual(chatText(key, bundle: bundle), text, key.rawValue)
        }
        XCTAssertEqual(messageDescriptionText(sender: "A", status: "B", text: "C", bundle: bundle), "A, B: C")
    }

    func testEveryTextIsInGerman() throws {
        let bundle = try chatLanguage("de")
        XCTAssertEqual(Set(german.keys), Set(ChatString.allCases))
        for (key, text) in german {
            XCTAssertEqual(chatText(key, bundle: bundle), text, key.rawValue)
        }
        XCTAssertEqual(messageDescriptionText(sender: "A", status: "B", text: "C", bundle: bundle), "A, B: C")
    }

    func testTheStringsFilesHoldExactlyTheScreensTexts() throws {
        let keys = Set(ChatString.allCases.map { $0.rawValue })
        XCTAssertEqual(keys.count, 28)
        for code in ["en", "de"] {
            let bundle = try chatLanguage(code)
            let path = try XCTUnwrap(bundle.path(forResource: "Chat", ofType: "strings"), code)
            let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String], code)
            XCTAssertEqual(Set(table.keys), keys, code)
        }
    }
}

/// The screen's accessibility identifiers are a contract for UI automation, the same names as the
/// Android screen's test tags, so the tests spell each one out.
final class ChatIdentifierTests: ChatTestCase {
    private let elements = [
        "rx_chat_logo",
        "rx_chat_title",
        "rx_chat_status",
        "rx_chat_status_detail",
        "rx_chat_try_again",
        "rx_chat_messages",
        "rx_chat_empty",
        "rx_chat_day",
        "rx_chat_message",
        "rx_chat_message_text",
        "rx_chat_message_deleted",
        "rx_chat_message_unavailable",
        "rx_chat_message_time",
        "rx_chat_message_sending",
        "rx_chat_message_failed",
        "rx_chat_send_again",
        "rx_chat_reconnecting",
        "rx_chat_typing",
        "rx_chat_input",
        "rx_chat_send",
        "rx_chat_too_long",
        "rx_chat_message_sender",
    ]
    private let states = ["loading", "ready", "empty", "offline", "load_failed", "unavailable", "unauthorized"]

    func testEachStateHasItsIdentifier() {
        XCTAssertEqual(ChatPhase.allCases.map { ChatIdentifier.state($0) }, states.map { "rx_chat_state_\($0)" })
    }

    func testTheElementIdentifiers() {
        XCTAssertEqual(ChatIdentifier.all, elements)
    }

    /// The README lists the identifiers apps automate with: every one the screen has, and no other.
    func testTheReadmeListsEveryIdentifierAndNoOther() throws {
        // Tests/RxScaleChatTests/<this file> → the package's README.md, three folders up.
        let readmeURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let readme = try String(contentsOf: readmeURL, encoding: .utf8)
        let start = try XCTUnwrap(
            readme.range(of: "For UI automation, the chat screen's accessibility identifiers"),
            "the README's paragraph on the chat's identifiers"
        )
        let rest = readme[start.lowerBound...]
        let paragraph = rest.range(of: "\n\n").map { rest[..<$0.lowerBound] } ?? rest
        let pattern = try NSRegularExpression(pattern: "`(rx_chat_[a-z_]+)`")
        let text = String(paragraph)
        let documented = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
        XCTAssertEqual(documented, Set(elements))
        XCTAssertTrue(text.contains("`rx_chat_state_<state>`"), text)
        for state in states {
            XCTAssertTrue(text.contains("`\(state)`"), "state \(state)")
        }
    }

    func testTheReadTargetIsTheNewestMessageOnScreen() {
        let messages = [message(1), message(2, .patient), message(3)]
        XCTAssertNil(visibleReadTarget(visible: nil, messages: messages, showsNewest: true, resumed: true))
        XCTAssertNil(visibleReadTarget(visible: [1, 2, 3], messages: messages, showsNewest: true, resumed: false))
        XCTAssertEqual(visibleReadTarget(visible: [1, 2], messages: messages, showsNewest: true, resumed: true), 2)
        XCTAssertEqual(
            visibleReadTarget(visible: [1, 2, 3], messages: messages, showsNewest: false, resumed: true),
            2,
            "the newest message is not on screen while the list says so, even if its row is still composed"
        )
        XCTAssertEqual(visibleReadTarget(visible: [3], messages: messages, showsNewest: true, resumed: true), 3)
        XCTAssertNil(visibleReadTarget(visible: [], messages: messages, showsNewest: true, resumed: true))
        XCTAssertNil(visibleReadTarget(visible: [9], messages: messages, showsNewest: true, resumed: true))
    }
}

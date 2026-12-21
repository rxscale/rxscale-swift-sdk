import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// What the chat screen shows; its raw value names it in the identifier `rx_chat_state_<state>`.
enum ChatPhase: String, CaseIterable, Equatable, Sendable {
    /// Until the first read arrives.
    case loading

    /// The conversation, with messages.
    case ready

    /// The conversation, without messages yet.
    case empty

    /// The first read failed for the connection; the screen reads again by itself.
    case offline

    /// The first read failed otherwise, or the chat failed in a way that trying again may fix: the
    /// screen tries again by itself.
    case loadFailed = "load_failed"

    /// Chat was switched off for the organisation while the chat was open, or the conversation does
    /// not exist.
    case unavailable

    /// The patient's access was refused: the invites (also for an organisation without chat), or the
    /// session.
    case unauthorized

    /// The screen offers "Try again".
    var offersRetry: Bool {
        self == .offline || self == .loadFailed || self == .unauthorized
    }

    /// The screen shows the conversation and the composer.
    var showsConversation: Bool {
        self == .ready || self == .empty
    }
}

/// The chat screen's state.
struct ChatScreenState: Equatable {
    var phase: ChatPhase
    var messages: [ChatMessage] = []

    /// A read failed while the conversation is shown; the next one follows by itself.
    var reconnecting = false

    /// The doctor is typing, shown only with the conversation.
    var doctorTyping = false
}

/// The screen's state for the client's `snapshot` (`nil` before the first one) and the doctor's
/// typing.
func chatScreenState(_ snapshot: ChatSnapshot?, doctorTyping: Bool) -> ChatScreenState {
    let phase: ChatPhase
    if let failure = snapshot?.failure {
        switch failure {
        case .unauthorized:
            phase = .unauthorized
        case .featureUnavailable, .notFound:
            phase = .unavailable
        default:
            phase = .loadFailed
        }
    } else if let messages = snapshot?.messages {
        phase = messages.isEmpty ? .empty : .ready
    } else if let readError = snapshot?.readError {
        switch readError {
        case .network, .timeout:
            phase = .offline
        default:
            phase = .loadFailed
        }
    } else {
        phase = .loading
    }
    return ChatScreenState(
        phase: phase,
        messages: phase.showsConversation ? (snapshot?.messages ?? []) : [],
        reconnecting: phase.showsConversation && snapshot?.readError != nil,
        doctorTyping: phase.showsConversation && doctorTyping
    )
}

/// A calendar day: the date of a day separator.
struct ChatDay: Equatable, Hashable, Comparable {
    let year: Int
    let month: Int
    let day: Int

    static func < (lhs: ChatDay, rhs: ChatDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// `2027-01-15`.
    var text: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// One row of the message list: a day's separator, or a message.
enum ChatRow: Equatable {
    case day(ChatDay)
    case message(ChatMessage)

    /// Stable across reads, so the list keeps its place: a message keeps its key when it is sent.
    /// Unique in a list from `chatRows`: a day comes at most once, and a message's key and a day's
    /// key differ in their first word.
    var key: String {
        switch self {
        case .day(let day):
            return "day " + day.text
        case .message(let message):
            return chatMessageKey(message)
        }
    }
}

/// `sent <client uuid>` for a message this device sent, `uid <uid>` for the others.
func chatMessageKey(_ message: ChatMessage) -> String {
    if let uuid = message.clientMessageUuid {
        return "sent " + uuid
    }
    return "uid " + (message.uid ?? "")
}

/// `messages` in their order, with a `.day` before the first message of each day of `calendar`.
/// The days only go forward: a message dated before the last day shown (a message not sent yet,
/// dated by the device's clock and kept at the end) joins that day, so no day comes twice.
func chatRows(_ messages: [ChatMessage], calendar: Calendar) -> [ChatRow] {
    var rows: [ChatRow] = []
    var shown: ChatDay?
    for message in messages {
        let day = chatDay(of: message.createdAt, calendar: calendar)
        if let last = shown, day <= last {
            rows.append(.message(message))
            continue
        }
        rows.append(.day(day))
        shown = day
        rows.append(.message(message))
    }
    return rows
}

/// The day of `date` in `calendar`'s time zone.
func chatDay(of date: Date, calendar: Calendar) -> ChatDay {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    return ChatDay(year: components.year ?? 0, month: components.month ?? 0, day: components.day ?? 0)
}

/// What the composer allows for `text`: sending it, and whether it says the text is too long.
struct ComposerState: Equatable {
    let canSend: Bool
    let tooLong: Bool
}

func composerState(_ text: String) -> ComposerState {
    let length = messageLength(trimMessage(text))
    return ComposerState(canSend: (1...maxMessageLength).contains(length), tooLong: length > maxMessageLength)
}

/// What VoiceOver announces: the newest message from someone other than the patient that arrived
/// after the screen first showed the conversation (`firstShown`, the uids it showed then). `nil`
/// before one arrives, and when that message is deleted: the one before is not announced again.
func announcement(_ messages: [ChatMessage], firstShown: Set<String>) -> ChatMessage? {
    guard let newest = messages.last(where: { message in
        guard message.sender != .patient, let uid = message.uid else {
            return false
        }
        return !firstShown.contains(uid)
    }) else {
        return nil
    }
    return newest.isDeleted ? nil : newest
}

/// How the screen writes times and days: in the device's time zone, and in the locale's format,
/// with the hours as the device is set (24 hours or 12).
struct ChatTimes {
    let calendar: Calendar
    private let timeFormatter: DateFormatter
    private let dayFormatter: DateFormatter

    init(locale: Locale, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        self.calendar = calendar
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = timeZone
        // `j` is the hour as the locale writes it, which on iOS follows the device's 24-hour
        // setting; `m` the minutes.
        time.setLocalizedDateFormatFromTemplate("jm")
        self.timeFormatter = time
        let day = DateFormatter()
        day.locale = locale
        day.timeZone = timeZone
        day.dateStyle = .long
        day.timeStyle = .none
        self.dayFormatter = day
    }

    /// The device's locale and time zone now.
    static func current() -> ChatTimes {
        ChatTimes(locale: .autoupdatingCurrent, timeZone: .autoupdatingCurrent)
    }

    func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    /// "Today", "Yesterday" or the day's long date.
    func dayLabel(_ day: ChatDay, today: ChatDay, bundle: Bundle = chatBundle) -> String {
        if day == today {
            return chatText(.today, bundle: bundle)
        }
        if let todayDate = date(of: today),
           let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: todayDate),
           chatDay(of: yesterdayDate, calendar: calendar) == day {
            return chatText(.yesterday, bundle: bundle)
        }
        guard let date = date(of: day) else {
            return day.text
        }
        return dayFormatter.string(from: date)
    }

    /// Noon of `day`, so a day's date is the same in every reading of it.
    private func date(of day: ChatDay) -> Date? {
        calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
    }
}

/// How one message reads: who wrote it, its time (or that it is being sent or was not sent), its
/// text (or the placeholder), and the description VoiceOver reads.
struct ChatMessageText: Equatable {
    let sender: String
    let status: String
    let text: String
    let textIdentifier: String
    let description: String

    /// Whether the text is a placeholder: deleted, or not shown.
    let isPlaceholder: Bool
}

func chatMessageText(_ message: ChatMessage, times: ChatTimes, bundle: Bundle = chatBundle) -> ChatMessageText {
    let status: String
    switch message.delivery {
    case .sent:
        status = times.time(message.createdAt)
    case .sending:
        status = chatText(.sending, bundle: bundle)
    case .failed:
        status = chatText(.notSent, bundle: bundle)
    }
    let text: String
    let identifier: String
    if message.isDeleted {
        text = chatText(.deleted, bundle: bundle)
        identifier = ChatIdentifier.messageDeleted
    } else if message.body.isEmpty {
        text = chatText(.textUnavailable, bundle: bundle)
        identifier = ChatIdentifier.messageUnavailable
    } else {
        text = message.body
        identifier = ChatIdentifier.messageText
    }
    let sender: String
    switch message.sender {
    case .patient:
        sender = chatText(.senderPatient, bundle: bundle)
    case .doctor:
        sender = chatText(.senderDoctor, bundle: bundle)
    case .other:
        // Not attributed to the doctor: the SDK does not know who wrote it.
        sender = chatText(.senderOther, bundle: bundle)
    }
    return ChatMessageText(
        sender: sender,
        status: status,
        text: text,
        textIdentifier: identifier,
        description: messageDescriptionText(sender: sender, status: status, text: text, bundle: bundle),
        isPlaceholder: message.isDeleted || message.body.isEmpty
    )
}

/// The newest sequence the screen may mark as read.
///
/// `visible` is the sequence numbers of message rows the list says are on screen, or `nil` until
/// the view has reported. A sequence the list has not reached is not in that set. While
/// `showsNewest` is false the newest message held in `messages` is left out, even if a row for it
/// is still composed. Nothing is marked while `resumed` is false.
func visibleReadTarget(visible: Set<Int>?, messages: [ChatMessage], showsNewest: Bool, resumed: Bool) -> Int? {
    guard resumed, let visible else {
        return nil
    }
    let shown = messages.compactMap { $0.sequenceNumber }
    guard let heldNewest = shown.max() else {
        return nil
    }
    return shown.filter { sequence in
        visible.contains(sequence) && (showsNewest || sequence != heldNewest)
    }.max()
}

import Foundation

/// The texts of the chat screen, by their keys in the `Chat` strings table (English and German):
/// the names of the Android module's strings without `rx_chat_`.
enum ChatString: String, CaseIterable, Hashable {
    case title
    case loading
    case empty
    case offline
    case offlineMessage = "offline_message"
    case loadFailed = "load_failed"
    case loadFailedMessage = "load_failed_message"
    case unavailable
    case unavailableMessage = "unavailable_message"
    case unauthorized
    case unauthorizedMessage = "unauthorized_message"
    case tryAgain = "try_again"
    case reconnecting
    case typing
    case inputLabel = "input_label"
    case send
    case tooLong = "too_long"
    case sending
    case notSent = "not_sent"
    case sendAgain = "send_again"
    case deleted
    case textUnavailable = "text_unavailable"
    case today
    case yesterday
    case senderPatient = "sender_patient"
    case senderDoctor = "sender_doctor"
    case senderOther = "sender_other"
    case messageDescription = "message_description"
}

/// The bundle with the module's resources: the strings.
let chatBundle: Bundle = .module

private let chatTable = "Chat"

/// `text` in the app's language, when the module has it, otherwise in English.
func chatText(_ text: ChatString, bundle: Bundle = chatBundle) -> String {
    bundle.localizedString(forKey: text.rawValue, value: nil, table: chatTable)
}

/// What VoiceOver reads for one message: "<sender>, <time or status>: <text or placeholder>".
func messageDescriptionText(sender: String, status: String, text: String, bundle: Bundle = chatBundle) -> String {
    String(format: chatText(.messageDescription, bundle: bundle), sender, status, text)
}

/// The screen's accessibility identifiers, a stable contract for UI automation: the same names as
/// the Android screen's test tags. The screen's content below its header carries the identifier of
/// its state, `rx_chat_state_<state>`, on an element of its own.
enum ChatIdentifier {
    static let logo = "rx_chat_logo"
    static let title = "rx_chat_title"
    static let status = "rx_chat_status"
    static let statusDetail = "rx_chat_status_detail"
    static let tryAgain = "rx_chat_try_again"
    static let messages = "rx_chat_messages"
    static let empty = "rx_chat_empty"
    static let day = "rx_chat_day"
    static let message = "rx_chat_message"
    static let messageText = "rx_chat_message_text"
    static let messageDeleted = "rx_chat_message_deleted"
    static let messageUnavailable = "rx_chat_message_unavailable"
    static let messageTime = "rx_chat_message_time"
    static let messageSending = "rx_chat_message_sending"
    static let messageFailed = "rx_chat_message_failed"
    static let sendAgain = "rx_chat_send_again"
    static let reconnecting = "rx_chat_reconnecting"
    static let typing = "rx_chat_typing"
    static let input = "rx_chat_input"
    static let send = "rx_chat_send"
    static let tooLong = "rx_chat_too_long"
    static let messageSender = "rx_chat_message_sender"

    /// Every element identifier, in the order of the README.
    static let all: [String] = [
        logo, title, status, statusDetail, tryAgain, messages, empty, day, message, messageText,
        messageDeleted, messageUnavailable, messageTime, messageSending, messageFailed, sendAgain,
        reconnecting, typing, input, send, tooLong, messageSender,
    ]

    static func state(_ phase: ChatPhase) -> String {
        "rx_chat_state_" + phase.rawValue
    }
}

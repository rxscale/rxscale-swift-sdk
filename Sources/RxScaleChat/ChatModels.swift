import Foundation

/// An open chat: the conversation of `conversationUid`, and when the SDK's access to it ends,
/// `expiresAt`. Before then the SDK opens it again by itself, with a new invite from your
/// `RxScaleConfiguration.chatTokenProvider`.
public struct ChatSession: Equatable, Hashable, Sendable {
    public var conversationUid: String
    public var expiresAt: Date

    public init(conversationUid: String, expiresAt: Date) {
        self.conversationUid = conversationUid
        self.expiresAt = expiresAt
    }
}

/// Who wrote a `ChatMessage`.
public enum ChatSender: Equatable, Hashable, Sendable {
    /// The patient, on this device or another one.
    case patient

    /// The doctor.
    case doctor

    /// Someone other than the patient whom this SDK version does not name, for example a kind of
    /// sender the API adds after this version. Show such a message on the doctor's side, without
    /// naming the doctor.
    case other
}

/// Where a `ChatMessage` stands.
public enum ChatDelivery: Equatable, Hashable, Sendable {
    /// Written on this device and being sent.
    case sending

    /// Accepted by the API; every message of the conversation's list is sent.
    case sent

    /// Written on this device, but not sent: `ChatClient.retry(_:message:)` sends it again.
    case failed
}

/// One message of a conversation.
///
/// Its `description`, `debugDescription` and mirror show `<redacted>` instead of the text: it is
/// the patient's or the doctor's words.
public struct ChatMessage: Equatable, Hashable, Sendable {
    /// The API's uid; `nil` while the message is `.sending` or `.failed`.
    public var uid: String?

    /// Its place in the conversation, counting up from 1; `nil` while it has no `uid`.
    public var sequenceNumber: Int?

    public var sender: ChatSender

    /// The text. A deleted message keeps its place with an empty body and `isDeleted`. A message
    /// whose text the API cannot return, and one of a kind this SDK version cannot show (anything
    /// but text), have an empty body without `isDeleted`.
    public var body: String

    public var isDeleted: Bool

    /// When the API accepted it, or when it was written on this device while it is not sent.
    public var createdAt: Date

    /// The id this device gave a message it sent, which makes sending it again safe; `nil` for the
    /// other messages.
    public var clientMessageUuid: String?

    public var delivery: ChatDelivery

    public init(
        uid: String?,
        sequenceNumber: Int?,
        sender: ChatSender,
        body: String,
        isDeleted: Bool,
        createdAt: Date,
        clientMessageUuid: String?,
        delivery: ChatDelivery
    ) {
        self.uid = uid
        self.sequenceNumber = sequenceNumber
        self.sender = sender
        self.body = body
        self.isDeleted = isDeleted
        self.createdAt = createdAt
        self.clientMessageUuid = clientMessageUuid
        self.delivery = delivery
    }
}

extension ChatMessage: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let fields: [String] = [
            "uid: \(quoted(uid))",
            "sequenceNumber: \(described(sequenceNumber))",
            "sender: \(sender)",
            "body: \(redactedBody(body))",
            "isDeleted: \(isDeleted)",
            "createdAt: \(createdAt)",
            "clientMessageUuid: \(quoted(clientMessageUuid))",
            "delivery: \(delivery)",
        ]
        return "ChatMessage(" + fields.joined(separator: ", ") + ")"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "uid": uid as Any,
                "sequenceNumber": sequenceNumber as Any,
                "sender": sender,
                "body": redactedBody(body),
                "isDeleted": isDeleted,
                "createdAt": createdAt,
                "clientMessageUuid": clientMessageUuid as Any,
                "delivery": delivery,
            ],
            displayStyle: .struct
        )
    }
}

/// `text` in quotes, or `nil`.
private func quoted(_ text: String?) -> String {
    guard let text = text else {
        return "nil"
    }
    return String(reflecting: text)
}

/// The value as `print` shows it, or `nil`.
private func described<Value>(_ value: Value?) -> String {
    guard let value = value else {
        return "nil"
    }
    return String(describing: value)
}

/// `<redacted>` for a text, `""` for an empty one.
private func redactedBody(_ body: String) -> String {
    body.isEmpty ? "\"\"" : "<redacted>"
}

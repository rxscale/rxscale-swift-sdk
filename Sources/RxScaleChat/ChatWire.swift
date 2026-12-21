import Foundation

/// The answer of `POST /v1/patient/chat/token/redeem`.
struct RedeemedWire: Decodable {
    let sessionToken: String
    let conversationUid: String

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case conversationUid = "conversation_uid"
    }
}

/// The `message_type` of a text message, the only kind this SDK version shows.
private let textMessageType = "TEXT"

/// One message of `GET …/messages`.
struct MessageWire: Decodable {
    let uid: String
    let sequenceNumber: Int
    let senderType: String
    let messageType: String?
    let isDeleted: Bool
    let createdAt: Int64
    let body: String

    enum CodingKeys: String, CodingKey {
        case uid
        case sequenceNumber = "sequence_number"
        case senderType = "sender_type"
        case messageType = "message_type"
        case isDeleted = "is_deleted"
        case createdAt = "created_at"
        case body
    }

    /// The message. A sender the SDK does not know is `.other`, and a message that is not text has
    /// no body: the screen shows that it cannot be shown.
    func model() -> ChatMessage {
        let sender: ChatSender
        switch senderType {
        case "PATIENT":
            sender = .patient
        case "DOCTOR":
            sender = .doctor
        default:
            sender = .other
        }
        let isText = messageType == nil || messageType == textMessageType
        return ChatMessage(
            uid: uid,
            sequenceNumber: sequenceNumber,
            sender: sender,
            body: isDeleted || !isText ? "" : body,
            isDeleted: isDeleted,
            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
            clientMessageUuid: nil,
            delivery: .sent
        )
    }
}

/// The answer of `POST …/messages`: the message, a new one or the one the API took before.
struct AcceptedWire: Decodable {
    let uid: String
    let sequenceNumber: Int
    let clientMessageUuid: String
    let createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case uid
        case sequenceNumber = "sequence_number"
        case clientMessageUuid = "client_message_uuid"
        case createdAt = "created_at"
    }
}

/// The answer of `GET …/typing`.
struct TypingWire: Decodable {
    let typing: Bool
    let pollIntervalMs: Int64

    enum CodingKeys: String, CodingKey {
        case typing
        case pollIntervalMs = "poll_interval_ms"
    }
}

/// The body of `POST /v1/patient/chat/token/redeem`.
struct RedeemBody: Encodable {
    let token: String
}

/// The body of `POST …/messages`.
struct SendBody: Encodable {
    let clientMessageUuid: String
    let body: String

    enum CodingKeys: String, CodingKey {
        case clientMessageUuid = "client_message_uuid"
        case body
    }
}

/// The body of `POST …/read`.
struct ReadBody: Encodable {
    let upToSequence: Int

    enum CodingKeys: String, CodingKey {
        case upToSequence = "up_to_sequence"
    }
}

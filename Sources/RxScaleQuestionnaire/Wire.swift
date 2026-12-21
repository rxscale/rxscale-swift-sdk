import Foundation

/// `GET /v4/anamnesis/questionnaires/{questionnaire_id}`. Unknown fields are ignored.
struct QuestionnaireWire: Decodable {
    let model: [String: RxJSON]
    let theme: [String: RxJSON]?
    let type: String
    let identifier: String
    let version: String

    private enum CodingKeys: String, CodingKey {
        case model
        case theme
        case type
        case identifier
        case version
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode([String: RxJSON].self, forKey: .model)
        theme = try container.decodeIfPresent([String: RxJSON].self, forKey: .theme)
        type = try container.decode(String.self, forKey: .type)
        identifier = try container.decode(String.self, forKey: .identifier)
        // `version` may arrive as text or as a number, although the API documentation calls it an
        // integer: either is read as text. `null` and booleans are not the documented shape.
        switch try container.decode(RxJSON.self, forKey: .version) {
        case .string(let text):
            version = text
        case .number(let number):
            version = numberText(number)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "expected a text or a number"
            )
        }
    }

    var questionnaire: Questionnaire {
        Questionnaire(model: model, theme: theme, type: type, identifier: identifier, version: version)
    }
}

/// One item of `GET …/{questionnaire_id}/products`.
struct ProductWire: Decodable {
    let uid: String
    let displayName: String

    private enum CodingKeys: String, CodingKey {
        case uid
        case displayName = "display_name"
    }

    var product: QuestionnaireProduct {
        QuestionnaireProduct(uid: uid, displayName: displayName)
    }
}

/// The `201` of `POST …/{questionnaire_id}/submissions`.
struct SubmissionWire: Decodable {
    let uid: String
}

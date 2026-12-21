import Foundation

/// A questionnaire, as the API returns it.
///
/// Its `description`, `debugDescription` and mirror leave out `model` and `theme`: a model holds
/// the questionnaire's whole content, which has no place in a log.
public struct Questionnaire: Equatable, Hashable, Sendable {
    /// The SurveyJS model: pages, questions, logic and translations.
    public let model: [String: RxJSON]

    /// The SurveyJS theme from the questionnaire editor, or `nil` without one. On
    /// `RxQuestionnaireView` your app's colours and font are applied on top of it.
    public let theme: [String: RxJSON]?

    /// The questionnaire's type, as set in the RxScale admin.
    public let type: String

    /// The questionnaire's identifier, as set in the RxScale admin.
    public let identifier: String

    /// The questionnaire's version, as text.
    public let version: String

    public init(model: [String: RxJSON], theme: [String: RxJSON]?, type: String, identifier: String, version: String) {
        self.model = model
        self.theme = theme
        self.type = type
        self.identifier = identifier
        self.version = version
    }
}

extension Questionnaire: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "Questionnaire(model: <redacted>, theme: \(theme == nil ? "nil" : "<redacted>"), "
            + "type: \(String(reflecting: type)), identifier: \(String(reflecting: identifier)), "
            + "version: \(String(reflecting: version)))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "model": "<redacted>",
                "theme": theme == nil ? "nil" : "<redacted>",
                "type": type,
                "identifier": identifier,
                "version": version,
            ],
            displayStyle: .struct
        )
    }
}

/// A product of a questionnaire, which its product questions offer to the patient.
public struct QuestionnaireProduct: Equatable, Hashable, Sendable {
    public let uid: String
    public let displayName: String

    public init(uid: String, displayName: String) {
        self.uid = uid
        self.displayName = displayName
    }
}

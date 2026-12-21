import Foundation
@_spi(RxScaleInternal) import RxScaleCore

extension RxScale {
    /// The questionnaire client of this `RxScale`: one instance per `RxScale`.
    public var questionnaires: QuestionnaireClient {
        client(QuestionnaireClient.self) { rx in
            QuestionnaireClient(http: rx.http)
        }
    }
}

/// Reads questionnaires and their products and submits a patient's answers. Every call throws an
/// `RxError` when it fails, and `CancellationError` when the calling task is cancelled. The
/// questionnaire routes are public: no call needs a token.
///
/// An id that cannot be sent as one URL path segment (empty, `.`, `..`, or with `/` or `\`) names
/// no questionnaire: those calls fail with `RxError.notFound` without a request.
public final class QuestionnaireClient: Sendable {
    private static let base = "/v4/anamnesis/questionnaires"

    private let http: RxHttpClient

    init(http: RxHttpClient) {
        self.http = http
    }

    /// The questionnaire `id`: its SurveyJS model and theme, its type, identifier and version.
    public func questionnaire(id: String) async throws -> Questionnaire {
        let arguments = try Self.idArgument(id)
        let request = RxRequest(method: "GET", path: "\(Self.base)/{questionnaire_id}", pathArguments: arguments)
        return try await http.send(request).decode(QuestionnaireWire.self).questionnaire
    }

    /// The products of the questionnaire `questionnaireId`, which its product questions offer.
    public func products(questionnaireId: String) async throws -> [QuestionnaireProduct] {
        let arguments = try Self.idArgument(questionnaireId)
        let request = RxRequest(method: "GET", path: "\(Self.base)/{questionnaire_id}/products", pathArguments: arguments)
        return try await http.send(request).decode([ProductWire].self).map { $0.product }
    }

    /// Submits the patient's answers `data`, SurveyJS's answer object, to the questionnaire
    /// `questionnaireId` and returns the uid of the new anamnesis. Your backend links it to the
    /// patient or attaches it to an order.
    ///
    /// The API checks the answers against the questionnaire first. File and signature answers go as
    /// the data URLs SurveyJS keeps (`data:<type>;base64,…`); the API keeps those of the questions at
    /// the top level of `data` as files of the anamnesis.
    ///
    /// - Answers the server refuses fail with `RxError.validation(fields:messages:)`, without fields
    ///   or messages: the server's messages can quote answers, and answers never go into an error.
    /// - Answers larger than the server takes (32 MiB of request; about 24 MB of files, which grow
    ///   by a third as data URLs) fail with `RxError.validation` whose only message is the server's
    ///   `Request body too large`. The SDK does not send a body over 32 MiB less 64 KiB (UTF-8
    ///   bytes), which leaves room for the request's headers.
    /// - `RxError.server(status:)` with `502` means the check was not available; trying again can
    ///   succeed.
    /// - Every call creates an anamnesis, so a failed call is not repeated by the SDK. When its answer
    ///   was lost (`RxError.network`, `RxError.timeout`), one may have been created all the same.
    public func submit(questionnaireId: String, data: [String: RxJSON]) async throws -> String {
        let arguments = try Self.idArgument(questionnaireId)
        let body = submissionBody(data)
        if body.count > maxSubmissionBytes {
            throw answersTooLarge()
        }
        let response: RxResponse
        do {
            response = try await http.send(RxRequest(
                method: "POST",
                path: "\(Self.base)/{questionnaire_id}/submissions",
                pathArguments: arguments,
                body: RxRequestBody(data: body, contentType: "application/json")
            ))
        } catch let error as RxError {
            throw withoutServerText(error)
        }
        return try response.decode(SubmissionWire.self).uid
    }

    /// `id` as the `{questionnaire_id}` of a route. An id that cannot be one path segment names no
    /// questionnaire: `notFound`, as the server would say.
    private static func idArgument(_ id: String) throws -> [String: String] {
        guard isPathSegment(id) else {
            throw RxError.notFound
        }
        return ["questionnaire_id": id]
    }
}

/// The body of a submit, `{"data": <answers>}`, as it is sent.
func submissionBody(_ data: [String: RxJSON]) -> Data {
    Data(RxJSON.object(["data": .object(data)]).encodedBytes())
}

/// The largest request body the SDK sends, in UTF-8 bytes: 32 MiB less 64 KiB. The API refuses
/// requests over 32 MiB, and counts the whole request, headers included; a request just over that
/// can be refused without the API's JSON answer, so the SDK leaves room for the headers.
let maxSubmissionBytes = 32 * 1024 * 1024 - 64 * 1024

/// The `error` of the API's `413`, the one text of an API answer a submit error keeps.
let bodyTooLarge = "Request body too large"

/// What the server answers to answers larger than it takes.
func answersTooLarge() -> RxError {
    .validation(fields: [:], messages: [bodyTooLarge])
}

/// Whether `error` refuses the answers because they are larger than the API takes: the API's `413`
/// as the HTTP stack maps it, which `QuestionnaireClient.submit` also throws without sending
/// answers it knows are too large.
func isAnswersTooLarge(_ error: RxError?) -> Bool {
    guard case let .validation(fields, messages)? = error else {
        return false
    }
    return fields.isEmpty && messages == [bodyTooLarge]
}

/// The error of a failed submit without any text from the server's answer: a validator's message
/// can quote what the patient answered. The `413`'s fixed text quotes nothing and stays.
func withoutServerText(_ error: RxError) -> RxError {
    if isAnswersTooLarge(error) {
        return error
    }
    switch error {
    case .validation:
        return .validation(fields: [:], messages: [])
    case .conflict:
        return .conflict(message: "")
    case .unauthorized:
        return .unauthorized(code: nil)
    default:
        return error
    }
}

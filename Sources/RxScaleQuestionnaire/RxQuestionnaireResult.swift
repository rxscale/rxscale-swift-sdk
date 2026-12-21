import RxScaleCore

/// How `RxQuestionnaireView` ended. It reports exactly one result.
public enum RxQuestionnaireResult: Sendable {
    /// The API accepted the patient's answers as the anamnesis `anamnesisUid`. Your backend links
    /// it to the patient or attaches it to the order.
    case completed(anamnesisUid: String)

    /// The patient closed the questionnaire before sending it. Nothing was sent.
    case cancelled

    /// The questionnaire cannot be filled in: the error is why.
    ///
    /// - `RxError.notFound`: the questionnaire does not exist, or it is archived. An archived
    ///   questionnaire still loads and can be filled in; the server refuses its answers when they
    ///   are sent.
    /// - `RxError.server(status:)` with a `2xx` status: the questionnaire's model cannot be shown.
    /// - `RxError.featureUnavailable(feature:)` with `renderer`: the app cannot show the SDK's
    ///   questionnaire page, because the app was built without the package's resources (a new build
    ///   fixes that), or because WebKit could not set up the page's protections, its content rules.
    ///   Trying again on the screen fixes neither.
    ///
    /// Failures that trying again can fix, such as no connection, are not results: the screen
    /// offers to try again.
    case failed(RxError)
}

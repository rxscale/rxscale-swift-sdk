import RxScaleCore

/// What `RxStorefrontView` tells the app. Events carry nothing the patient entered, and no token.
public enum RxStorefrontEvent: Sendable {
    /// The patient confirmed their email address with the code.
    case verified

    /// The request was submitted: its tracking token is kept (`StorefrontClient.savedTrackingToken()`),
    /// and the payment page opens.
    case submitted

    /// The screen shows the request in `status`: once per state, the first one included.
    case statusChanged(StorefrontStatus)

    /// The flow cannot go on: the error is why.
    ///
    /// - `RxError.featureUnavailable(feature:)` with `storefront`: the configuration has no
    ///   storefront.
    /// - `RxError.featureUnavailable(feature:)` with `file_questions`: the storefront's questionnaire
    ///   asks for files or a signature, which the storefront cannot take. Change the questionnaire
    ///   in the RxScale admin.
    /// - `RxError.featureUnavailable(feature:)` with `renderer`: the questionnaire screen cannot show
    ///   the questionnaire in this app (see `RxQuestionnaireView`).
    /// - `RxError.notFound`: there is no storefront with this slug and publishable key.
    /// - `RxError.server(status:)` with a `2xx` status: the storefront's questionnaire cannot be
    ///   shown.
    /// - Anything else, such as `RxError.network` or `RxError.validation` for a storefront that
    ///   cannot take payments at the moment: the storefront could not be loaded, and the screen
    ///   offers to try again.
    ///
    /// Reported each time the storefront cannot be loaded.
    case failed(RxError)
}

import Foundation

/// The texts of the questionnaire screen, by their keys in the `Questionnaire` strings table
/// (English and German): the names of the Android module's strings without `rx_questionnaire_`.
enum QuestionnaireText: String, CaseIterable, Hashable {
    case close
    case progress
    case loading
    case submitting
    case sent
    case sentMessage = "sent_message"
    case loadFailed = "load_failed"
    case loadFailedNetworkMessage = "load_failed_network_message"
    case loadFailedMessage = "load_failed_message"
    case tryAgain = "try_again"
    case unavailable
    case unavailableMessage = "unavailable_message"
    case submitInvalid = "submit_invalid"
    case submitOffline = "submit_offline"
    case submitFailed = "submit_failed"
    case submitTooLarge = "submit_too_large"
}

/// The bundle with the module's resources: the strings and the renderer's copy.
let questionnaireBundle: Bundle = .module

private let questionnaireTable = "Questionnaire"

/// `text` in the app's language, when the module has it, otherwise in English.
func questionnaireText(_ text: QuestionnaireText, bundle: Bundle = questionnaireBundle) -> String {
    bundle.localizedString(forKey: text.rawValue, value: nil, table: questionnaireTable)
}

/// "Page `page` of `count`".
func questionnaireProgressText(page: Int, count: Int, bundle: Bundle = questionnaireBundle) -> String {
    String(format: questionnaireText(.progress, bundle: bundle), page, count)
}

/// The texts the page shows after a failed submit, from `bundle`.
func submitMessages(bundle: Bundle = questionnaireBundle) -> SubmitMessages {
    SubmitMessages(
        invalid: questionnaireText(.submitInvalid, bundle: bundle),
        offline: questionnaireText(.submitOffline, bundle: bundle),
        failed: questionnaireText(.submitFailed, bundle: bundle),
        tooLarge: questionnaireText(.submitTooLarge, bundle: bundle)
    )
}

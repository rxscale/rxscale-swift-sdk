import Foundation

/// The questionnaire screen's accessibility identifiers, a stable contract for UI automation
/// (XCUITest, Maestro): the names of the Android screen's test tags. The screen carries the
/// identifier of its state, `rx_questionnaire_state_<state>`. The questions are the page's, inside
/// `page`. They are spelled out rather than derived from the code's names, because automation
/// depends on them.
enum QuestionnaireIdentifier {
    static let logo = "rx_questionnaire_logo"
    static let close = "rx_questionnaire_close"
    static let progress = "rx_questionnaire_progress"
    static let page = "rx_questionnaire_page"
    static let status = "rx_questionnaire_status"
    static let message = "rx_questionnaire_message"
    static let retry = "rx_questionnaire_retry"

    static func state(_ phase: QuestionnairePhase) -> String {
        "rx_questionnaire_state_\(phase.rawValue)"
    }
}

/// What covers the page while it does not show the questionnaire.
enum QuestionnaireOverlay: Equatable {
    /// A spinner and `text`, which says what the screen waits for.
    case working(QuestionnaireText)
    /// The heading `title`, the line `message` below it, and "Try again" when `offersRetry`.
    case status(title: QuestionnaireText, message: QuestionnaireText, offersRetry: Bool)
    /// Nothing but the background: the patient closed the questionnaire.
    case blank
}

/// The overlay of `state`; `nil` while the page shows the questionnaire.
func questionnaireOverlay(_ state: QuestionnaireState) -> QuestionnaireOverlay? {
    switch state.phase {
    case .ready:
        return nil
    case .loading:
        return .working(.loading)
    case .submitting:
        return .working(.submitting)
    case .sent:
        return .status(title: .sent, message: .sentMessage, offersRetry: false)
    case .loadFailed:
        let message: QuestionnaireText = state.loadFailure == .network ? .loadFailedNetworkMessage : .loadFailedMessage
        return .status(title: .loadFailed, message: message, offersRetry: true)
    case .unavailable:
        return .status(title: .unavailable, message: .unavailableMessage, offersRetry: false)
    case .closed:
        return .blank
    }
}

/// The page's progress for the header, "Page `page` of `count`": only while the page shows the
/// questionnaire and has pages.
func questionnaireProgress(_ state: QuestionnaireState) -> (page: Int, count: Int)? {
    guard state.phase == .ready, state.pageCount > 0 else {
        return nil
    }
    return (min(state.pageIndex + 1, state.pageCount), state.pageCount)
}

/// What VoiceOver says when the screen changes: the overlay's status, or the page's progress.
func questionnaireAnnouncement(_ state: QuestionnaireState, bundle: Bundle = questionnaireBundle) -> String? {
    switch questionnaireOverlay(state) {
    case .working(let text)?:
        return questionnaireText(text, bundle: bundle)
    case .status(let title, _, _)?:
        return questionnaireText(title, bundle: bundle)
    case .blank?:
        return nil
    case nil:
        return questionnaireProgress(state).map { progress in
            questionnaireProgressText(page: progress.page, count: progress.count, bundle: bundle)
        }
    }
}

/// What a questionnaire screen shows, as SwiftUI's identity of the screen: a new one starts over.
enum QuestionnaireInstance: Hashable {
    case questionnaire(String)
    case model([String: RxJSON])
}

/// The questionnaire `id` and its products, read at the same time.
func loadContent(_ client: QuestionnaireClient, _ id: String) async throws -> QuestionnaireContent {
    async let questionnaire = client.questionnaire(id: id)
    async let products = client.products(questionnaireId: id)
    let read = try await questionnaire
    let offered = try await products
    return QuestionnaireContent(model: read.model, theme: read.theme, products: offered)
}

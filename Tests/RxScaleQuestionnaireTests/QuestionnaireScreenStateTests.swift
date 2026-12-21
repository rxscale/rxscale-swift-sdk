import Foundation
import XCTest
@testable import RxScaleQuestionnaire

/// The language bundles of the questionnaire module, for literal texts in English and German.
func questionnaireLanguage(_ code: String) throws -> Bundle {
    let path = try XCTUnwrap(questionnaireBundle.path(forResource: code, ofType: "lproj"), "\(code).lproj is in the bundle")
    return try XCTUnwrap(Bundle(path: path))
}

/// The screen's texts in English and German: the Android module's strings, literally.
final class QuestionnaireStringsTests: XCTestCase {
    private let english: [QuestionnaireText: String] = [
        .close: "Close",
        .progress: "Page %1$ld of %2$ld",
        .loading: "Loading the questionnaire …",
        .submitting: "Sending your answers …",
        .sent: "Your answers were sent",
        .sentMessage: "Thank you.",
        .loadFailed: "The questionnaire could not be loaded",
        .loadFailedNetworkMessage: "Check your connection and try again.",
        .loadFailedMessage: "Try again in a moment.",
        .tryAgain: "Try again",
        .unavailable: "This questionnaire is not available",
        .unavailableMessage: "Please try again later.",
        .submitInvalid: "Some answers were not accepted. Check your answers and send them again.",
        .submitOffline: "Your answers could not be sent. Check your connection and try again.",
        .submitFailed: "Your answers could not be sent. Try again in a moment.",
        .submitTooLarge: "The answers are too large to send. Use smaller files and send them again.",
    ]

    private let german: [QuestionnaireText: String] = [
        .close: "Schließen",
        .progress: "Seite %1$ld von %2$ld",
        .loading: "Der Fragebogen wird geladen …",
        .submitting: "Ihre Antworten werden gesendet …",
        .sent: "Ihre Antworten wurden gesendet",
        .sentMessage: "Vielen Dank.",
        .loadFailed: "Der Fragebogen konnte nicht geladen werden",
        .loadFailedNetworkMessage: "Prüfen Sie Ihre Verbindung und versuchen Sie es dann erneut.",
        .loadFailedMessage: "Versuchen Sie es gleich noch einmal.",
        .tryAgain: "Erneut versuchen",
        .unavailable: "Dieser Fragebogen ist nicht verfügbar",
        .unavailableMessage: "Bitte versuchen Sie es später erneut.",
        .submitInvalid: "Einige Antworten wurden nicht angenommen. Prüfen Sie Ihre Antworten und senden Sie sie erneut.",
        .submitOffline: "Ihre Antworten konnten nicht gesendet werden. Prüfen Sie Ihre Verbindung und versuchen Sie es dann erneut.",
        .submitFailed: "Ihre Antworten konnten nicht gesendet werden. Versuchen Sie es gleich noch einmal.",
        .submitTooLarge: "Die Antworten sind zu groß zum Senden. Verwenden Sie kleinere Dateien und senden Sie sie erneut.",
    ]

    func testEveryTextIsInEnglish() throws {
        let bundle = try questionnaireLanguage("en")
        XCTAssertEqual(english.count, QuestionnaireText.allCases.count)
        for text in QuestionnaireText.allCases {
            XCTAssertEqual(questionnaireText(text, bundle: bundle), english[text], text.rawValue)
        }
        XCTAssertEqual(questionnaireProgressText(page: 2, count: 5, bundle: bundle), "Page 2 of 5")
    }

    func testEveryTextIsInGerman() throws {
        let bundle = try questionnaireLanguage("de")
        XCTAssertEqual(german.count, QuestionnaireText.allCases.count)
        for text in QuestionnaireText.allCases {
            XCTAssertEqual(questionnaireText(text, bundle: bundle), german[text], text.rawValue)
        }
        XCTAssertEqual(questionnaireProgressText(page: 2, count: 5, bundle: bundle), "Seite 2 von 5")
    }

    func testTheStringsFilesHoldExactlyTheScreensTexts() throws {
        let keys = Set(QuestionnaireText.allCases.map { $0.rawValue })
        XCTAssertEqual(keys.count, 16)
        for code in ["en", "de"] {
            let bundle = try questionnaireLanguage(code)
            let path = try XCTUnwrap(bundle.path(forResource: "Questionnaire", ofType: "strings"), code)
            let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String], code)
            XCTAssertEqual(Set(table.keys), keys, code)
        }
    }

    func testTheSubmitTextsAreTheOnesThePageShows() throws {
        let bundle = try questionnaireLanguage("en")
        XCTAssertEqual(
            submitMessages(bundle: bundle),
            SubmitMessages(
                invalid: "Some answers were not accepted. Check your answers and send them again.",
                offline: "Your answers could not be sent. Check your connection and try again.",
                failed: "Your answers could not be sent. Try again in a moment.",
                tooLarge: "The answers are too large to send. Use smaller files and send them again."
            )
        )
    }
}

/// The screen's accessibility identifiers are a contract for UI automation, the same names as the
/// Android screen's test tags, so the tests spell each one out.
final class QuestionnaireIdentifierTests: XCTestCase {
    private let elements = [
        "rx_questionnaire_logo",
        "rx_questionnaire_close",
        "rx_questionnaire_progress",
        "rx_questionnaire_page",
        "rx_questionnaire_status",
        "rx_questionnaire_message",
        "rx_questionnaire_retry",
    ]
    private let states = ["loading", "ready", "submitting", "sent", "load_failed", "unavailable", "closed"]

    func testEachStateHasItsIdentifier() {
        XCTAssertEqual(QuestionnairePhase.allCases.map { QuestionnaireIdentifier.state($0) }, states.map { "rx_questionnaire_state_\($0)" })
    }

    func testTheElementIdentifiers() {
        XCTAssertEqual(
            [
                QuestionnaireIdentifier.logo,
                QuestionnaireIdentifier.close,
                QuestionnaireIdentifier.progress,
                QuestionnaireIdentifier.page,
                QuestionnaireIdentifier.status,
                QuestionnaireIdentifier.message,
                QuestionnaireIdentifier.retry,
            ],
            elements
        )
    }

    /// The README lists the identifiers apps automate with: every one the screen has, and no other.
    func testTheReadmeListsEveryIdentifierAndNoOther() throws {
        // Tests/RxScaleQuestionnaireTests/<this file> → the package's README.md, three folders up.
        let readmeURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let readme = try String(contentsOf: readmeURL, encoding: .utf8)
        let start = try XCTUnwrap(
            readme.range(of: "For UI automation, the questionnaire screen's accessibility identifiers"),
            "the README's paragraph on the questionnaire's identifiers"
        )
        let rest = readme[start.lowerBound...]
        let paragraph = rest.range(of: "\n\n").map { rest[..<$0.lowerBound] } ?? rest
        let pattern = try NSRegularExpression(pattern: "`(rx_questionnaire_[a-z_]+)`")
        let text = String(paragraph)
        let documented = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
        XCTAssertEqual(documented, Set(elements))
        XCTAssertTrue(text.contains("`rx_questionnaire_state_<state>`"), text)
        for state in states {
            XCTAssertTrue(text.contains("`\(state)`"), "state \(state)")
        }
    }
}

/// What the screen shows in each state, tested as view state rather than as images: the overlay
/// over the page, the header's progress and "Close", and whether the screen holds the app's
/// navigation.
final class QuestionnaireScreenStateTests: XCTestCase {
    func testTheOverlayOfEachState() {
        XCTAssertNil(questionnaireOverlay(QuestionnaireState(phase: .ready, pageIndex: 0, pageCount: 2)), "the page shows the questions")
        XCTAssertEqual(questionnaireOverlay(QuestionnaireState(phase: .loading)), .working(.loading))
        XCTAssertEqual(questionnaireOverlay(QuestionnaireState(phase: .submitting)), .working(.submitting))
        XCTAssertEqual(
            questionnaireOverlay(QuestionnaireState(phase: .sent)),
            .status(title: .sent, message: .sentMessage, offersRetry: false)
        )
        XCTAssertEqual(
            questionnaireOverlay(QuestionnaireState(phase: .loadFailed, loadFailure: .network)),
            .status(title: .loadFailed, message: .loadFailedNetworkMessage, offersRetry: true)
        )
        XCTAssertEqual(
            questionnaireOverlay(QuestionnaireState(phase: .loadFailed, loadFailure: .other)),
            .status(title: .loadFailed, message: .loadFailedMessage, offersRetry: true)
        )
        XCTAssertEqual(
            questionnaireOverlay(QuestionnaireState(phase: .unavailable)),
            .status(title: .unavailable, message: .unavailableMessage, offersRetry: false)
        )
        XCTAssertEqual(questionnaireOverlay(QuestionnaireState(phase: .closed)), .blank)
    }

    func testCloseIsOfferedOnlyBeforeTheAnswersAreOnTheirWay() {
        let offered = QuestionnairePhase.allCases.filter { QuestionnaireState(phase: $0).canClose }
        XCTAssertEqual(offered, [.loading, .ready, .loadFailed])
    }

    func testTheScreenHoldsTheNavigationOnlyWhileTheAnswersAreOnTheirWay() {
        let holding = QuestionnairePhase.allCases.filter { QuestionnaireState(phase: $0).holdsNavigation }
        XCTAssertEqual(holding, [.submitting])
    }

    func testTheProgressShowsOnlyWhileThePageShowsItsPages() {
        let progress = questionnaireProgress(QuestionnaireState(phase: .ready, pageIndex: 1, pageCount: 4))
        XCTAssertEqual(progress?.page, 2)
        XCTAssertEqual(progress?.count, 4)
        XCTAssertNil(questionnaireProgress(QuestionnaireState(phase: .ready, pageIndex: 0, pageCount: 0)), "nothing to show")
        XCTAssertNil(questionnaireProgress(QuestionnaireState(phase: .submitting, pageIndex: 1, pageCount: 4)))
        let past = questionnaireProgress(QuestionnaireState(phase: .ready, pageIndex: 7, pageCount: 4))
        XCTAssertEqual(past?.page, 4, "never past the last page")
    }

    func testVoiceOverHearsTheStatusOrTheProgress() throws {
        let bundle = try questionnaireLanguage("en")
        XCTAssertEqual(questionnaireAnnouncement(QuestionnaireState(phase: .loading), bundle: bundle), "Loading the questionnaire …")
        XCTAssertEqual(questionnaireAnnouncement(QuestionnaireState(phase: .submitting), bundle: bundle), "Sending your answers …")
        XCTAssertEqual(questionnaireAnnouncement(QuestionnaireState(phase: .sent), bundle: bundle), "Your answers were sent")
        XCTAssertEqual(
            questionnaireAnnouncement(QuestionnaireState(phase: .ready, pageIndex: 0, pageCount: 2), bundle: bundle),
            "Page 1 of 2"
        )
        XCTAssertNil(questionnaireAnnouncement(QuestionnaireState(phase: .closed), bundle: bundle))
    }

    func testAnotherQuestionnaireOrModelIsAnotherScreenAndAnEqualOneTheSame() {
        let model: [String: RxJSON] = ["title": .string("Example questionnaire")]
        XCTAssertEqual(QuestionnaireInstance.model(model), QuestionnaireInstance.model(["title": .string("Example questionnaire")]))
        XCTAssertNotEqual(QuestionnaireInstance.model(model), QuestionnaireInstance.model(["title": .string("Another questionnaire")]))
        XCTAssertNotEqual(QuestionnaireInstance.questionnaire("questionnaire-0001"), QuestionnaireInstance.questionnaire("questionnaire-0002"))
    }
}

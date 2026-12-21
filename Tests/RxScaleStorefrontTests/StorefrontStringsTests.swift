import Foundation
import XCTest
@testable import RxScaleStorefront

/// The flow's texts in English and German: the Android module's strings, literally.
final class StorefrontStringsTests: XCTestCase {
    private let english: [StorefrontText: String] = [
        .back: "Back",
        .continueButton: "Continue",
        .tryAgain: "Try again",
        .loading: "Loading the storefront…",
        .loadFailed: "The storefront could not be loaded",
        .loadFailedOffline: "Check your connection and try again.",
        .loadFailedServer: "Try again in a moment.",
        .loadFailedCannotPay: "This storefront cannot take requests right now. Try again later.",
        .unavailable: "This storefront is not available",
        .unavailableMessage: "Requests cannot be made here at the moment.",
        .refusedMessage: "Its questionnaire cannot be answered in this app.",
        .emailTitle: "Your email address",
        .emailText: "We send you a code to confirm your address. Your request is filed under it.",
        .emailLabel: "Email address",
        .sendCode: "Send code",
        .codeTitle: "Enter the code",
        .codeText: "We sent a 6-digit code to %1$@. It is valid for 15 minutes.",
        .codeLabel: "6-digit code",
        .confirm: "Confirm",
        .resend: "Send a new code",
        .questionnaireTitle: "Questionnaire",
        .detailsTitle: "Your details",
        .detailsText: "The storefront needs these details for your request.",
        .dateHint: "As DD.MM.YYYY or YYYY-MM-DD",
        .addressTitle: "Address and pharmacy",
        .addressText: "Your home address, so that the pharmacy knows who the prescription belongs to.",
        .firstName: "First name",
        .lastName: "Last name",
        .street: "Street",
        .houseNumber: "House number",
        .zipCode: "Postcode",
        .city: "City",
        .country: "Country code, for example DE",
        .pharmacyEmail: "Your pharmacy's email address",
        .pharmacyText: "The signed prescription is sent to this address. Check it carefully: if it is wrong, the prescription may not reach your pharmacy.",
        .reviewTitle: "Before you pay",
        .reviewText: "You pay for a doctor's review of your request. The doctor decides whether to prescribe; a decline is a possible outcome.",
        .fee: "Review fee: %1$@",
        .testMode: "Test mode: no money is taken.",
        .requiredMark: "(required)",
        .pay: "Pay %1$@",
        .paymentTitle: "Complete the payment",
        .paymentText: "The payment page opens in your browser. When you have paid, close it to come back here.",
        .openPayment: "Open the payment page again",
        .statusTitle: "Your request",
        .statusChecking: "Checking your request…",
        .statusAwaitingPayment: "Waiting for your payment",
        .statusAwaitingPaymentDetail: "If you have just paid, this can take a few seconds.",
        .statusAwaitingPaymentOpenDetail: "If you have not paid yet, open the payment page again. If you have just paid, this can take a few seconds.",
        .statusPaymentFailed: "Your payment did not go through",
        .statusPaymentFailedDetail: "No money was taken, and your request was not sent for review. You can start a new request.",
        .statusAwaitingReview: "Your payment has arrived",
        .statusAwaitingReviewDetail: "Your request is being passed to a doctor.",
        .statusInReview: "Your request is with a doctor",
        .statusInReviewDetail: "The outcome appears here. If a prescription is issued, your pharmacy contacts you.",
        .statusSigned: "A prescription has been sent to your pharmacy",
        .statusSignedDetail: "Your pharmacy contacts you about the medicine.",
        .statusDeclined: "No prescription was issued",
        .statusDeclinedDetail: "A doctor reviewed your request and decided not to prescribe. Nothing was sent to your pharmacy.",
        .statusRefunded: "Your review fee has been refunded",
        .statusRefundedDetail: "It can take a few days to reach your account.",
        .statusNeedsAttention: "Your request needs attention",
        .statusNeedsAttentionDetail: "Your payment arrived, but your request did not reach a doctor. Contact the storefront so that this can be sorted out.",
        .statusUnknown: "Your request is being processed",
        .statusUnknownDetail: "Check back here later.",
        .statusNotFound: "This request can no longer be shown",
        .statusNotFoundDetail: "Contact the storefront if you have questions about it.",
        .statusFailed: "The status could not be loaded",
        .statusFailedDetail: "Try again in a moment.",
        .statusStale: "The status could not be updated. It is checked again shortly.",
        .destination: "The prescription goes to %1$@",
        .destinationSent: "The prescription was sent to %1$@",
        .newRequest: "Start a new request",
        .noticeOffline: "No connection. Check it and try again.",
        .noticeServer: "Something went wrong. Try again in a moment.",
        .noticeRateLimited: "Too many attempts. Wait a minute and try again.",
        .noticeCodeSentAgain: "We sent you a new code. The earlier one no longer works.",
        .noticeConfirmationExpired: "Your confirmation has expired. Confirm your email address again.",
        .noticeRequestRefused: "Your request was not accepted. Check your entries and try again.",
        .noticeTooLarge: "Your answers are too long to send. Shorten them and try again.",
        .noticeCannotPay: "This storefront cannot take payments right now. Try again later.",
        .noticePaymentPageFailed: "The payment page could not be opened.",
        .problemRequired: "Fill in this field.",
        .problemEmail: "Enter a valid email address.",
        .problemCode: "Enter the 6-digit code.",
        .problemCodeRefused: "This code is wrong or has expired. Check it, or send a new code.",
        .problemNameTooShort: "Enter at least 2 characters.",
        .problemCountry: "Enter a two-letter country code, for example DE.",
        .problemDate: "Enter a date as DD.MM.YYYY or YYYY-MM-DD.",
        .problemTooYoung: "You must be at least 18 to make a request.",
        .problemOwnAddress: "Enter your pharmacy's address, not your own.",
        .problemNotConfirmed: "Confirm this to continue.",
        .problemNotAccepted: "This entry was not accepted. Check it.",
    ]

    private let german: [StorefrontText: String] = [
        .back: "Zurück",
        .continueButton: "Weiter",
        .tryAgain: "Erneut versuchen",
        .loading: "Der Shop wird geladen…",
        .loadFailed: "Der Shop konnte nicht geladen werden",
        .loadFailedOffline: "Prüfen Sie Ihre Verbindung und versuchen Sie es erneut.",
        .loadFailedServer: "Versuchen Sie es gleich noch einmal.",
        .loadFailedCannotPay: "Dieser Shop nimmt gerade keine Anfragen an. Versuchen Sie es später erneut.",
        .unavailable: "Dieser Shop ist nicht verfügbar",
        .unavailableMessage: "Hier können zurzeit keine Anfragen gestellt werden.",
        .refusedMessage: "Der Fragebogen dieses Shops kann in dieser App nicht beantwortet werden.",
        .emailTitle: "Ihre E-Mail-Adresse",
        .emailText: "Wir senden Ihnen einen Code, um Ihre Adresse zu bestätigen. Ihre Anfrage wird unter dieser Adresse geführt.",
        .emailLabel: "E-Mail-Adresse",
        .sendCode: "Code senden",
        .codeTitle: "Code eingeben",
        .codeText: "Wir haben einen 6-stelligen Code an %1$@ gesendet. Er ist 15 Minuten gültig.",
        .codeLabel: "6-stelliger Code",
        .confirm: "Bestätigen",
        .resend: "Neuen Code senden",
        .questionnaireTitle: "Fragebogen",
        .detailsTitle: "Ihre Angaben",
        .detailsText: "Der Shop benötigt diese Angaben für Ihre Anfrage.",
        .dateHint: "Als TT.MM.JJJJ oder JJJJ-MM-TT",
        .addressTitle: "Adresse und Apotheke",
        .addressText: "Ihre Wohnadresse, damit die Apotheke weiß, wem das Rezept gehört.",
        .firstName: "Vorname",
        .lastName: "Nachname",
        .street: "Straße",
        .houseNumber: "Hausnummer",
        .zipCode: "Postleitzahl",
        .city: "Ort",
        .country: "Ländercode, zum Beispiel DE",
        .pharmacyEmail: "E-Mail-Adresse Ihrer Apotheke",
        .pharmacyText: "Das unterschriebene Rezept wird an diese Adresse gesendet. Prüfen Sie sie sorgfältig: Ist sie falsch, erreicht das Rezept Ihre Apotheke womöglich nicht.",
        .reviewTitle: "Vor dem Bezahlen",
        .reviewText: "Sie bezahlen für die ärztliche Prüfung Ihrer Anfrage. Die Ärztin oder der Arzt entscheidet, ob ein Rezept ausgestellt wird; eine Ablehnung ist möglich.",
        .fee: "Prüfgebühr: %1$@",
        .testMode: "Testmodus: Es wird kein Geld abgebucht.",
        .requiredMark: "(erforderlich)",
        .pay: "%1$@ bezahlen",
        .paymentTitle: "Zahlung abschließen",
        .paymentText: "Die Zahlungsseite öffnet sich in Ihrem Browser. Schließen Sie sie nach dem Bezahlen, um hierher zurückzukehren.",
        .openPayment: "Zahlungsseite erneut öffnen",
        .statusTitle: "Ihre Anfrage",
        .statusChecking: "Der Status Ihrer Anfrage wird abgerufen…",
        .statusAwaitingPayment: "Warten auf Ihre Zahlung",
        .statusAwaitingPaymentDetail: "Wenn Sie gerade bezahlt haben, kann das einige Sekunden dauern.",
        .statusAwaitingPaymentOpenDetail: "Wenn Sie noch nicht bezahlt haben, öffnen Sie die Zahlungsseite erneut. Wenn Sie gerade bezahlt haben, kann das einige Sekunden dauern.",
        .statusPaymentFailed: "Ihre Zahlung wurde nicht abgeschlossen",
        .statusPaymentFailedDetail: "Es wurde kein Geld abgebucht, und Ihre Anfrage wurde nicht zur Prüfung gesendet. Sie können eine neue Anfrage stellen.",
        .statusAwaitingReview: "Ihre Zahlung ist eingegangen",
        .statusAwaitingReviewDetail: "Ihre Anfrage wird an eine Ärztin oder einen Arzt weitergegeben.",
        .statusInReview: "Ihre Anfrage liegt bei einer Ärztin oder einem Arzt",
        .statusInReviewDetail: "Das Ergebnis erscheint hier. Wird ein Rezept ausgestellt, meldet sich Ihre Apotheke bei Ihnen.",
        .statusSigned: "Ein Rezept wurde an Ihre Apotheke gesendet",
        .statusSignedDetail: "Ihre Apotheke meldet sich bei Ihnen wegen des Medikaments.",
        .statusDeclined: "Es wurde kein Rezept ausgestellt",
        .statusDeclinedDetail: "Eine Ärztin oder ein Arzt hat Ihre Anfrage geprüft und kein Rezept ausgestellt. An Ihre Apotheke wurde nichts gesendet.",
        .statusRefunded: "Ihre Prüfgebühr wurde erstattet",
        .statusRefundedDetail: "Bis das Geld auf Ihrem Konto ist, kann es einige Tage dauern.",
        .statusNeedsAttention: "Bei Ihrer Anfrage muss jemand nachsehen",
        .statusNeedsAttentionDetail: "Ihre Zahlung ist eingegangen, aber Ihre Anfrage hat keine Ärztin und keinen Arzt erreicht. Wenden Sie sich an den Shop, damit dies geklärt werden kann.",
        .statusUnknown: "Ihre Anfrage wird bearbeitet",
        .statusUnknownDetail: "Schauen Sie später wieder hier vorbei.",
        .statusNotFound: "Diese Anfrage kann nicht mehr angezeigt werden",
        .statusNotFoundDetail: "Wenden Sie sich bei Fragen dazu an den Shop.",
        .statusFailed: "Der Status konnte nicht geladen werden",
        .statusFailedDetail: "Versuchen Sie es gleich noch einmal.",
        .statusStale: "Der Status konnte nicht aktualisiert werden. Er wird gleich erneut abgerufen.",
        .destination: "Das Rezept geht an %1$@",
        .destinationSent: "Das Rezept wurde an %1$@ gesendet",
        .newRequest: "Neue Anfrage stellen",
        .noticeOffline: "Keine Verbindung. Prüfen Sie sie und versuchen Sie es erneut.",
        .noticeServer: "Etwas ist schiefgegangen. Versuchen Sie es gleich noch einmal.",
        .noticeRateLimited: "Zu viele Versuche. Warten Sie eine Minute und versuchen Sie es erneut.",
        .noticeCodeSentAgain: "Wir haben Ihnen einen neuen Code gesendet. Der vorherige gilt nicht mehr.",
        .noticeConfirmationExpired: "Ihre Bestätigung ist abgelaufen. Bestätigen Sie Ihre E-Mail-Adresse erneut.",
        .noticeRequestRefused: "Ihre Anfrage wurde nicht angenommen. Prüfen Sie Ihre Angaben und versuchen Sie es erneut.",
        .noticeTooLarge: "Ihre Antworten sind zu lang zum Senden. Kürzen Sie sie und versuchen Sie es erneut.",
        .noticeCannotPay: "Dieser Shop kann gerade keine Zahlungen annehmen. Versuchen Sie es später erneut.",
        .noticePaymentPageFailed: "Die Zahlungsseite konnte nicht geöffnet werden.",
        .problemRequired: "Füllen Sie dieses Feld aus.",
        .problemEmail: "Geben Sie eine gültige E-Mail-Adresse ein.",
        .problemCode: "Geben Sie den 6-stelligen Code ein.",
        .problemCodeRefused: "Dieser Code ist falsch oder abgelaufen. Prüfen Sie ihn oder lassen Sie sich einen neuen Code senden.",
        .problemNameTooShort: "Geben Sie mindestens 2 Zeichen ein.",
        .problemCountry: "Geben Sie einen Ländercode aus zwei Buchstaben ein, zum Beispiel DE.",
        .problemDate: "Geben Sie ein Datum als TT.MM.JJJJ oder JJJJ-MM-TT ein.",
        .problemTooYoung: "Sie müssen mindestens 18 Jahre alt sein, um eine Anfrage zu stellen.",
        .problemOwnAddress: "Geben Sie die Adresse Ihrer Apotheke ein, nicht Ihre eigene.",
        .problemNotConfirmed: "Bestätigen Sie dies, um fortzufahren.",
        .problemNotAccepted: "Diese Angabe wurde nicht angenommen. Prüfen Sie sie.",
    ]

    func testEveryTextIsInEnglish() throws {
        let bundle = try storefrontLanguage("en")
        XCTAssertEqual(Set(english.keys), Set(StorefrontText.allCases))
        for (key, text) in english {
            XCTAssertEqual(storefrontText(key, bundle: bundle), text, key.rawValue)
        }
        XCTAssertEqual(storefrontText(.pay, "€29.00", bundle: bundle), "Pay €29.00")
        XCTAssertEqual(storefrontText(.codeText, patientEmail, bundle: bundle), "We sent a 6-digit code to patient@example.com. It is valid for 15 minutes.")
    }

    func testEveryTextIsInGerman() throws {
        let bundle = try storefrontLanguage("de")
        XCTAssertEqual(Set(german.keys), Set(StorefrontText.allCases))
        for (key, text) in german {
            XCTAssertEqual(storefrontText(key, bundle: bundle), text, key.rawValue)
        }
        XCTAssertEqual(storefrontText(.pay, "29,00 €", bundle: bundle), "29,00 € bezahlen")
    }

    func testTheStringsFilesHoldExactlyTheFlowsTexts() throws {
        let keys = Set(StorefrontText.allCases.map { $0.rawValue })
        XCTAssertEqual(keys.count, 93)
        for code in ["en", "de"] {
            let bundle = try storefrontLanguage(code)
            let path = try XCTUnwrap(bundle.path(forResource: "Storefront", ofType: "strings"), code)
            let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String], code)
            XCTAssertEqual(Set(table.keys), keys, code)
        }
    }

    func testTheFeeIsWrittenInTheLocalesFormatWithTheCurrencysDigits() {
        let fee = StorefrontMoney(amount: 2900, currency: "EUR")
        XCTAssertEqual(formatMoney(fee, locale: Locale(identifier: "en_US")), "€29.00")
        let german = formatMoney(fee, locale: Locale(identifier: "de_DE"))
        XCTAssertTrue(german.hasPrefix("29,00") && german.hasSuffix("€"), german)
        XCTAssertEqual(formatMoney(StorefrontMoney(amount: 2900, currency: "XYZ"), locale: Locale(identifier: "en_US")), "29.00 XYZ", "a currency the device does not know")
    }

    func testEachStatusHasItsHeadlineItsTextAndWhereItsPrescriptionGoes() {
        let expected: [(StorefrontStatus, StorefrontText, StorefrontText, StorefrontText?)] = [
            (.awaitingPayment, .statusAwaitingPayment, .statusAwaitingPaymentDetail, .destination),
            (.paymentFailed, .statusPaymentFailed, .statusPaymentFailedDetail, nil),
            (.awaitingReview, .statusAwaitingReview, .statusAwaitingReviewDetail, .destination),
            (.inReview, .statusInReview, .statusInReviewDetail, .destination),
            (.signed, .statusSigned, .statusSignedDetail, .destinationSent),
            (.declined, .statusDeclined, .statusDeclinedDetail, nil),
            (.refunded, .statusRefunded, .statusRefundedDetail, nil),
            (.needsAttention, .statusNeedsAttention, .statusNeedsAttentionDetail, .destination),
            (.unknown, .statusUnknown, .statusUnknownDetail, .destination),
        ]
        XCTAssertEqual(expected.count, StorefrontStatus.allCases.count)
        for (status, headline, detail, destination) in expected {
            var state = StorefrontState()
            state.step = .status
            state.status = requestStatus(status)
            let texts = statusTexts(state)
            XCTAssertEqual(texts.headline, headline, fixtureName(status))
            XCTAssertEqual(texts.detail, detail, fixtureName(status))
            XCTAssertEqual(destinationText(status), destination, fixtureName(status))
        }
        var state = StorefrontState()
        state.step = .status
        XCTAssertEqual(statusTexts(state).headline, .statusChecking, "before the first read")
        XCTAssertNil(statusTexts(state).detail)
        state.statusProblem = .notFound
        XCTAssertEqual(statusTexts(state).headline, .statusNotFound)
        state.statusProblem = .failed
        XCTAssertEqual(statusTexts(state).headline, .statusFailed)
        state.statusProblem = nil
        state.status = requestStatus(.awaitingPayment)
        state.paymentPageKept = true
        XCTAssertEqual(statusTexts(state).detail, .statusAwaitingPaymentOpenDetail, "with the page offered again")
    }

    func testVoiceOverHearsTheNoticeElseOnThePaymentAndStatusStepsTheStatus() throws {
        let bundle = try storefrontLanguage("en")
        var state = StorefrontState()
        state.step = .email
        XCTAssertNil(announcementText(state, bundle: bundle))
        state.notice = .offline
        XCTAssertEqual(announcementText(state, bundle: bundle), "No connection. Check it and try again.")
        state.notice = nil
        state.step = .payment
        XCTAssertEqual(announcementText(state, bundle: bundle), "Checking your request…")
        state.status = requestStatus(.awaitingPayment)
        state.statusProblem = .stale
        XCTAssertEqual(
            announcementText(state, bundle: bundle),
            "Waiting for your payment. The status could not be updated. It is checked again shortly."
        )
    }
}

/// The flow's accessibility identifiers are a contract for UI automation, the same names as the
/// Android screen's test tags, so the tests spell each one out.
final class StorefrontIdentifierTests: XCTestCase {
    private let elements = [
        "rx_storefront_logo",
        "rx_storefront_back",
        "rx_storefront_title",
        "rx_storefront_text",
        "rx_storefront_notice",
        "rx_storefront_progress",
        "rx_storefront_email",
        "rx_storefront_send_code",
        "rx_storefront_code",
        "rx_storefront_confirm",
        "rx_storefront_resend",
        "rx_storefront_first_name",
        "rx_storefront_last_name",
        "rx_storefront_street",
        "rx_storefront_house_number",
        "rx_storefront_zip_code",
        "rx_storefront_city",
        "rx_storefront_country",
        "rx_storefront_pharmacy_email",
        "rx_storefront_continue",
        "rx_storefront_fee",
        "rx_storefront_test_mode",
        "rx_storefront_pay",
        "rx_storefront_open_payment",
        "rx_storefront_status",
        "rx_storefront_status_detail",
        "rx_storefront_status_stale",
        "rx_storefront_destination",
        "rx_storefront_new_request",
        "rx_storefront_try_again",
    ]
    private let steps = [
        "loading", "load_failed", "unavailable", "refused", "email", "code", "questionnaire", "details", "address",
        "review", "payment", "status",
    ]

    func testEachStepHasItsIdentifier() {
        XCTAssertEqual(StorefrontStep.allCases.map { StorefrontIdentifier.state($0) }, steps.map { "rx_storefront_state_\($0)" })
    }

    func testTheElementIdentifiers() {
        XCTAssertEqual(StorefrontIdentifier.all, elements)
        XCTAssertEqual(StorefrontIdentifier.profile("insurance_company"), "rx_storefront_profile_insurance_company")
        XCTAssertEqual(StorefrontIdentifier.acknowledgment(0), "rx_storefront_acknowledgment_0")
    }

    /// The README lists the identifiers apps automate with: every one the screen has, and no other.
    func testTheReadmeListsEveryIdentifierAndNoOther() throws {
        // Tests/RxScaleStorefrontTests/<this file> → the package's README.md, three folders up.
        let readmeURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let readme = try String(contentsOf: readmeURL, encoding: .utf8)
        let start = try XCTUnwrap(
            readme.range(of: "For UI automation, the storefront flow's accessibility identifiers"),
            "the README's paragraph on the storefront's identifiers"
        )
        let rest = readme[start.lowerBound...]
        let paragraph = rest.range(of: "\n\n").map { rest[..<$0.lowerBound] } ?? rest
        let pattern = try NSRegularExpression(pattern: "`(rx_storefront_[a-z_]+)`")
        let text = String(paragraph)
        let documented = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
        XCTAssertEqual(documented, Set(elements))
        for keyed in ["`rx_storefront_state_<step>`", "`rx_storefront_profile_<key>`", "`rx_storefront_acknowledgment_<n>`"] {
            XCTAssertTrue(text.contains(keyed), keyed)
        }
        for step in steps {
            XCTAssertTrue(text.contains("`\(step)`"), "step \(step)")
        }
    }
}

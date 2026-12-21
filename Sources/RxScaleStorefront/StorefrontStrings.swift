import Foundation

/// The texts of the storefront flow, by their keys in the `Storefront` strings table (English and
/// German): the names of the Android module's strings without `rx_storefront_`.
enum StorefrontText: String, CaseIterable, Hashable, Sendable {
    case back
    case continueButton = "continue"
    case tryAgain = "try_again"
    case loading
    case loadFailed = "load_failed"
    case loadFailedOffline = "load_failed_offline"
    case loadFailedServer = "load_failed_server"
    case loadFailedCannotPay = "load_failed_cannot_pay"
    case unavailable
    case unavailableMessage = "unavailable_message"
    case refusedMessage = "refused_message"
    case emailTitle = "email_title"
    case emailText = "email_text"
    case emailLabel = "email_label"
    case sendCode = "send_code"
    case codeTitle = "code_title"
    case codeText = "code_text"
    case codeLabel = "code_label"
    case confirm
    case resend
    case questionnaireTitle = "questionnaire_title"
    case detailsTitle = "details_title"
    case detailsText = "details_text"
    case dateHint = "date_hint"
    case addressTitle = "address_title"
    case addressText = "address_text"
    case firstName = "first_name"
    case lastName = "last_name"
    case street
    case houseNumber = "house_number"
    case zipCode = "zip_code"
    case city
    case country
    case pharmacyEmail = "pharmacy_email"
    case pharmacyText = "pharmacy_text"
    case reviewTitle = "review_title"
    case reviewText = "review_text"
    case fee
    case testMode = "test_mode"
    case requiredMark = "required"
    case pay
    case paymentTitle = "payment_title"
    case paymentText = "payment_text"
    case openPayment = "open_payment"
    case statusTitle = "status_title"
    case statusChecking = "status_checking"
    case statusAwaitingPayment = "status_awaiting_payment"
    case statusAwaitingPaymentDetail = "status_awaiting_payment_detail"
    case statusAwaitingPaymentOpenDetail = "status_awaiting_payment_open_detail"
    case statusPaymentFailed = "status_payment_failed"
    case statusPaymentFailedDetail = "status_payment_failed_detail"
    case statusAwaitingReview = "status_awaiting_review"
    case statusAwaitingReviewDetail = "status_awaiting_review_detail"
    case statusInReview = "status_in_review"
    case statusInReviewDetail = "status_in_review_detail"
    case statusSigned = "status_signed"
    case statusSignedDetail = "status_signed_detail"
    case statusDeclined = "status_declined"
    case statusDeclinedDetail = "status_declined_detail"
    case statusRefunded = "status_refunded"
    case statusRefundedDetail = "status_refunded_detail"
    case statusNeedsAttention = "status_needs_attention"
    case statusNeedsAttentionDetail = "status_needs_attention_detail"
    case statusUnknown = "status_unknown"
    case statusUnknownDetail = "status_unknown_detail"
    case statusNotFound = "status_not_found"
    case statusNotFoundDetail = "status_not_found_detail"
    case statusFailed = "status_failed"
    case statusFailedDetail = "status_failed_detail"
    case statusStale = "status_stale"
    case destination
    case destinationSent = "destination_sent"
    case newRequest = "new_request"
    case noticeOffline = "notice_offline"
    case noticeServer = "notice_server"
    case noticeRateLimited = "notice_rate_limited"
    case noticeCodeSentAgain = "notice_code_sent_again"
    case noticeConfirmationExpired = "notice_confirmation_expired"
    case noticeRequestRefused = "notice_request_refused"
    case noticeTooLarge = "notice_too_large"
    case noticeCannotPay = "notice_cannot_pay"
    case noticePaymentPageFailed = "notice_payment_page_failed"
    case problemRequired = "problem_required"
    case problemEmail = "problem_email"
    case problemCode = "problem_code"
    case problemCodeRefused = "problem_code_refused"
    case problemNameTooShort = "problem_name_too_short"
    case problemCountry = "problem_country"
    case problemDate = "problem_date"
    case problemTooYoung = "problem_too_young"
    case problemOwnAddress = "problem_own_address"
    case problemNotConfirmed = "problem_not_confirmed"
    case problemNotAccepted = "problem_not_accepted"
}

/// The bundle with the module's resources: the strings.
let storefrontBundle: Bundle = .module

private let storefrontTable = "Storefront"

/// `text` in the app's language, when the module has it, otherwise in English.
func storefrontText(_ text: StorefrontText, bundle: Bundle = storefrontBundle) -> String {
    bundle.localizedString(forKey: text.rawValue, value: nil, table: storefrontTable)
}

/// `text` with its one placeholder filled with `argument`: the code's address, the fee, where the
/// prescription goes.
func storefrontText(_ text: StorefrontText, _ argument: String, bundle: Bundle = storefrontBundle) -> String {
    String(format: storefrontText(text, bundle: bundle), argument)
}

/// The flow's accessibility identifiers, a stable contract for UI automation: the same names as
/// the Android screen's test tags. The content of the screen carries the identifier of its step,
/// `rx_storefront_state_<step>`, on an element of its own.
enum StorefrontIdentifier {
    static let logo = "rx_storefront_logo"
    static let back = "rx_storefront_back"
    static let title = "rx_storefront_title"
    static let text = "rx_storefront_text"
    static let notice = "rx_storefront_notice"
    static let progress = "rx_storefront_progress"
    static let email = "rx_storefront_email"
    static let sendCode = "rx_storefront_send_code"
    static let code = "rx_storefront_code"
    static let confirm = "rx_storefront_confirm"
    static let resend = "rx_storefront_resend"
    static let continueButton = "rx_storefront_continue"
    static let pharmacyEmail = "rx_storefront_pharmacy_email"
    static let fee = "rx_storefront_fee"
    static let testMode = "rx_storefront_test_mode"
    static let pay = "rx_storefront_pay"
    static let openPayment = "rx_storefront_open_payment"
    static let status = "rx_storefront_status"
    static let statusDetail = "rx_storefront_status_detail"
    static let statusStale = "rx_storefront_status_stale"
    static let destination = "rx_storefront_destination"
    static let newRequest = "rx_storefront_new_request"
    static let tryAgain = "rx_storefront_try_again"

    /// The fields of the delivery address, by the API's name (`rx_storefront_first_name`, …,
    /// `rx_storefront_country`), in the order the screen shows them.
    static let addressFields: [String] = AddressDraft.fields.map(address)

    /// Every element identifier without a key or an index, in the order of the README; the
    /// address fields stand between `rx_storefront_profile_<key>` and `rx_storefront_pharmacy_email`.
    static let all: [String] = [
        logo, back, title, text, notice, progress, email, sendCode, code, confirm, resend,
    ] + addressFields + [
        pharmacyEmail, continueButton, fee, testMode, pay, openPayment, status, statusDetail, statusStale,
        destination, newRequest, tryAgain,
    ]

    /// A field of the delivery address, by the API's name.
    static func address(_ field: String) -> String {
        "rx_storefront_" + field
    }

    /// A detail the storefront asks for, by its key.
    static func profile(_ key: String) -> String {
        "rx_storefront_profile_" + key
    }

    /// The text to confirm at `index`, from 0 in the order shown.
    static func acknowledgment(_ index: Int) -> String {
        "rx_storefront_acknowledgment_\(index)"
    }

    static func state(_ step: StorefrontStep) -> String {
        "rx_storefront_state_" + step.rawValue
    }
}

/// `money` in `locale`'s format with the currency's own number of minor digits, such as `€29.00`
/// (English, United States) or `29,00 €` (German); an amount in a currency the device does not know
/// as `29.00 XYZ`.
func formatMoney(_ money: StorefrontMoney, locale: Locale) -> String {
    let known = Locale.Currency.isoCurrencies.contains { $0.identifier == money.currency }
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .currency
    var digits = 2
    if known {
        formatter.currencyCode = money.currency
        digits = max(formatter.maximumFractionDigits, 0)
    }
    let amount = Decimal(money.amount) / pow(Decimal(10), digits)
    if known {
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        if let text = formatter.string(from: amount as NSDecimalNumber) {
            return text
        }
    }
    let plain = NumberFormatter()
    plain.locale = Locale(identifier: "en_US_POSIX")
    plain.numberStyle = .decimal
    plain.usesGroupingSeparator = false
    plain.minimumFractionDigits = digits
    plain.maximumFractionDigits = digits
    let number = plain.string(from: amount as NSDecimalNumber) ?? "\(amount)"
    return number + " " + money.currency
}

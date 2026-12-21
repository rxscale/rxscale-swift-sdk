import Foundation
@_spi(RxScaleInternal) import RxScaleCore
import RxScaleQuestionnaire
#if canImport(UIKit)
import UIKit
#endif

/// Where the storefront flow is; the raw value names its state for UI automation.
enum StorefrontStep: String, CaseIterable, Sendable {
    case loading
    case loadFailed = "load_failed"
    case unavailable
    case refused
    case email
    case code
    case questionnaire
    case details
    case address
    case review
    case payment
    case status
}

/// Why the storefront could not be loaded, for a step that offers to try again.
enum LoadProblem: Equatable, Sendable {
    case offline
    case server
    case cannotPay
}

/// What a step tells the patient besides its fields.
enum StorefrontNotice: Equatable, Sendable, CaseIterable {
    case offline
    case server
    case rateLimited
    case codeSentAgain
    case confirmationExpired
    case requestRefused
    case tooLarge
    case cannotPay
    case paymentPageFailed

    var text: StorefrontText {
        switch self {
        case .offline:
            return .noticeOffline
        case .server:
            return .noticeServer
        case .rateLimited:
            return .noticeRateLimited
        case .codeSentAgain:
            return .noticeCodeSentAgain
        case .confirmationExpired:
            return .noticeConfirmationExpired
        case .requestRefused:
            return .noticeRequestRefused
        case .tooLarge:
            return .noticeTooLarge
        case .cannotPay:
            return .noticeCannotPay
        case .paymentPageFailed:
            return .noticePaymentPageFailed
        }
    }
}

/// What is wrong with the status shown.
enum StatusProblem: Equatable, Sendable {
    /// The last read failed for a while; the status shown is the one read before.
    case stale

    /// The request is unknown: its tracking token expired or was withdrawn.
    case notFound

    /// The status cannot be read; trying again may help.
    case failed
}

/// The field keys of the flow besides the address fields: profile fields are `profile:<key>`,
/// texts to confirm `text:<uid>`.
let emailField = "email"
let codeField = "code"
let pharmacyEmailField = "pharmacy_email"

func profileFieldKey(_ key: String) -> String {
    "profile:" + key
}

func acknowledgmentKey(_ textUid: String) -> String {
    "text:" + textUid
}

/// The statuses after which nothing more happens to a request.
let finishedStatuses: Set<StorefrontStatus> = [.paymentFailed, .signed, .declined, .refunded]

/// What the flow shows. Its text forms leave out what the patient entered.
struct StorefrontState: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var step: StorefrontStep = .loading
    var configurator: StorefrontConfigurator?
    var email = ""
    var code = ""

    /// The address the patient confirmed, once confirmed.
    var verifiedEmail: String?
    var profile: [String: String] = [:]
    var address = AddressDraft()
    var pharmacyEmail = ""
    var accepted: Set<String> = []
    var problems: [String: FieldProblem] = [:]
    var notice: StorefrontNotice?
    var loadProblem: LoadProblem?
    var busy = false
    var status: StorefrontRequestStatus?
    var statusProblem: StatusProblem?

    /// Whether the flow holds the request's payment page, so that the patient can open it again.
    var paymentPageKept = false

    /// Whether the status step offers the payment page again: the request awaits payment, and its
    /// page is kept.
    var canPayAgain: Bool {
        step == .status && paymentPageKept && status?.status == .awaitingPayment
            && (statusProblem == nil || statusProblem == .stale)
    }

    /// Whether the status step offers a new request: nothing more happens to this one, or it is
    /// unknown.
    var canStartNewRequest: Bool {
        guard step == .status else {
            return false
        }
        if statusProblem == .notFound {
            return true
        }
        guard statusProblem != .failed, let current = status?.status else {
            return false
        }
        return finishedStatuses.contains(current)
    }

    /// On the email step: the address shown is the one confirmed already, so the button goes on
    /// without a new code.
    var emailConfirmed: Bool {
        verifiedEmail != nil && trimmed(email) == verifiedEmail
    }

    var description: String {
        "StorefrontState(step: \(step), busy: \(busy), notice: \(notice.map { "\($0)" } ?? "nil"), problems: \(problems.values.map { "\($0)" }.sorted()), entries: \(redacted))"
    }

    var debugDescription: String {
        description
    }

    var customMirror: Mirror {
        Mirror(self, children: ["state": description], displayStyle: .struct)
    }
}

/// The calls the flow makes; `StorefrontClient`'s in the app.
struct StorefrontCalls: Sendable {
    var configurator: @Sendable () async throws -> StorefrontConfigurator
    var requestCode: @Sendable (_ email: String) async throws -> Void
    var confirm: @Sendable (_ email: String, _ code: String) async throws -> String
    var submit: @Sendable (StorefrontRequest) async throws -> SubmittedRequest
    var status: @Sendable (_ trackingToken: String) async throws -> StorefrontRequestStatus
    var keptRequest: @Sendable () async throws -> KeptRequest?
    var dropCheckout: @Sendable () async throws -> Void
}

extension StorefrontClient {
    /// The client's calls, for the flow.
    var calls: StorefrontCalls {
        StorefrontCalls(
            configurator: { try await self.configurator() },
            requestCode: { email in try await self.requestCode(email: email) },
            confirm: { email, code in try await self.confirm(email: email, code: code) },
            submit: { request in try await self.submitRequest(request) },
            status: { trackingToken in try await self.status(trackingToken: trackingToken) },
            keptRequest: { try await self.keptRequest() },
            dropCheckout: { try await self.dropCheckoutURL() }
        )
    }
}

/// The tasks of one flow. They are cancelled when the flow goes away, with the screen.
private final class StorefrontTasks {
    var call: Task<Void, Never>?
    var polling: Task<Void, Never>?
    var watch: Task<Void, Never>?
    var drops: [Task<Void, Never>] = []

    deinit {
        call?.cancel()
        polling?.cancel()
        watch?.cancel()
    }
}

/// Has VoiceOver say `text` after what it is saying now.
@MainActor
func announceStorefrontForVoiceOver(_ text: String) {
    #if canImport(UIKit)
    let announcement = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
    UIAccessibility.post(notification: .announcement, argument: announcement)
    #endif
}

/// Tells VoiceOver that the screen shows a new step, `title`.
@MainActor
func postStorefrontScreenChanged(_ title: String) {
    #if canImport(UIKit)
    UIAccessibility.post(notification: .screenChanged, argument: title)
    #endif
}

/// How long a confirmation is usable, from the code request it came from.
let verificationLifetime: Duration = .seconds(60 * 60)

/// How often the email step looks whether the confirmation's hour is over.
let confirmationCheck: Duration = .seconds(60)

/// The outcome of `call`: its value or its `RxError`; `nil` when it was cancelled.
@MainActor
private func attempt<Value>(_ call: () async throws -> Value) async -> Result<Value, RxError>? {
    do {
        return .success(try await call())
    } catch let error as RxError {
        return .failure(error)
    } catch {
        return nil
    }
}

/// The storefront flow: its state, the patient's entries in memory, and the calls behind each step.
///
/// One call at a time: while one runs (`StorefrontState.busy`) the steps' actions do nothing, and
/// the busy flag is set before the call starts, so a call that ends at once still clears it.
///
/// Back goes one step back and keeps what the patient entered, the confirmation too while it lasts;
/// only the flow going away with its screen drops it. A confirmation lasts an hour from the code
/// request it came from, on `clock`, which goes on while the device sleeps; once the API says it is
/// no longer usable, the patient confirms the address again and comes back to the review.
///
/// Events reach the app while the screen is shown; those that come while another screen of the app
/// covers it wait until it shows again. Its tasks hold the flow weakly: when the screen goes, the
/// flow goes, and its calls and reads are cancelled.
@MainActor
final class StorefrontFlow: ObservableObject {
    @Published private(set) var state = StorefrontState() {
        didSet {
            accessibilityChanges(from: oldValue)
        }
    }

    /// The payment page shown now: the screen presents it while it is set, and closes it when it is
    /// cleared (the request no longer awaits payment).
    @Published private(set) var paymentPage: URL?

    private let calls: StorefrontCalls
    private let foreground: StorefrontForeground
    private let clock: StorefrontClock
    private let timings: StatusTimings
    private let today: () -> StorefrontDay

    /// The API's base URL, whose own origin may serve a test payment page.
    private let apiBaseURL: URL
    private let bundle: Bundle
    private let announce: @MainActor (String) -> Void
    private let screenChanged: @MainActor (String) -> Void
    private var onEvent: (RxStorefrontEvent) -> Void

    /// What the confirmed code proves; it goes with the request and nowhere else.
    private var verificationToken: String?

    /// When the newest code was asked for, and so when the confirmation it gives ends.
    private var codeRequestedAt: Duration?
    private var verifiedUntil: Duration?

    /// The API refused the confirmation at the payment: once confirmed again, the review follows.
    private var confirmingAgain = false
    private var answers: [String: RxJSON]?
    private var trackingToken: String?
    private var checkoutURL: URL?

    private var started = false
    private var reportedStatus: StorefrontStatus?
    private var visible = false
    private var waiting: [RxStorefrontEvent] = []
    private var lastAnnouncement: String?
    /// The step VoiceOver last heard of.
    private var announcedStep: StorefrontStep?
    /// The flow's own payment page took it off the screen: what changes meanwhile is said when the
    /// flow shows again.
    private var hiddenByPaymentPage = false
    private let tasks = StorefrontTasks()

    init(
        calls: StorefrontCalls,
        foreground: StorefrontForeground,
        clock: StorefrontClock,
        timings: StatusTimings = StatusTimings(),
        today: @escaping () -> StorefrontDay = { StorefrontDay.today() },
        apiBaseURL: URL,
        bundle: Bundle = storefrontBundle,
        announce: @escaping @MainActor (String) -> Void = announceStorefrontForVoiceOver,
        screenChanged: @escaping @MainActor (String) -> Void = postStorefrontScreenChanged,
        onEvent: @escaping (RxStorefrontEvent) -> Void = { _ in }
    ) {
        self.calls = calls
        self.foreground = foreground
        self.clock = clock
        self.timings = timings
        self.today = today
        self.apiBaseURL = apiBaseURL
        self.bundle = bundle
        self.announce = announce
        self.screenChanged = screenChanged
        self.onEvent = onEvent
    }

    /// Whether back goes back one step inside the flow (or waits for a call), rather than being the
    /// app's.
    var canGoBack: Bool {
        stepsWithBack.contains(state.step)
    }

    /// While a call runs on a step with back, the app's back and a sheet's swipe-down wait for it:
    /// its answer decides where the flow goes.
    var holdsNavigation: Bool {
        state.busy && canGoBack
    }

    /// Hands the next events to `handler`: the app's latest closure.
    func setEventHandler(_ handler: @escaping (RxStorefrontEvent) -> Void) {
        onEvent = handler
    }

    /// The screen shows: the events that waited go to the app, VoiceOver hears what changed while
    /// the flow's payment page covered it, and the flow starts the first time.
    func appeared() {
        visible = true
        let queued = waiting
        waiting = []
        for event in queued {
            onEvent(event)
        }
        if hiddenByPaymentPage && paymentPage == nil {
            hiddenByPaymentPage = false
            announceChanges(since: announcedStep)
        }
        start()
    }

    /// Another screen of the app covers this one, or it leaves: events wait until it shows again.
    /// The flow's own payment page covers it too (SwiftUI takes the flow off the screen under a
    /// full-screen cover).
    func disappeared() {
        visible = false
        if paymentPage != nil {
            hiddenByPaymentPage = true
        }
    }

    /// A kept request shows its status; otherwise the storefront loads.
    func start() {
        guard !started else {
            return
        }
        started = true
        foreground.start()
        let calls = self.calls
        let load = loadStorefront(then: .email)
        run { [weak self] in
            guard let outcome = await attempt({ try await calls.keptRequest() }) else {
                return
            }
            switch outcome {
            case .failure(let error):
                self?.cannotStart(.unavailable, error)
            case .success(let kept?):
                self?.restore(kept)
            case .success(.none):
                await load()
            }
        }
    }

    func tryAgain() {
        guard !state.busy else {
            return
        }
        if state.step == .loadFailed {
            run(loadStorefront(then: .email))
        } else if state.step == .status, state.statusProblem == .failed, let token = trackingToken {
            showStatus(token)
        }
    }

    func setEmail(_ value: String) {
        update { state in
            state.email = value
            state.problems[emailField] = nil
            state.notice = nil
        }
    }

    func sendCode() {
        guard state.step == .email, !state.busy else {
            return
        }
        if let problem = emailProblem(state.email) {
            update { $0.problems = [emailField: problem] }
            return
        }
        let email = trimmed(state.email)
        if email == state.verifiedEmail && isVerified() {
            // The patient came back to this step: the address is confirmed already.
            update { state in
                state.step = .questionnaire
                state.problems = [:]
                state.notice = nil
            }
            return
        }
        // The mark comes before the request: the API's hour starts while the request is on its way.
        let asked = clock.now()
        let calls = self.calls
        run { [weak self] in
            guard let outcome = await attempt({ try await calls.requestCode(email) }) else {
                return
            }
            switch outcome {
            case .failure(let error):
                self?.codeRequestFailed(error, field: emailField)
            case .success:
                self?.codeSent(at: asked)
            }
        }
    }

    func setCode(_ value: String) {
        update { state in
            state.code = value
            state.problems[codeField] = nil
            state.notice = nil
        }
    }

    func confirmCode() {
        guard state.step == .code, !state.busy else {
            return
        }
        if let problem = codeProblem(state.code) {
            update { $0.problems = [codeField: problem] }
            return
        }
        let email = trimmed(state.email)
        let code = trimmed(state.code)
        let calls = self.calls
        run { [weak self] in
            guard let outcome = await attempt({ try await calls.confirm(email, code) }) else {
                return
            }
            switch outcome {
            case .success(let token):
                self?.confirmed(email: email, token: token)
            case .failure(let error):
                self?.confirmFailed(error)
            }
        }
    }

    func resendCode() {
        guard state.step == .code, !state.busy else {
            return
        }
        let email = trimmed(state.email)
        let asked = clock.now()
        let calls = self.calls
        run { [weak self] in
            guard let outcome = await attempt({ try await calls.requestCode(email) }) else {
                return
            }
            switch outcome {
            case .failure(let error):
                self?.codeRequestFailed(error, field: nil)
            case .success:
                self?.codeSentAgain(at: asked)
            }
        }
    }

    /// The questionnaire's answers, from its submit.
    func collectAnswers(_ answers: [String: RxJSON]) {
        if state.step == .questionnaire {
            self.answers = answers
        }
    }

    /// The questionnaire was filled in: its answers were collected.
    func questionnaireCompleted() {
        guard state.step == .questionnaire, answers != nil else {
            return
        }
        let next: StorefrontStep = (state.configurator?.profileFields.isEmpty ?? true) ? .address : .details
        update { state in
            state.step = next
            state.problems = [:]
            state.notice = nil
        }
    }

    /// The patient closed the questionnaire: like back.
    func questionnaireClosed() {
        if state.step == .questionnaire {
            back()
        }
    }

    /// The questionnaire cannot be filled in.
    func questionnaireFailed(_ error: RxError) {
        if state.step == .questionnaire {
            dropEntries()
            cannotStart(.unavailable, error)
        }
    }

    func setProfile(_ key: String, _ value: String) {
        update { state in
            state.profile[key] = value
            state.problems[profileFieldKey(key)] = nil
            state.notice = nil
        }
    }

    func continueDetails() {
        guard state.step == .details else {
            return
        }
        let day = today()
        var problems: [String: FieldProblem] = [:]
        for field in state.configurator?.profileFields ?? [] {
            if let problem = profileProblem(field, state.profile[field.key] ?? "", today: day) {
                problems[profileFieldKey(field.key)] = problem
            }
        }
        update { state in
            if problems.isEmpty {
                state.step = .address
                state.notice = nil
            }
            state.problems = problems
        }
    }

    func setAddress(_ field: String, _ value: String) {
        update { state in
            state.address[field] = value
            state.problems[field] = nil
            state.notice = nil
        }
    }

    func setPharmacyEmail(_ value: String) {
        update { state in
            state.pharmacyEmail = value
            state.problems[pharmacyEmailField] = nil
            state.notice = nil
        }
    }

    func continueAddress() {
        guard state.step == .address else {
            return
        }
        var problems = addressProblems(state.address)
        if let problem = pharmacyEmailProblem(state.pharmacyEmail, patientEmail: state.verifiedEmail ?? "") {
            problems[pharmacyEmailField] = problem
        }
        update { state in
            if problems.isEmpty {
                state.step = .review
                state.notice = nil
            }
            state.problems = problems
        }
    }

    func toggleAcknowledgment(_ textUid: String) {
        guard !state.busy else {
            return
        }
        update { state in
            if state.accepted.contains(textUid) {
                state.accepted.remove(textUid)
            } else {
                state.accepted.insert(textUid)
            }
            state.problems[acknowledgmentKey(textUid)] = nil
            state.notice = nil
        }
    }

    func pay() {
        guard state.step == .review, !state.busy, let configurator = state.configurator else {
            return
        }
        let unconfirmed = configurator.acknowledgments.filter { $0.isRequired && !state.accepted.contains($0.textUid) }
        guard unconfirmed.isEmpty else {
            var problems: [String: FieldProblem] = [:]
            for acknowledgment in unconfirmed {
                problems[acknowledgmentKey(acknowledgment.textUid)] = .notConfirmed
            }
            update { $0.problems = problems }
            return
        }
        guard let verificationToken = verificationToken, let answers = answers else {
            return
        }
        var profileFields: [String: String] = [:]
        for field in configurator.profileFields {
            profileFields[field.key] = profileValue(field, state.profile[field.key] ?? "")
        }
        let request = StorefrontRequest(
            verificationToken: verificationToken,
            questionnaireAnswers: answers,
            pharmacyEmail: trimmed(state.pharmacyEmail),
            deliveryAddress: state.address.address(),
            lines: [],
            acceptedTextUids: configurator.acknowledgments.map { $0.textUid }.filter { state.accepted.contains($0) },
            profileFields: profileFields
        )
        let calls = self.calls
        run { [weak self] in
            guard let outcome = await attempt({ try await calls.submit(request) }) else {
                return
            }
            switch outcome {
            case .success(let submitted):
                self?.submittedRequest(submitted)
            case .failure(let error):
                guard self?.requestRefused(error) == true else {
                    return
                }
                // A refusal without a field (a text replaced while the patient filled in the form,
                // say): read the storefront again, so its current texts show.
                guard case .success(let current)? = await attempt({ try await calls.configurator() }) else {
                    return
                }
                self?.textsReloaded(current)
            }
        }
    }

    /// "Open the payment page again": on the payment step, and on the status step while the request
    /// awaits payment and its page is kept.
    func openPaymentAgain() {
        if state.step == .payment || state.canPayAgain {
            openPaymentPage()
        }
    }

    /// The patient closed the payment page.
    func paymentPageClosed() {
        paymentPage = nil
    }

    /// Starts over with an empty form; only once nothing more happens to the request shown, so that
    /// it is never paid twice.
    func newRequest() {
        guard state.canStartNewRequest, !state.busy else {
            return
        }
        stopStatus()
        if let configurator = state.configurator {
            state = StorefrontState(step: .email, configurator: configurator)
        } else {
            state = StorefrontState()
            run(loadStorefront(then: .email))
        }
    }

    /// Goes back one step; `false` when the flow has none to go back to, so back is the app's.
    @discardableResult
    func back() -> Bool {
        guard canGoBack else {
            return false
        }
        if state.busy {
            // The call's answer decides where the flow goes; leaving now would lose it.
            return true
        }
        // Everything the patient entered stays; the questionnaire alone starts over when it shows
        // again.
        let step: StorefrontStep
        switch state.step {
        case .code, .questionnaire:
            if !isVerified() {
                dropVerification()
            }
            step = .email
        case .details:
            step = .questionnaire
        case .address:
            step = (state.configurator?.profileFields.isEmpty ?? true) ? .questionnaire : .details
        case .review:
            step = .address
        default:
            return false
        }
        update { state in
            state.step = step
            state.code = ""
            state.problems = [:]
            state.notice = nil
        }
        if step == .email {
            watchConfirmation()
        }
        return true
    }

    /// Waits until the call under way, if any, and the payment pages dropped so far have ended: for
    /// tests.
    func idle() async {
        while true {
            let running = tasks.call
            let drops = tasks.drops
            await running?.value
            for drop in drops {
                await drop.value
            }
            if tasks.call == running && tasks.drops.count == drops.count {
                return
            }
        }
    }

    /// Runs `body` as the flow's one call: busy until it ends.
    private func run(_ body: @escaping @MainActor @Sendable () async -> Void) {
        update { state in
            state.busy = true
            state.notice = nil
        }
        tasks.call = Task { [weak self] in
            await body()
            self?.callEnded()
        }
    }

    private func callEnded() {
        update { $0.busy = false }
    }

    private func update(_ change: (inout StorefrontState) -> Void) {
        var next = state
        change(&next)
        state = next
    }

    /// The loading of the storefront, then `next`: a call for `run`.
    private func loadStorefront(then next: StorefrontStep) -> @MainActor @Sendable () async -> Void {
        let calls = self.calls
        return { [weak self] in
            self?.update { state in
                state.step = .loading
                state.loadProblem = nil
            }
            guard let outcome = await attempt({ try await calls.configurator() }) else {
                return
            }
            self?.storefrontLoaded(outcome, then: next)
        }
    }

    private func storefrontLoaded(_ outcome: Result<StorefrontConfigurator, RxError>, then next: StorefrontStep) {
        switch outcome {
        case .failure(let error):
            switch error {
            case .notFound, .featureUnavailable:
                cannotStart(.unavailable, error)
            case .server(let status) where (200...299).contains(status):
                cannotStart(.unavailable, error)
            default:
                cannotStart(.loadFailed, error, problem: loadProblem(for: error))
            }
        case .success(let configurator):
            if asksForFiles(.object(configurator.questionnaire.model)) {
                update { $0.configurator = nil }
                cannotStart(.refused, .featureUnavailable(feature: fileQuestionsFeature))
                return
            }
            update { state in
                state.step = next
                state.configurator = configurator
            }
        }
    }

    private func restore(_ kept: KeptRequest) {
        checkoutURL = kept.checkoutURL
        update { $0.paymentPageKept = kept.checkoutURL != nil }
        showStatus(kept.trackingToken)
    }

    private func cannotStart(_ step: StorefrontStep, _ error: RxError, problem: LoadProblem? = nil) {
        update { state in
            state.step = step
            state.loadProblem = problem
            state.problems = [:]
            state.notice = nil
        }
        report(.failed(error))
    }

    private func codeSent(at asked: Duration) {
        codeRequestedAt = asked
        update { state in
            state.step = .code
            state.code = ""
            state.problems = [:]
            state.notice = nil
        }
    }

    private func codeSentAgain(at asked: Duration) {
        codeRequestedAt = asked
        update { state in
            state.code = ""
            state.problems = [:]
            state.notice = .codeSentAgain
        }
    }

    private func codeRequestFailed(_ error: RxError, field: String?) {
        switch error {
        case .validation(_, _) where field != nil:
            update { $0.problems = [field ?? emailField: .email] }
        case .notFound:
            cannotStart(.unavailable, error)
        default:
            update { $0.notice = notice(for: error) }
        }
    }

    private func confirmFailed(_ error: RxError) {
        switch error {
        case .validation(_, _):
            update { $0.problems = [codeField: .codeRefused] }
        case .notFound:
            cannotStart(.unavailable, error)
        default:
            update { $0.notice = notice(for: error) }
        }
    }

    private func confirmed(email: String, token: String) {
        verificationToken = token
        verifiedUntil = (codeRequestedAt ?? clock.now()) + verificationLifetime
        var next = state
        next.verifiedEmail = email
        next.code = ""
        next.problems = [:]
        next.notice = nil
        if confirmingAgain {
            confirmingAgain = false
            next = reviewAgain(next)
        } else {
            next.step = .questionnaire
        }
        state = next
        report(.verified)
    }

    /// Whether to read the storefront again for its current texts: a refusal without a field that
    /// the flow does not know.
    private func requestRefused(_ error: RxError) -> Bool {
        switch error {
        case .notFound:
            // The confirmation expired, was used, or the storefront changed: confirm again, and come
            // back to the review with everything else kept.
            dropVerification()
            confirmingAgain = true
            update { state in
                state.step = .email
                state.notice = .confirmationExpired
            }
            return false
        case .validation(let fields, let messages):
            return validationRefused(fields: fields, messages: messages)
        default:
            update { $0.notice = notice(for: error) }
            return false
        }
    }

    private func validationRefused(fields: [String: [String]], messages: [String]) -> Bool {
        let address = fields.keys.compactMap { refusedAddressFields[$0] }
        let profile = fields.keys.compactMap { key -> String? in
            guard key.hasPrefix(profileFieldsKey + ".") else {
                return nil
            }
            let rest = key.dropFirst(profileFieldsKey.count + 1)
            return String(rest.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? rest)
        }
        if !address.isEmpty {
            update { state in
                state.step = .address
                state.problems = Dictionary(address.map { ($0, FieldProblem.notAccepted) }, uniquingKeysWith: { first, _ in first })
            }
        } else if !profile.isEmpty {
            update { state in
                state.step = .details
                state.problems = Dictionary(profile.map { (profileFieldKey($0), FieldProblem.notAccepted) }, uniquingKeysWith: { first, _ in first })
            }
        } else if fields[profileFieldsKey] != nil {
            update { state in
                state.step = .details
                state.notice = .requestRefused
            }
        } else if fields.isEmpty && messages == [tooLargeMessage] {
            update { $0.notice = .tooLarge }
        } else if fields.isEmpty && messages == [cannotPayMessage] {
            update { $0.notice = .cannotPay }
        } else {
            update { $0.notice = .requestRefused }
            return true
        }
        return false
    }

    private func textsReloaded(_ configurator: StorefrontConfigurator) {
        let current = Set(configurator.acknowledgments.map { $0.textUid })
        update { state in
            state.configurator = configurator
            state.accepted = state.accepted.intersection(current)
        }
    }

    /// The review after a new confirmation, or the address when the new address is the pharmacy's.
    private func reviewAgain(_ state: StorefrontState) -> StorefrontState {
        var next = state
        if let problem = pharmacyEmailProblem(state.pharmacyEmail, patientEmail: state.verifiedEmail ?? "") {
            next.step = .address
            next.problems = [pharmacyEmailField: problem]
        } else {
            next.step = .review
        }
        return next
    }

    private func isVerified() -> Bool {
        guard verificationToken != nil, let until = verifiedUntil else {
            return false
        }
        return clock.now() < until
    }

    /// While the email step shows a confirmed address, drops the confirmation once its hour is over:
    /// the step's button then asks for a new code. It looks at the clock at least once a minute.
    private func watchConfirmation() {
        tasks.watch?.cancel()
        guard let until = verifiedUntil else {
            return
        }
        let clock = self.clock
        tasks.watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let left = self?.confirmationLeft(until) else {
                    return
                }
                if left <= .zero {
                    self?.dropVerification()
                    return
                }
                do {
                    try await clock.sleep(Swift.min(left, confirmationCheck))
                } catch {
                    return
                }
            }
        }
    }

    /// What is left of the confirmation that lasts `until`, while the email step shows it; `nil` once
    /// the step or the confirmation changed.
    private func confirmationLeft(_ until: Duration) -> Duration? {
        guard state.step == .email, verifiedUntil == until else {
            return nil
        }
        return until - clock.now()
    }

    private func dropVerification() {
        verificationToken = nil
        verifiedUntil = nil
        update { $0.verifiedEmail = nil }
    }

    private func submittedRequest(_ submitted: SubmittedRequest) {
        trackingToken = submitted.trackingToken
        checkoutURL = submitted.checkoutURL
        dropEntries()
        update { state in
            state.step = .payment
            state.status = nil
            state.statusProblem = nil
            state.paymentPageKept = true
        }
        report(.submitted)
        openPaymentPage()
        startPolling(submitted.trackingToken)
    }

    private func openPaymentPage() {
        if let url = checkoutURL, isPaymentPage(url, apiBaseURL: apiBaseURL) {
            paymentPage = url
        } else {
            update { $0.notice = .paymentPageFailed }
        }
    }

    private func showStatus(_ token: String) {
        trackingToken = token
        update { state in
            state.step = .status
            state.statusProblem = nil
        }
        startPolling(token)
    }

    private func startPolling(_ token: String) {
        tasks.polling?.cancel()
        let calls = self.calls
        let foreground = self.foreground
        let clock = self.clock
        let timings = self.timings
        let emit: @Sendable (StatusPoll) async -> Void = { [weak self] outcome in
            await self?.statusOutcome(outcome)
        }
        tasks.polling = Task {
            try? await pollStatus(
                read: { try await calls.status(token) },
                foreground: foreground,
                clock: clock,
                timings: timings,
                emit: emit
            )
        }
    }

    private func statusOutcome(_ outcome: StatusPoll) {
        switch outcome {
        case .read(let status):
            statusRead(status)
        case .failed:
            if state.status != nil {
                update { $0.statusProblem = .stale }
            }
        case .ended(let error):
            var notFound = false
            if case .notFound = error {
                notFound = true
            }
            if notFound {
                dropCheckout()
            }
            update { state in
                state.step = .status
                state.statusProblem = notFound ? .notFound : .failed
            }
        }
    }

    private func statusRead(_ status: StorefrontRequestStatus) {
        let step: StorefrontStep = state.step == .payment && status.status == .awaitingPayment ? .payment : .status
        // The page closes first, so VoiceOver says the new status once it is gone.
        if status.status != .awaitingPayment {
            dropCheckout()
        }
        update { state in
            state.step = step
            state.status = status
            state.statusProblem = nil
            if step != .payment {
                state.notice = nil
            }
        }
        if reportedStatus != status.status {
            reportedStatus = status.status
            report(.statusChanged(status.status))
        }
    }

    /// The request no longer awaits payment: its page closes and is not offered again, here or after
    /// a restart.
    private func dropCheckout() {
        guard checkoutURL != nil else {
            return
        }
        checkoutURL = nil
        paymentPage = nil
        update { $0.paymentPageKept = false }
        let calls = self.calls
        tasks.drops.append(Task {
            // The kept page goes with the next read that finds the request paid, if not now.
            try? await calls.dropCheckout()
        })
    }

    private func stopStatus() {
        tasks.polling?.cancel()
        tasks.polling = nil
        trackingToken = nil
        checkoutURL = nil
        paymentPage = nil
        reportedStatus = nil
        update { $0.paymentPageKept = false }
    }

    /// Drops everything the patient entered, the confirmation and the answers included.
    private func dropEntries() {
        verificationToken = nil
        codeRequestedAt = nil
        verifiedUntil = nil
        confirmingAgain = false
        answers = nil
        update { state in
            state.email = ""
            state.code = ""
            state.verifiedEmail = nil
            state.profile = [:]
            state.address = AddressDraft()
            state.pharmacyEmail = ""
            state.accepted = []
            state.problems = [:]
            state.notice = nil
        }
    }

    /// Passes `event` to the app; while another screen covers this one, when it shows again.
    private func report(_ event: RxStorefrontEvent) {
        if visible {
            onEvent(event)
        } else {
            waiting.append(event)
        }
    }

    /// VoiceOver hears a new step by its title, and a change of status or a notice once, when its
    /// text changes. Nothing while the payment page or another screen of the app covers the flow
    /// (the patient may be typing card details). Of the time another screen covered it, nothing
    /// later either; of the time its own payment page took it off the screen, the step and the
    /// text it ended with, once the flow shows again (`appeared()`).
    private func accessibilityChanges(from old: StorefrontState) {
        if !visible && hiddenByPaymentPage {
            return
        }
        guard visible, paymentPage == nil else {
            lastAnnouncement = announcementText(state, bundle: bundle)
            announcedStep = state.step
            return
        }
        announceChanges(since: old.step)
    }

    /// Posts the step's title when it is not `step`, and the announcement when its text is not the
    /// last one said.
    private func announceChanges(since step: StorefrontStep?) {
        if state.step != step {
            screenChanged(storefrontText(paneTitle(state.step), bundle: bundle))
        }
        announcedStep = state.step
        let text = announcementText(state, bundle: bundle)
        if text != lastAnnouncement {
            lastAnnouncement = text
            if let text = text {
                announce(text)
            }
        }
    }
}

private let stepsWithBack: Set<StorefrontStep> = [.code, .questionnaire, .details, .address, .review]

/// The API's fields of the address and the pharmacy, and the flow's keys for them.
private let refusedAddressFields: [String: String] = {
    var fields: [String: String] = [:]
    for field in AddressDraft.fields {
        fields["delivery_address." + field] = field
    }
    fields["pharmacy_email"] = pharmacyEmailField
    return fields
}()

private let profileFieldsKey = "profile_fields"
private let tooLargeMessage = "Request body too large"
private let cannotPayMessage = "This storefront cannot take payments right now"

/// The feature `RxError.featureUnavailable(feature:)` names for a questionnaire with file or
/// signature questions.
let fileQuestionsFeature = "file_questions"

/// Why the storefront could not be loaded, as the patient is told.
private func loadProblem(for error: RxError) -> LoadProblem {
    switch error {
    case .network, .timeout:
        return .offline
    case .validation(let fields, let messages) where fields.isEmpty && messages == [cannotPayMessage]:
        return .cannotPay
    default:
        return .server
    }
}

/// What a step says about a failed call.
private func notice(for error: RxError) -> StorefrontNotice {
    switch error {
    case .network, .timeout:
        return .offline
    case .rateLimited:
        return .rateLimited
    default:
        return .server
    }
}

/// The step's title, which VoiceOver says when the step shows.
func paneTitle(_ step: StorefrontStep) -> StorefrontText {
    switch step {
    case .loading:
        return .loading
    case .loadFailed:
        return .loadFailed
    case .unavailable, .refused:
        return .unavailable
    case .email:
        return .emailTitle
    case .code:
        return .codeTitle
    case .questionnaire:
        return .questionnaireTitle
    case .details:
        return .detailsTitle
    case .address:
        return .addressTitle
    case .review:
        return .reviewTitle
    case .payment:
        return .paymentTitle
    case .status:
        return .statusTitle
    }
}

/// The headline and the text of the status `state` shows.
func statusTexts(_ state: StorefrontState) -> (headline: StorefrontText, detail: StorefrontText?) {
    switch state.statusProblem {
    case .notFound?:
        return (.statusNotFound, .statusNotFoundDetail)
    case .failed?:
        return (.statusFailed, .statusFailedDetail)
    case .stale?, nil:
        break
    }
    guard let status = state.status?.status else {
        return (.statusChecking, nil)
    }
    switch status {
    case .awaitingPayment:
        return (.statusAwaitingPayment, state.canPayAgain ? .statusAwaitingPaymentOpenDetail : .statusAwaitingPaymentDetail)
    case .paymentFailed:
        return (.statusPaymentFailed, .statusPaymentFailedDetail)
    case .awaitingReview:
        return (.statusAwaitingReview, .statusAwaitingReviewDetail)
    case .inReview:
        return (.statusInReview, .statusInReviewDetail)
    case .signed:
        return (.statusSigned, .statusSignedDetail)
    case .declined:
        return (.statusDeclined, .statusDeclinedDetail)
    case .refunded:
        return (.statusRefunded, .statusRefundedDetail)
    case .needsAttention:
        return (.statusNeedsAttention, .statusNeedsAttentionDetail)
    case .unknown:
        return (.statusUnknown, .statusUnknownDetail)
    }
}

/// Where the prescription of a request in `status` goes, or went; nothing for a request that sends
/// none (declined, refunded, or not paid).
func destinationText(_ status: StorefrontStatus) -> StorefrontText? {
    switch status {
    case .signed:
        return .destinationSent
    case .declined, .refunded, .paymentFailed:
        return nil
    case .awaitingPayment, .awaitingReview, .inReview, .needsAttention, .unknown:
        return .destination
    }
}

/// What VoiceOver hears for `state`: its notice, else on the payment and status steps the status,
/// followed by the stale line when the status could not be updated.
func announcementText(_ state: StorefrontState, bundle: Bundle = storefrontBundle) -> String? {
    if let notice = state.notice {
        return storefrontText(notice.text, bundle: bundle)
    }
    guard state.step == .payment || state.step == .status else {
        return nil
    }
    let headline = storefrontText(statusTexts(state).headline, bundle: bundle)
    if state.statusProblem == .stale {
        return headline + ". " + storefrontText(.statusStale, bundle: bundle)
    }
    return headline
}

/// A page the payment can open on: `https` with a host. The only other one is a page on the API's
/// own origin when the API itself is plain `http`, which the production API never is.
func isPaymentPage(_ url: URL, apiBaseURL: URL) -> Bool {
    guard
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let host = page.host, !host.isEmpty,
        let scheme = page.scheme?.lowercased()
    else {
        return false
    }
    if scheme == "https" {
        return true
    }
    guard let api = URLComponents(url: apiBaseURL, resolvingAgainstBaseURL: false) else {
        return false
    }
    return scheme == "http"
        && api.scheme?.lowercased() == "http"
        && host.lowercased() == api.host?.lowercased()
        && page.port == api.port
}

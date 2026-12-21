import Combine
import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// Where the questionnaire screen is. The raw value names the state in its accessibility
/// identifier, `rx_questionnaire_state_<raw value>`.
enum QuestionnairePhase: String, CaseIterable, Hashable {
    /// The questionnaire is loading, or the page has not shown it yet.
    case loading
    /// The page shows the questionnaire.
    case ready
    /// The SDK sends the answers.
    case submitting
    /// The API accepted the answers; the screen reported `.completed`.
    case sent
    /// The questionnaire could not be loaded or shown; the screen offers to try again.
    case loadFailed = "load_failed"
    /// The questionnaire cannot be filled in; the screen reported `.failed`.
    case unavailable
    /// The patient closed the questionnaire; the screen reported `.cancelled`.
    case closed
}

enum LoadFailure: Hashable {
    case network
    case other
}

/// What the screen shows. `pageIndex` and `pageCount` are the page's, from its `pageChanged`.
struct QuestionnaireState: Equatable {
    var phase: QuestionnairePhase = .loading
    var pageIndex = 0
    var pageCount = 0
    var loadFailure: LoadFailure?

    /// The patient can close the questionnaire: not while the answers are on their way, nor after a
    /// result.
    var canClose: Bool {
        phase == .loading || phase == .ready || phase == .loadFailed
    }

    /// The screen keeps the patient on it: while the answers are on their way, leaving would lose
    /// their result, and a second visit would send them again, as a second anamnesis.
    var holdsNavigation: Bool {
        phase == .submitting
    }
}

/// The texts the page shows after a failed submit, in the app's language.
struct SubmitMessages: Equatable {
    let invalid: String
    let offline: String
    let failed: String
    let tooLarge: String
}

/// Answers one page: it hands a native message to the page that posted the message.
@MainActor
final class PageReply {
    private let send: (String) -> Void

    init(_ send: @escaping (String) -> Void) {
        self.send = send
    }

    func callAsFunction(_ message: String) {
        send(message)
    }
}

/// The feature of `RxError.featureUnavailable` when the app cannot load the SDK's page.
let rendererFeature = "renderer"

/// The tasks of one session. They are cancelled when the session goes away.
private final class SessionTasks {
    var load: Task<Void, Never>?
    var submit: Task<Void, Never>?

    deinit {
        load?.cancel()
        submit?.cancel()
    }
}

/// One questionnaire on screen, from loading to its one result. It answers the page's messages:
/// only from the main frame of the page's own origin, and never anything that is not one of the
/// page's messages. The host gets `.completed` only once the SDK's own submit returned the
/// anamnesis uid; no message of the page can complete the questionnaire.
///
/// It knows nothing of WebKit: the screen hands it the page's messages with their frame and
/// origin, and the page's answers go through the `PageReply` of the page's `ready`.
@MainActor
final class QuestionnaireSession: ObservableObject {
    @Published private(set) var state = QuestionnaireState()

    /// Grows each time the page has to be loaded into a new web view (its web process ended).
    @Published private(set) var pageGeneration = 0

    var logger: RxLogger?

    /// The submit of the screen: the questionnaire client's, or the caller's.
    var submitter: (@Sendable ([String: RxJSON]) async throws -> String)?

    var messages = SubmitMessages(invalid: "", offline: "", failed: "", tooLarge: "")

    /// The page's look, from the screen's theme; `init` waits for it.
    var settings: PageSettings? {
        didSet {
            sendInit()
        }
    }

    private var loader: (@Sendable () async throws -> QuestionnaireContent)?
    private var content: QuestionnaireContent?
    private var reply: PageReply?
    private var initSent = false
    private var submitting = false
    private var finished = false
    private var receiver: ((RxQuestionnaireResult) -> Void)?
    private var pending: RxQuestionnaireResult?
    private let tasks = SessionTasks()

    /// Whether the screen reported its result.
    var hasResult: Bool {
        finished
    }

    /// Loads the content with `load`, once per session.
    func start(_ load: @escaping @Sendable () async throws -> QuestionnaireContent) {
        guard loader == nil else {
            return
        }
        loader = load
        readContent()
    }

    /// Delivers the result to `onResult`, also one that came while no screen was attached.
    func attach(_ onResult: @escaping (RxQuestionnaireResult) -> Void) {
        receiver = onResult
        if let result = pending {
            pending = nil
            onResult(result)
        }
    }

    func detach() {
        receiver = nil
    }

    /// The patient closed the questionnaire.
    func close() {
        guard !finished, state.canClose else {
            return
        }
        state = QuestionnaireState(phase: .closed)
        finish(.cancelled)
    }

    /// "Try again" after a load failure: loads the content again, or the page into a new web view.
    func retry() {
        guard !finished, state.phase == .loadFailed else {
            return
        }
        if content == nil {
            readContent()
        } else {
            state = QuestionnaireState()
            pageGeneration += 1
        }
    }

    /// The page's web process ended: the page and its answers are gone. While the answers are on
    /// their way, the submit's answer decides what follows.
    func rendererGone() {
        reply = nil
        initSent = false
        if !finished && state.phase != .submitting {
            state = QuestionnaireState(phase: .loadFailed, loadFailure: .other)
        }
    }

    /// The page itself did not load: one of its own files is not in the app, or WebKit could not
    /// load it. Trying again cannot fix it. While the answers are on their way, the submit's answer
    /// decides the result.
    func pageLoadFailed() {
        if state.phase == .submitting {
            return
        }
        fail(.featureUnavailable(feature: rendererFeature))
    }

    /// A message the page posted, as text, with the posting frame's `origin` and whether it is the
    /// main frame; `reply` answers that page.
    func onPageMessage(_ data: String?, origin: PageOrigin, isMainFrame: Bool, reply: PageReply) {
        guard isMainFrame, origin == Renderer.origin else {
            log("questionnaire_message_refused", .warning)
            return
        }
        guard let message = parsePageMessage(data) else {
            log("questionnaire_message_ignored", .warning)
            return
        }
        if finished {
            return
        }
        switch message {
        case .ready:
            self.reply = reply
            initSent = false
            sendInit()
        case let .pageChanged(index, count):
            if state.phase == .loading || state.phase == .ready {
                state = QuestionnaireState(phase: .ready, pageIndex: index, pageCount: count)
            }
        case .submit(let data):
            submit(data)
        case .closeRequested:
            close()
        case .error(let code):
            pageError(code)
        case .oversized:
            answersTooLarge()
        }
    }

    /// Waits until the load and the submit under way, if any, have ended: for tests.
    func idle() async {
        while true {
            let running = [tasks.load, tasks.submit]
            for task in running {
                await task?.value
            }
            if [tasks.load, tasks.submit] == running {
                return
            }
        }
    }

    private func readContent() {
        guard let load = loader, !finished else {
            return
        }
        state = QuestionnaireState()
        tasks.load = Task { [weak self] in
            do {
                let content = try await load()
                self?.contentLoaded(content)
            } catch let error as RxError {
                self?.loadFailed(error)
            } catch {
                if !Task.isCancelled {
                    self?.loadFailed(nil)
                }
            }
        }
    }

    private func contentLoaded(_ content: QuestionnaireContent) {
        self.content = content
        sendInit()
    }

    /// `error` is `nil` for a failure that is not an `RxError`.
    private func loadFailed(_ error: RxError?) {
        switch error {
        case .notFound?:
            fail(.notFound)
        case .server(let status)? where (200...299).contains(status):
            fail(.server(status: status))
        case .network?, .timeout?:
            state = QuestionnaireState(phase: .loadFailed, loadFailure: .network)
        default:
            state = QuestionnaireState(phase: .loadFailed, loadFailure: .other)
        }
    }

    /// Sends `init` once the page is ready and the content and the look are known.
    private func sendInit() {
        guard !initSent, !finished, let reply = reply, let content = content, let settings = settings else {
            return
        }
        initSent = true
        reply(initMessage(content, settings))
    }

    private func submit(_ data: [String: RxJSON]) {
        guard let submitter = submitter, state.phase == .ready, !submitting else {
            log("questionnaire_message_ignored", .warning)
            return
        }
        // The page that sent the answers; a page loaded since then expects no answer.
        let page = reply
        state.phase = .submitting
        submitting = true
        tasks.submit = Task { [weak self] in
            let outcome: Result<String, Error>
            do {
                outcome = .success(try await submitter(data))
            } catch {
                outcome = .failure(error)
            }
            if Task.isCancelled {
                return
            }
            self?.submitEnded(outcome, page: page)
        }
    }

    private func submitEnded(_ outcome: Result<String, Error>, page: PageReply?) {
        submitting = false
        switch outcome {
        case .success(let uid):
            if let page = page, page === reply {
                page(submitResultMessage(nil))
            }
            state = QuestionnaireState(phase: .sent)
            finish(.completed(anamnesisUid: uid))
        case .failure(let error):
            submitFailed(error as? RxError, page: page)
        }
    }

    /// The page posted a message too long to read, which only answers with large files can be: the
    /// patient is told they are too large, as the server would, and nothing is sent.
    private func answersTooLarge() {
        guard let page = reply, state.phase == .ready, !submitting else {
            log("questionnaire_message_ignored", .warning)
            return
        }
        page(submitResultMessage(messages.tooLarge))
    }

    /// `error` is `nil` for a failure that is not an `RxError`, which only the internal model view's
    /// caller can throw: it gets the general text.
    private func submitFailed(_ error: RxError?, page: PageReply?) {
        if case .notFound? = error {
            fail(.notFound)
            return
        }
        guard let page = page, page === reply else {
            // The page that held the answers is gone; a new one starts from the beginning.
            state = QuestionnaireState(phase: .loadFailed, loadFailure: .other)
            return
        }
        let text: String
        switch error {
        case _ where isAnswersTooLarge(error):
            text = messages.tooLarge
        case .validation?:
            text = messages.invalid
        case .network?, .timeout?:
            text = messages.offline
        default:
            text = messages.failed
        }
        // The page goes back to the form with the patient's answers and shows the text.
        state.phase = .ready
        page(submitResultMessage(text))
    }

    private func pageError(_ code: String) {
        log("questionnaire_page_error", .error, ["code": pageErrorCodes.contains(code) ? code : "unknown"])
        // While the answers are on their way, the submit's answer decides the result.
        if renderFailures.contains(code) && state.phase != .submitting {
            // The page cannot render the model: as if the questionnaire's answer had not the
            // documented shape.
            fail(.server(status: 200))
        }
    }

    private func fail(_ error: RxError) {
        if finished {
            // The screen keeps showing how it ended.
            return
        }
        state = QuestionnaireState(phase: .unavailable)
        finish(.failed(error))
    }

    private func finish(_ result: RxQuestionnaireResult) {
        if finished {
            return
        }
        finished = true
        if let onResult = receiver {
            onResult(result)
        } else {
            pending = result
        }
    }

    private func log(_ name: String, _ level: RxLogLevel, _ attributes: [String: String] = [:]) {
        logger?.log(RxLogEvent(name: name, level: level, attributes: attributes))
    }
}

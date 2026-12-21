#if os(iOS)
import SwiftUI
import UIKit
import WebKit
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleUI

/// The questionnaire `questionnaireId` for the patient to fill in, in your `RxTheme`: a header with
/// your logo, the page's progress and "Close", and the questionnaire's pages in `locale` (English,
/// German or Czech; any other language shows the questionnaire's default language). The
/// questionnaire's own theme from the RxScale admin styles the pages, with your colours and font on
/// top.
///
/// The pages run in a web view from the SDK's own copy of the renderer. They load nothing from the
/// network but the questionnaire's images, from the origin of your `RxEnvironment`: the SDK loads
/// the questionnaire and its products, and submits the answers itself. `onResult` receives exactly
/// one result, on the main thread:
/// - `.completed(anamnesisUid:)` once the API accepted the answers;
/// - `.cancelled` when the patient taps "Close" (or presses Escape on a keyboard);
/// - `.failed(_:)` when the questionnaire cannot be filled in.
///
/// When the server refuses the answers, or they cannot be sent, the page stays on the patient's
/// page with their answers and says why, so they can send them again. When the questionnaire
/// cannot be loaded, the screen offers to try again.
///
/// While the answers are being sent, the screen hides the navigation bar's back button and turns
/// off the swipe-down of a sheet, so that the patient cannot leave before the result arrives;
/// everything else is your navigation's. Inside a `UINavigationController` of your own, turn off its
/// `interactivePopGestureRecognizer` for that time as well (see the README).
///
/// The answers live only in the page's memory: they do not survive the screen leaving the view
/// hierarchy, nor the end of the app. A dark-mode switch keeps the page and its answers, with the
/// colours it started with.
///
/// File questions use WebKit's own picker, which offers to take a photo: your app's `Info.plist`
/// needs `NSCameraUsageDescription`, or iOS ends the app when the patient chooses the camera.
///
/// For UI automation, the screen has stable accessibility identifiers:
/// `rx_questionnaire_state_<state>` and `rx_questionnaire_<element>` (see the README).
public struct RxQuestionnaireView: View {
    private let rx: RxScale
    private let questionnaireId: String
    private let locale: Locale
    private let onResult: (RxQuestionnaireResult) -> Void

    /// - Parameters:
    ///   - rx: your `RxScale`; its theme styles the screen and the pages.
    ///   - questionnaireId: the questionnaire's uid from the RxScale admin.
    ///   - locale: the language of the questionnaire's pages.
    ///   - onResult: receives the screen's one result on the main thread.
    public init(
        rx: RxScale,
        questionnaireId: String,
        locale: Locale,
        onResult: @escaping (RxQuestionnaireResult) -> Void
    ) {
        self.rx = rx
        self.questionnaireId = questionnaireId
        self.locale = locale
        self.onResult = onResult
    }

    public var body: some View {
        let client = rx.questionnaires
        let questionnaireId = self.questionnaireId
        QuestionnaireContainer(
            rx: rx,
            locale: locale,
            load: { try await loadContent(client, questionnaireId) },
            submit: { data in try await client.submit(questionnaireId: questionnaireId, data: data) },
            onResult: onResult
        )
            // Another questionnaire starts over with a new page.
            .id(QuestionnaireInstance.questionnaire(questionnaireId))
            // A container, so an identifier the app sets on this view names one element (the
            // screen's scroll view) instead of each element inside. The state's identifier sits on
            // the content inside the scroll view and stays in place.
            .accessibilityElement(children: .contain)
    }
}

/// `RxQuestionnaireView` for a questionnaire the caller already has: its `model`, `theme` and
/// `products`, with the caller's `submit`, whose answer becomes `.completed(anamnesisUid:)`.
///
/// The page belongs to `model`: another model (by `==`) starts over with a new page, and the
/// answers given to the old one are dropped; an equal one keeps the page. `theme` and `products`
/// are read when the page loads, with the model: a change of either alone keeps the page as it is.
///
/// `submit` fails with an `RxError`, which the screen treats as it treats
/// `QuestionnaireClient.submit(questionnaireId:data:)`'s: a `.validation` whose one message is the
/// server's `Request body too large` shows the "too large" text, and `.notFound` ends the screen
/// with `.failed`. Any other error keeps the page and its answers with the general "could not be
/// sent" text.
@_spi(RxScaleInternal)
public struct RxQuestionnaireModelView: View {
    private let rx: RxScale
    private let model: [String: RxJSON]
    private let theme: [String: RxJSON]?
    private let products: [QuestionnaireProduct]
    private let locale: Locale
    private let submit: @Sendable ([String: RxJSON]) async throws -> String
    private let onResult: (RxQuestionnaireResult) -> Void

    public init(
        rx: RxScale,
        model: [String: RxJSON],
        theme: [String: RxJSON]?,
        products: [QuestionnaireProduct],
        locale: Locale,
        submit: @escaping @Sendable ([String: RxJSON]) async throws -> String,
        onResult: @escaping (RxQuestionnaireResult) -> Void
    ) {
        self.rx = rx
        self.model = model
        self.theme = theme
        self.products = products
        self.locale = locale
        self.submit = submit
        self.onResult = onResult
    }

    public var body: some View {
        let content = QuestionnaireContent(model: model, theme: theme, products: products)
        QuestionnaireContainer(
            rx: rx,
            locale: locale,
            load: { content },
            // The Swift 5 mode warning here is no race: `submit` is `@Sendable` as stored and as passed.
            submit: submit,
            onResult: onResult
        )
            // The page belongs to the model: another model starts over with a new page.
            .id(QuestionnaireInstance.model(model))
            .accessibilityElement(children: .contain)
    }
}

/// One questionnaire screen: its state lives as long as the view keeps its identity.
@MainActor
struct QuestionnaireContainer: View {
    private let rx: RxScale
    private let locale: Locale
    private let submit: @Sendable ([String: RxJSON]) async throws -> String
    private let onResult: (RxQuestionnaireResult) -> Void
    @StateObject private var holder: QuestionnaireHolder

    init(
        rx: RxScale,
        locale: Locale,
        load: @escaping @Sendable () async throws -> QuestionnaireContent,
        submit: @escaping @Sendable ([String: RxJSON]) async throws -> String,
        onResult: @escaping (RxQuestionnaireResult) -> Void
    ) {
        self.rx = rx
        self.locale = locale
        self.submit = submit
        self.onResult = onResult
        _holder = StateObject(wrappedValue: QuestionnaireHolder(
            font: rx.configuration.theme.font,
            logger: rx.configuration.logger,
            load: load,
            imageOrigin: Renderer.imageOrigin(of: rx.configuration.environment.baseURL)
        ))
    }

    var body: some View {
        // The app's latest closures receive the result and send the answers.
        let _ = holder.update(submit: submit, onResult: onResult)
        QuestionnaireThemedScreen(holder: holder, session: holder.session, locale: locale)
            .rxScaleTheme(rx)
            .onAppear {
                holder.appeared()
            }
            .onDisappear {
                holder.disappeared()
            }
    }
}

/// The screen inside the app's theme: it reads the resolved colours and the font for the page.
@MainActor
struct QuestionnaireThemedScreen: View {
    @ObservedObject var holder: QuestionnaireHolder
    @ObservedObject var session: QuestionnaireSession
    let locale: Locale

    @Environment(\.rxScaleColors) private var colors
    @Environment(\.rxScaleFont) private var font
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let state = session.state
        let settings = PageSettings(
            colors: pageColors(colors, darkTheme: colorScheme == .dark),
            hasAppFont: font != nil,
            locale: languageTag(locale)
        )
        QuestionnaireScreen(
            state: state,
            onClose: { session.close() },
            onRetry: { session.retry() }
        ) {
            RendererPage(
                holder: holder,
                generation: session.pageGeneration,
                background: colors.background,
                rulesReady: holder.rulesReady
            )
                // While the screen's own state covers the page, VoiceOver does not reach the page.
                .accessibilityHidden(state.phase != .ready)
                .accessibilityIdentifier(QuestionnaireIdentifier.page)
        }
            // Leaving while the answers are on their way would lose their result, and a second
            // visit would send them again, as a second anamnesis: back and swipe-down wait for the
            // API's answer.
            .navigationBarBackButtonHidden(state.holdsNavigation)
            .interactiveDismissDisabled(state.holdsNavigation)
            // The look goes to the page once, with its init. A later change, such as a dark-mode
            // switch, keeps the page and its answers with the colours it started with.
            .task(id: settings) { @MainActor in
                session.settings = settings
            }
            .task(id: questionnaireAnnouncement(state)) { @MainActor in
                if let text = questionnaireAnnouncement(state) {
                    announceForVoiceOver(text)
                }
            }
    }
}

/// Has VoiceOver say `text` after what it is saying now.
@MainActor
func announceForVoiceOver(_ text: String) {
    let announcement = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
    UIAccessibility.post(notification: .announcement, argument: announcement)
}

/// The page's web view inside the screen. The web view belongs to the holder, which keeps it while
/// SwiftUI makes this view again; this view only places it.
struct RendererPage: UIViewRepresentable {
    let holder: QuestionnaireHolder
    let generation: Int
    let background: Color
    /// Makes SwiftUI update the view when the request rules are ready and the page can be made.
    let rulesReady: Bool

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(background)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        container.backgroundColor = UIColor(background)
        guard let page = holder.page(generation: generation, background: UIColor(background)) else {
            return
        }
        if page.superview !== container {
            for view in container.subviews {
                view.removeFromSuperview()
            }
            page.frame = container.bounds
            page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(page)
        }
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        for view in container.subviews {
            view.removeFromSuperview()
        }
    }
}

/// Keeps one questionnaire screen's session and its web view, so that SwiftUI making the screen's
/// views again does not load the page again. Both go when the screen leaves the view hierarchy for
/// good. A new web view is made for each page generation: after the web process ended.
@MainActor
final class QuestionnaireHolder: ObservableObject, RendererPageEvents {
    /// How many holders were made: each is a new page. A test counts them to check the screen's
    /// identity.
    private(set) static var made = 0

    let session = QuestionnaireSession()

    /// The request rules are compiled: the page can be made.
    @Published private(set) var rulesReady = false

    private let files: RendererFiles
    private let requestRules: @MainActor () async throws -> WKContentRuleList
    private let load: @Sendable () async throws -> QuestionnaireContent
    private var onResult: (RxQuestionnaireResult) -> Void = { _ in }
    private var rules: WKContentRuleList?
    private var started = false
    private var webView: WKWebView?
    private var webViewGeneration = -1
    private var reply: PageReply?
    /// The current web view's delegate: its first load is its own.
    private var delegate: RendererDelegate?
    private let messages = PageMessageProxy()

    /// `files` and `requestRules` are the bundle's page with the app's `font` and the SDK's
    /// request rules, both allowing images from `imageOrigin` only; tests give their own.
    init(
        font: RxFont?,
        logger: RxLogger?,
        load: @escaping @Sendable () async throws -> QuestionnaireContent,
        imageOrigin: String = Renderer.productionImageOrigin,
        files: RendererFiles? = nil,
        requestRules: (@MainActor () async throws -> WKContentRuleList)? = nil
    ) {
        Self.made += 1
        self.files = files ?? RendererFiles.bundled(font: font, imageOrigin: imageOrigin)
        self.requestRules = requestRules ?? { try await RequestRules.load(imageOrigin: imageOrigin) }
        self.load = load
        session.logger = logger
        session.messages = submitMessages()
        messages.receiver = self
    }

    /// The app's latest submit and result handler.
    func update(
        submit: @escaping @Sendable ([String: RxJSON]) async throws -> String,
        onResult: @escaping (RxQuestionnaireResult) -> Void
    ) {
        session.submitter = submit
        self.onResult = onResult
    }

    func appeared() {
        session.attach { [weak self] result in
            self?.onResult(result)
        }
        guard !started else {
            return
        }
        started = true
        session.start(load)
        let requestRules = self.requestRules
        Task { [weak self] in
            do {
                let rules = try await requestRules()
                self?.rulesCompiled(rules)
            } catch {
                // Without its request rules the page is not loaded at all: the screen ends with
                // featureUnavailable("renderer").
                self?.session.pageLoadFailed()
            }
        }
    }

    func disappeared() {
        session.detach()
    }

    private func rulesCompiled(_ rules: WKContentRuleList) {
        self.rules = rules
        rulesReady = true
    }

    /// The web view of page `generation`, made and loaded when there is none yet; `nil` until the
    /// request rules are ready, and after the screen's result.
    func page(generation: Int, background: UIColor) -> WKWebView? {
        if let webView = webView, webViewGeneration == generation {
            return webView
        }
        guard let rules = rules, !session.hasResult else {
            return nil
        }
        webView?.stopLoading()
        let handler = RendererSchemeHandler(files: files) { [weak self] in
            self?.session.pageLoadFailed()
        }
        let configuration = rendererConfiguration(schemeHandler: handler, messages: messages, rules: rules)
        let delegate = RendererDelegate()
        delegate.receiver = self
        let created = rendererWebView(configuration: configuration, delegate: delegate, background: background)
        self.delegate = delegate
        webView = created
        webViewGeneration = generation
        reply = PageReply { [weak created] message in
            created?.callAsyncJavaScript(
                Renderer.receiveScript,
                arguments: ["message": message],
                in: nil,
                in: .page,
                completionHandler: nil
            )
        }
        delegate.initialNavigation = created.load(URLRequest(url: Renderer.pageURL))
        return created
    }

    /// A message of the page, as WebKit hands it over.
    func pageMessage(_ message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        pageMessage(
            message.body as? String,
            from: message.webView,
            origin: PageOrigin(scheme: origin.`protocol`, host: origin.host, port: origin.port),
            isMainFrame: message.frameInfo.isMainFrame
        )
    }

    /// A message `page` posted from a frame of `origin`. A message of a web view that is not the
    /// screen's page any more is dropped; the session checks the frame and the origin.
    func pageMessage(_ body: String?, from page: WKWebView?, origin: PageOrigin, isMainFrame: Bool) {
        guard let current = webView, page === current, let reply = reply else {
            return
        }
        session.onPageMessage(body, origin: origin, isMainFrame: isMainFrame, reply: reply)
    }

    func pageDidNotLoad(_ page: WKWebView) {
        if page === webView {
            session.pageLoadFailed()
        }
    }

    func webProcessEnded(_ page: WKWebView) {
        if page === webView {
            session.rendererGone()
        }
    }
}
#endif

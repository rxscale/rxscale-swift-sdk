#if os(iOS)
import UIKit
import WebKit

/// The content rules of `Renderer.requestRules(imageOrigin:)`, compiled once per launch for each
/// image origin. A page's web view is made only after they are, so the page never loads without them.
@MainActor
enum RequestRules {
    private static var compiled: [String: WKContentRuleList] = [:]

    struct CompileError: Error {}

    static func load(imageOrigin: String) async throws -> WKContentRuleList {
        if let list = compiled[imageOrigin] {
            return list
        }
        let store: WKContentRuleListStore? = WKContentRuleListStore.default()
        guard let store = store else {
            throw CompileError()
        }
        let list: WKContentRuleList = try await withCheckedThrowingContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: Renderer.requestRulesIdentifier(imageOrigin: imageOrigin),
                encodedContentRuleList: Renderer.requestRules(imageOrigin: imageOrigin)
            ) { ruleList, error in
                if let ruleList = ruleList {
                    continuation.resume(returning: ruleList)
                } else {
                    continuation.resume(throwing: error ?? CompileError())
                }
            }
        }
        compiled[imageOrigin] = list
        return list
    }
}

/// Serves `RendererFiles` on the SDK's scheme. A page file that is not in the app is answered `404`
/// and reported through `onPageFileMissing`: the page cannot start without it.
@MainActor
final class RendererSchemeHandler: NSObject, WKURLSchemeHandler {
    private let files: RendererFiles
    private let onPageFileMissing: () -> Void

    init(files: RendererFiles, onPageFileMissing: @escaping () -> Void) {
        self.files = files
        self.onPageFileMissing = onPageFileMissing
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let request = urlSchemeTask.request
        let answer = files.answer(url: request.url, method: request.httpMethod)
        guard
            let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(answer.body)
        urlSchemeTask.didFinish()
        if answer.pageFileMissing {
            onPageFileMissing()
        }
    }

    /// Every task is answered at once in `start`, so there is nothing to stop.
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

/// Hands what the page posts to `receiver`. The user content controller keeps its handlers, so
/// this one holds the screen weakly.
@MainActor
final class PageMessageProxy: NSObject, WKScriptMessageHandler {
    weak var receiver: QuestionnaireHolder?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        receiver?.pageMessage(message)
    }
}

/// What a page's web view tells the screen that holds it.
@MainActor
protocol RendererPageEvents: AnyObject {
    /// The first load of `page` failed.
    func pageDidNotLoad(_ page: WKWebView)

    /// The web process of `page` ended.
    func webProcessEnded(_ page: WKWebView)
}

/// The page's navigation and what it may ask of the device: it navigates nowhere but to its first
/// load, opens no window, gets no camera, microphone or motion sensors, and shows no link previews
/// or menus. A failure of its first load, and the end of its web process, go to `receiver`.
@MainActor
final class RendererDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var receiver: RendererPageEvents?

    /// The navigation of the SDK's own load of the page.
    var initialNavigation: WKNavigation?

    private var initialLoadPending = true

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let allowed = allowsNavigation(
            to: navigationAction.request.url,
            isMainFrame: navigationAction.targetFrame?.isMainFrame ?? false,
            initialLoadPending: initialLoadPending
        )
        if allowed {
            initialLoadPending = false
        }
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === initialNavigation {
            receiver?.pageDidNotLoad(webView)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === initialNavigation {
            receiver?.pageDidNotLoad(webView)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        receiver?.webProcessEnded(webView)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    /// A file question's camera (`getUserMedia`) and the microphone are refused.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// The configuration of a page's web view: the SDK's scheme served by `schemeHandler`, the page's
/// messages to `messages` (in the page's own content world), the request rules, and a data store
/// that keeps nothing on the device. `rules` is `nil` only in tests.
@MainActor
func rendererConfiguration(
    schemeHandler: WKURLSchemeHandler,
    messages: WKScriptMessageHandler,
    rules: WKContentRuleList?
) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    // No cookies, storage or cache outlive the web view: the answers stay in its memory only.
    configuration.websiteDataStore = .nonPersistent()
    configuration.setURLSchemeHandler(schemeHandler, forURLScheme: Renderer.scheme)
    configuration.userContentController.add(messages, name: Renderer.bridgeName)
    if let rules = rules {
        configuration.userContentController.add(rules)
    }
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.dataDetectorTypes = []
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    configuration.allowsAirPlayForMediaPlayback = false
    configuration.allowsPictureInPictureMediaPlayback = false
    return configuration
}

/// A web view for the page with `configuration`, `delegate` as its navigation and UI delegate, no
/// link previews and no back and forward gestures, on `background` until the page paints.
@MainActor
func rendererWebView(
    configuration: WKWebViewConfiguration,
    delegate: RendererDelegate,
    background: UIColor
) -> WKWebView {
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = delegate
    webView.uiDelegate = delegate
    webView.allowsLinkPreview = false
    webView.allowsBackForwardNavigationGestures = false
    webView.isOpaque = false
    webView.backgroundColor = background
    webView.scrollView.backgroundColor = background
    return webView
}
#endif

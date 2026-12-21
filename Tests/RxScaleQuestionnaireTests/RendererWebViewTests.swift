#if os(iOS)
import UIKit
import WebKit
import XCTest
@testable import RxScaleQuestionnaire

/// A scheme task that records what the handler answered. Its isolation is the protocol's.
private final class RecordingSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private(set) var response: URLResponse?
    private(set) var body = Data()
    private(set) var finished = false
    private(set) var failure: Error?

    init(_ url: URL) {
        request = URLRequest(url: url)
    }

    func didReceive(_ response: URLResponse) {
        self.response = response
    }

    func didReceive(_ data: Data) {
        body.append(data)
    }

    func didFinish() {
        finished = true
    }

    func didFailWithError(_ error: Error) {
        failure = error
    }
}

/// A script message handler that does nothing, for configurations under test.
private final class SilentMessages: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
}

/// The web view's setup, without loading a page: that needs the demo app's UI test.
@MainActor
final class RendererWebViewTests: XCTestCase {
    func testTheConfigurationKeepsNothingOnTheDeviceAndServesTheSDKsScheme() {
        let handler = RendererSchemeHandler(files: RendererFiles(directory: nil, font: nil)) {}
        let configuration = rendererConfiguration(schemeHandler: handler, messages: SilentMessages(), rules: nil)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent, "drafts in memory only")
        XCTAssertTrue(configuration.urlSchemeHandler(forURLScheme: "rxscale-sdk") === handler)
        XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        XCTAssertEqual(configuration.dataDetectorTypes, [])
        XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, .all)
        XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
        XCTAssertFalse(configuration.allowsPictureInPictureMediaPlayback)
    }

    func testTheWebViewHasNoLinkPreviewsNoGesturesAndTheSDKsDelegate() {
        let handler = RendererSchemeHandler(files: RendererFiles(directory: nil, font: nil)) {}
        let configuration = rendererConfiguration(schemeHandler: handler, messages: SilentMessages(), rules: nil)
        let delegate = RendererDelegate()
        let webView = rendererWebView(configuration: configuration, delegate: delegate, background: .white)
        XCTAssertFalse(webView.allowsLinkPreview)
        XCTAssertFalse(webView.allowsBackForwardNavigationGestures)
        XCTAssertTrue(webView.navigationDelegate === delegate)
        XCTAssertTrue(webView.uiDelegate === delegate)
        if #available(iOS 16.4, *) {
            XCTAssertFalse(webView.isInspectable, "the page cannot be inspected from a Mac")
        }
    }

    /// WebKit finds the delegates' methods by their Objective-C selectors. A method whose Swift
    /// signature only nearly matches WebKit's is not called at all, so each one is checked by the
    /// selector WebKit calls.
    func testWebKitFindsEveryDelegateMethod() {
        let delegate = RendererDelegate()
        for selector in [
            "webView:decidePolicyForNavigationAction:decisionHandler:",
            "webView:didFailProvisionalNavigation:withError:",
            "webView:didFailNavigation:withError:",
            "webViewWebContentProcessDidTerminate:",
            "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:",
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:",
            "webView:requestDeviceOrientationAndMotionPermissionForOrigin:initiatedByFrame:decisionHandler:",
            "webView:contextMenuConfigurationForElement:completionHandler:",
        ] {
            XCTAssertTrue(delegate.responds(to: NSSelectorFromString(selector)), selector)
        }
        XCTAssertTrue(PageMessageProxy().responds(to: NSSelectorFromString("userContentController:didReceiveScriptMessage:")))
        let handler = RendererSchemeHandler(files: RendererFiles(directory: nil, font: nil)) {}
        XCTAssertTrue(handler.responds(to: NSSelectorFromString("webView:startURLSchemeTask:")))
        XCTAssertTrue(handler.responds(to: NSSelectorFromString("webView:stopURLSchemeTask:")))
    }

    func testTheSchemeHandlerAnswersWithTheFilesAndReportsAMissingPageFile() throws {
        var missing = 0
        let page = Data("<!doctype html>".utf8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rx-questionnaire-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try page.write(to: folder.appendingPathComponent("renderer.html"))
        let handler = RendererSchemeHandler(files: RendererFiles(directory: folder, font: nil)) {
            missing += 1
        }
        let webView = WKWebView(frame: .zero)

        let served = RecordingSchemeTask(Renderer.pageURL)
        handler.webView(webView, start: served)
        XCTAssertEqual((served.response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((served.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
        XCTAssertEqual(served.body, page)
        XCTAssertTrue(served.finished)
        XCTAssertEqual(missing, 0)

        let script = RecordingSchemeTask(try XCTUnwrap(URL(string: "rxscale-sdk://questionnaire/renderer/renderer.js")))
        handler.webView(webView, start: script)
        XCTAssertEqual((script.response as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertTrue(script.finished)
        XCTAssertEqual(missing, 1, "a page file that is not in the app is reported")

        let other = RecordingSchemeTask(try XCTUnwrap(URL(string: "rxscale-sdk://questionnaire/logo.png")))
        handler.webView(webView, start: other)
        XCTAssertEqual((other.response as? HTTPURLResponse)?.statusCode, 404)
        XCTAssertEqual(missing, 1, "anything else is not")
    }

    func testTheRequestRulesCompileOncePerImageOrigin() async throws {
        let rules = try await RequestRules.load(imageOrigin: Renderer.productionImageOrigin)
        XCTAssertEqual(rules.identifier, Renderer.requestRulesIdentifier(imageOrigin: Renderer.productionImageOrigin))
        let again = try await RequestRules.load(imageOrigin: Renderer.productionImageOrigin)
        XCTAssertTrue(again === rules, "compiled once")
        let dev = try await RequestRules.load(imageOrigin: "http://localhost:5000")
        XCTAssertFalse(dev === rules, "another environment has its own rules")
        XCTAssertNotEqual(dev.identifier, rules.identifier)
    }
}
#endif

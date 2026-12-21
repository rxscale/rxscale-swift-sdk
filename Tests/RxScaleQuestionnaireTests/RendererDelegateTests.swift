#if os(iOS)
import UIKit
import WebKit
import XCTest
@testable import RxScaleQuestionnaire

/// WebKit's own instances of its classes keep their state in storage that only WebKit fills, and
/// their `dealloc` tears that storage down. The fakes below are made with `init()`, which fills
/// none, so none of them is ever released: each one is kept here for the life of the test process.
@MainActor
private var keptFakes: [AnyObject] = []

@MainActor
private func kept<Fake: AnyObject>(_ fake: Fake) -> Fake {
    keptFakes.append(fake)
    return fake
}

/// A frame of a navigation action: the main frame, or a frame inside it.
private final class FakeFrame: WKFrameInfo {
    private let main: Bool

    init(isMainFrame: Bool) {
        main = isMainFrame
        super.init()
    }

    override var isMainFrame: Bool {
        main
    }
}

/// A navigation to `url` in `target`; `nil` is a new window.
private final class FakeNavigationAction: WKNavigationAction {
    private let fakeRequest: URLRequest
    private let target: WKFrameInfo?

    init(url: URL, target: WKFrameInfo?) {
        fakeRequest = URLRequest(url: url)
        self.target = target
        super.init()
    }

    override var request: URLRequest {
        fakeRequest
    }

    override var targetFrame: WKFrameInfo? {
        target
    }
}

/// WebKit makes no `WKSecurityOrigin` outside a page (its `init` is unavailable). The permission
/// methods under test never read the origin, so a plain object stands in for one.
@MainActor
private func placeholderOrigin() -> WKSecurityOrigin {
    kept(unsafeBitCast(NSObject(), to: WKSecurityOrigin.self))
}

/// What a page's web view reported, in order.
@MainActor
private final class RecordedPageEvents: RendererPageEvents {
    private(set) var events: [String] = []

    func pageDidNotLoad(_ page: WKWebView) {
        events.append("did not load")
    }

    func webProcessEnded(_ page: WKWebView) {
        events.append("process ended")
    }
}

/// `RendererDelegate`'s answers, by calling its methods as WebKit does. `RendererWebViewTests`
/// checks that WebKit finds them.
@MainActor
final class RendererDelegateTests: XCTestCase {
    /// Every policy the delegate answered for a navigation to `url` in `target`.
    private func policies(
        _ delegate: RendererDelegate,
        _ page: WKWebView,
        _ url: URL,
        _ target: WKFrameInfo?
    ) -> [WKNavigationActionPolicy] {
        var answered: [WKNavigationActionPolicy] = []
        delegate.webView(page, decidePolicyFor: kept(FakeNavigationAction(url: url, target: target))) { policy in
            answered.append(policy)
        }
        return answered
    }

    func testTheDelegateAllowsTheFirstLoadOfThePageAndCancelsEverythingElse() throws {
        let page = WKWebView(frame: .zero)
        let main = kept(FakeFrame(isMainFrame: true))
        let inner = kept(FakeFrame(isMainFrame: false))
        let images = try XCTUnwrap(URL(string: "https://api.rxscale.com/"))

        let delegate = RendererDelegate()
        XCTAssertEqual(policies(delegate, page, Renderer.pageURL, main), [.allow], "the SDK's load of the page")
        XCTAssertEqual(policies(delegate, page, Renderer.pageURL, main), [.cancel], "the page again: a reload")
        XCTAssertEqual(policies(delegate, page, images, main), [.cancel], "a link")

        let first = RendererDelegate()
        XCTAssertEqual(policies(first, page, images, main), [.cancel], "a link before the page")
        XCTAssertEqual(policies(first, page, Renderer.pageURL, inner), [.cancel], "the page in a frame")
        XCTAssertEqual(policies(first, page, Renderer.pageURL, nil), [.cancel], "the page in a new window")
        XCTAssertEqual(policies(first, page, Renderer.pageURL, main), [.allow], "what was cancelled used up nothing")
    }

    func testTheDelegateOpensNoWindow() throws {
        let delegate = RendererDelegate()
        let opened = delegate.webView(
            WKWebView(frame: .zero),
            createWebViewWith: WKWebViewConfiguration(),
            for: kept(FakeNavigationAction(url: try XCTUnwrap(URL(string: "https://example.com/")), target: nil)),
            windowFeatures: kept(WKWindowFeatures())
        )
        XCTAssertNil(opened)
    }

    func testTheDelegateDeniesTheCameraTheMicrophoneAndMotion() {
        let delegate = RendererDelegate()
        let page = WKWebView(frame: .zero)
        let origin = placeholderOrigin()
        let frame = kept(FakeFrame(isMainFrame: true))
        for type in [WKMediaCaptureType.camera, .microphone, .cameraAndMicrophone] {
            var answered: [WKPermissionDecision] = []
            delegate.webView(page, requestMediaCapturePermissionFor: origin, initiatedByFrame: frame, type: type) { decision in
                answered.append(decision)
            }
            XCTAssertEqual(answered, [.deny], "media capture type \(type.rawValue)")
        }
        var motion: [WKPermissionDecision] = []
        delegate.webView(page, requestDeviceOrientationAndMotionPermissionFor: origin, initiatedByFrame: frame) { decision in
            motion.append(decision)
        }
        XCTAssertEqual(motion, [.deny], "device orientation and motion")
    }

    /// A navigation the delegate cancelled fails with WebKit's "interrupted" error. Only a failure of
    /// the SDK's own load means that the page cannot be shown.
    func testOnlyAFailureOfTheSDKsOwnLoadIsReported() {
        let delegate = RendererDelegate()
        let events = RecordedPageEvents()
        delegate.receiver = events
        let page = WKWebView(frame: .zero)
        let load = kept(WKNavigation())
        let other = kept(WKNavigation())
        delegate.initialNavigation = load
        let failure = URLError(.cannotConnectToHost)

        delegate.webView(page, didFailProvisionalNavigation: other, withError: failure)
        delegate.webView(page, didFail: other, withError: failure)
        XCTAssertEqual(events.events, [], "another navigation's failures")

        delegate.webView(page, didFailProvisionalNavigation: load, withError: failure)
        XCTAssertEqual(events.events, ["did not load"])
        delegate.webView(page, didFail: load, withError: failure)
        XCTAssertEqual(events.events, ["did not load", "did not load"])

        delegate.webViewWebContentProcessDidTerminate(page)
        XCTAssertEqual(events.events, ["did not load", "did not load", "process ended"])
    }
}
#endif

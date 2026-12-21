#if os(iOS)
import SwiftUI
import UIKit
import WebKit
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) @testable import RxScaleQuestionnaire

private let ready = #"{"type":"ready"}"#
private let firstOfTwoPages = #"{"type":"pageChanged","index":0,"count":2}"#
private let submit = #"{"type":"submit","data":{"height_cm":172}}"#

/// The page's three files as a blank page that posts nothing, so that a test's messages are the
/// page's only ones.
private func blankPageFiles() throws -> RendererFiles {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rx-blank-page-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("<!doctype html><title>blank</title>".utf8).write(to: folder.appendingPathComponent("renderer.html"))
    try Data().write(to: folder.appendingPathComponent("renderer.js"))
    try Data().write(to: folder.appendingPathComponent("renderer.css"))
    return RendererFiles(directory: folder, font: nil)
}

/// The results a screen reported, by name.
@MainActor
private final class ResultNames {
    private(set) var names: [String] = []

    func record(_ result: RxQuestionnaireResult) {
        names.append(resultName(result))
    }
}

/// The holder of one screen, as `QuestionnaireContainer` drives it: the blank page, the test's
/// content and submit, its results in `results`.
@MainActor
private func screenHolder(
    results: ResultNames,
    submit: @escaping @Sendable ([String: RxJSON]) async throws -> String = { _ in "anamnesis-0001" },
    requestRules: @escaping @MainActor () async throws -> WKContentRuleList = { try await RequestRules.load(imageOrigin: Renderer.productionImageOrigin) }
) throws -> QuestionnaireHolder {
    let holder = QuestionnaireHolder(
        font: nil,
        logger: nil,
        load: { testContent },
        files: try blankPageFiles(),
        requestRules: requestRules
    )
    holder.update(submit: submit) { result in
        results.record(result)
    }
    return holder
}

/// A holder whose screen appeared and whose request rules are ready.
@MainActor
private func appearedHolder(
    results: ResultNames,
    submit: @escaping @Sendable ([String: RxJSON]) async throws -> String = { _ in "anamnesis-0001" }
) async throws -> QuestionnaireHolder {
    let holder = try screenHolder(results: results, submit: submit)
    holder.appeared()
    await eventually("the request rules are ready") { holder.rulesReady }
    return holder
}

/// `QuestionnaireHolder` between WebKit and the session: the page is made only behind the request
/// rules, and only the current page's messages and events reach the session.
@MainActor
final class QuestionnaireHolderTests: XCTestCase {
    private func post(_ holder: QuestionnaireHolder, _ text: String, from page: WKWebView?) {
        holder.pageMessage(text, from: page, origin: Renderer.origin, isMainFrame: true)
    }

    func testThePageIsMadeOnlyOnceTheRequestRulesAreReady() async throws {
        let results = ResultNames()
        let holder = try screenHolder(results: results)
        XCTAssertNil(holder.page(generation: 0, background: .white), "no page before the request rules")

        holder.appeared()
        await eventually("the request rules are ready") { holder.rulesReady }
        let page = try XCTUnwrap(holder.page(generation: 0, background: .white))
        XCTAssertTrue(holder.page(generation: 0, background: .white) === page, "one web view per generation")
        let next = try XCTUnwrap(holder.page(generation: 1, background: .white))
        XCTAssertFalse(next === page, "a new web view for the next generation")

        holder.session.close()
        XCTAssertEqual(results.names, ["cancelled"])
        XCTAssertNil(holder.page(generation: 2, background: .white), "no page after the screen's result")
    }

    func testRequestRulesThatDoNotCompileEndTheScreenWithoutAPage() async throws {
        let results = ResultNames()
        let holder = try screenHolder(results: results, requestRules: { throw RequestRules.CompileError() })
        holder.appeared()
        await eventually("the screen ended") { holder.session.hasResult }
        XCTAssertEqual(results.names, ["failed featureUnavailable(renderer)"])
        XCTAssertEqual(holder.session.state.phase, .unavailable)
        XCTAssertFalse(holder.rulesReady)
        XCTAssertNil(holder.page(generation: 0, background: .white), "no page without the request rules")
    }

    func testAMessageOfAWebViewThatIsNotThePageReachesNoSession() async throws {
        let holder = try await appearedHolder(results: ResultNames())
        let page = try XCTUnwrap(holder.page(generation: 0, background: .white))

        post(holder, firstOfTwoPages, from: WKWebView(frame: .zero))
        post(holder, firstOfTwoPages, from: nil)
        XCTAssertEqual(holder.session.state.phase, .loading, "another web view's message, and one without a web view")

        post(holder, firstOfTwoPages, from: page)
        XCTAssertEqual(holder.session.state, QuestionnaireState(phase: .ready, pageIndex: 0, pageCount: 2))

        // The page of the next generation replaces it: the old one's messages are dropped.
        let next = try XCTUnwrap(holder.page(generation: 1, background: .white))
        post(holder, #"{"type":"closeRequested"}"#, from: page)
        XCTAssertEqual(holder.session.state.phase, .ready, "the replaced page's message")
        post(holder, #"{"type":"closeRequested"}"#, from: next)
        XCTAssertEqual(holder.session.state.phase, .closed)
    }

    func testOnlyTheCurrentPagesLoadFailureAndProcessEndReachTheSession() async throws {
        let results = ResultNames()
        let holder = try await appearedHolder(results: results)
        let page = try XCTUnwrap(holder.page(generation: 0, background: .white))
        let other = WKWebView(frame: .zero)

        holder.pageDidNotLoad(other)
        holder.webProcessEnded(other)
        XCTAssertEqual(holder.session.state.phase, .loading, "another web view's load failure and process end")
        XCTAssertEqual(results.names, [])

        holder.webProcessEnded(page)
        XCTAssertEqual(holder.session.state, QuestionnaireState(phase: .loadFailed, loadFailure: .other))
        holder.pageDidNotLoad(page)
        XCTAssertEqual(holder.session.state.phase, .unavailable)
        XCTAssertEqual(results.names, ["failed featureUnavailable(renderer)"])
    }

    /// What the screen's back button and swipe-down read: held from the page's submit until the
    /// server answered. Whether SwiftUI applies the two modifiers is not visible to a unit test.
    func testTheNavigationIsHeldWhileThePagesAnswersAreOnTheirWay() async throws {
        let answer = Pending<String>()
        let sent = Counter()
        let results = ResultNames()
        let holder = try await appearedHolder(results: results) { _ in
            _ = await sent.next()
            return try await answer.value()
        }
        let page = try XCTUnwrap(holder.page(generation: 0, background: .white))
        post(holder, ready, from: page)
        post(holder, firstOfTwoPages, from: page)
        XCTAssertFalse(holder.session.state.holdsNavigation)

        post(holder, submit, from: page)
        XCTAssertTrue(holder.session.state.holdsNavigation, "while the answers are on their way")
        await eventually("the answers were sent") { sent.count == 1 }
        XCTAssertTrue(holder.session.state.holdsNavigation)

        answer.fail(RxError.validation(fields: [:], messages: []))
        await eventually("the page has the answers back") { holder.session.state.phase == .ready }
        XCTAssertFalse(holder.session.state.holdsNavigation)
        XCTAssertEqual(results.names, [])
    }
}

/// A SwiftUI view in a window, as an app shows it.
@MainActor
private final class HostedView {
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    private let host: UIHostingController<AnyView>

    init(_ view: AnyView) {
        host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
    }

    func show(_ view: AnyView) {
        host.rootView = view
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// Which page the screens keep: a page lives as long as its screen's holder, and
/// `QuestionnaireHolder.made` counts the holders.
@MainActor
final class QuestionnaireIdentityTests: XCTestCase {
    private func modelView(_ rx: RxScale, _ model: [String: RxJSON], theme: [String: RxJSON]? = nil) -> AnyView {
        AnyView(
            RxQuestionnaireModelView(
                rx: rx,
                model: model,
                theme: theme,
                products: [],
                locale: Locale(identifier: "en"),
                submit: { _ in "anamnesis-0001" },
                onResult: { _ in }
            )
        )
    }

    func testAnotherModelMakesANewPageAndAnEqualOneKeepsIt() async {
        let rx = stubbedRxScale()
        let first: [String: RxJSON] = ["title": .string("Example questionnaire")]
        let second: [String: RxJSON] = ["title": .string("Another example questionnaire")]
        let before = QuestionnaireHolder.made

        let hosted = HostedView(modelView(rx, first))
        await eventually("the screen made its page") { QuestionnaireHolder.made == before + 1 }

        hosted.show(modelView(rx, first, theme: ["themeName": .string("default")]))
        await letOthersRun()
        XCTAssertEqual(QuestionnaireHolder.made, before + 1, "an equal model, with another theme and new closures, keeps the page")

        hosted.show(modelView(rx, second))
        await eventually("another model made a new page") { QuestionnaireHolder.made == before + 2 }

        hosted.show(modelView(rx, second))
        await letOthersRun()
        XCTAssertEqual(QuestionnaireHolder.made, before + 2, "the same model again keeps the page")
        hosted.close()
    }

    func testAnotherQuestionnaireMakesANewPageAndTheSameOneKeepsIt() async {
        let rx = stubbedRxScale()
        func screen(_ questionnaireId: String) -> AnyView {
            AnyView(RxQuestionnaireView(rx: rx, questionnaireId: questionnaireId, locale: Locale(identifier: "en")) { _ in })
        }
        let before = QuestionnaireHolder.made

        let hosted = HostedView(screen("questionnaire-0001"))
        await eventually("the screen made its page") { QuestionnaireHolder.made == before + 1 }

        hosted.show(screen("questionnaire-0001"))
        await letOthersRun()
        XCTAssertEqual(QuestionnaireHolder.made, before + 1, "the same questionnaire keeps the page")

        hosted.show(screen("questionnaire-0002"))
        await eventually("another questionnaire made a new page") { QuestionnaireHolder.made == before + 2 }
        hosted.close()
    }
}
#endif

import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

private let ready = #"{"type":"ready"}"#
private let answers: [String: RxJSON] = [
    "current_medication": .string("Example Medicine 20 mg"),
    "height_cm": .number(172),
]
private let submit = #"{"type":"submit","data":{"current_medication":"Example Medicine 20 mg","height_cm":172}}"#

/// The questionnaire screen's state machine, without a web view: the Android
/// `QuestionnaireSessionTest`, case by case. The page is a `FakePage` that posts what the real page
/// posts and records what the session answers; the submit is the test's, answered with
/// `harness.answer`.
@MainActor
final class QuestionnaireSessionTests: XCTestCase {
    func testTheReadyPageGetsTheContentAsInit() async {
        let harness = SessionHarness()
        let session = await harness.session()
        let page = FakePage(session)
        page.post(ready)
        XCTAssertEqual(page.received, [initMessage(testContent, testSettings)])
        XCTAssertEqual(session.state.phase, .loading)
        page.post(#"{"type":"pageChanged","index":1,"count":2}"#)
        XCTAssertEqual(session.state, QuestionnaireState(phase: .ready, pageIndex: 1, pageCount: 2))
    }

    func testInitWaitsForTheContentAndForTheLook() async {
        let content = Pending<QuestionnaireContent>()
        let session = QuestionnaireSession()
        session.start {
            try await content.value()
        }
        let page = FakePage(session)
        page.post(ready)
        XCTAssertEqual(page.received, [], "no content yet")
        content.complete(testContent)
        await session.idle()
        XCTAssertEqual(page.received, [], "no look yet")
        session.settings = testSettings
        XCTAssertEqual(page.types(), ["init"])
        session.settings = testSettings
        XCTAssertEqual(page.types(), ["init"], "init goes once")
    }

    func testAMessageFromAnotherFrameOrOriginIsRefused() async {
        let harness = SessionHarness()
        let session = await harness.session()
        let pages = [
            FakePage(session, isMainFrame: false),
            FakePage(session, origin: PageOrigin(scheme: "https", host: "example.com", port: 0)),
            FakePage(session, origin: PageOrigin(scheme: "http", host: "questionnaire", port: 0)),
            FakePage(session, origin: PageOrigin(scheme: "rxscale-sdk", host: "questionnaire", port: 8080)),
            FakePage(session, origin: PageOrigin(scheme: "rxscale-sdk", host: "example.com", port: 0)),
            // An opaque origin, as WebKit names a sandboxed or data: frame.
            FakePage(session, origin: PageOrigin(scheme: "", host: "", port: 0)),
        ]
        for page in pages {
            page.post(ready)
            page.post(#"{"type":"closeRequested"}"#)
            page.post(submit)
            XCTAssertEqual(page.received, [], "\(page.origin) main=\(page.isMainFrame)")
        }
        await letOthersRun()
        XCTAssertEqual(harness.results, [])
        XCTAssertEqual(harness.submitted, [])
        XCTAssertFalse(harness.events.values.isEmpty)
        for event in harness.events.values {
            XCTAssertEqual(event.name, "questionnaire_message_refused")
            XCTAssertEqual(event.attributes, [:])
        }
    }

    func testTheOriginIsComparedWithoutCase() {
        XCTAssertEqual(PageOrigin(scheme: "RxScale-SDK", host: "Questionnaire", port: 0), testOrigin)
    }

    func testAForgedCompletedMessageNeverReachesTheHost() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(#"{"type":"completed","anamnesis_uid":"anamnesis-9999"}"#)
        page.post(#"{"type":"submitResult","ok":true}"#)
        FakePage(session, isMainFrame: false).post(#"{"type":"completed","anamnesis_uid":"anamnesis-9999"}"#)
        await letOthersRun()
        XCTAssertEqual(harness.results, [])
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(
            harness.eventNames,
            ["questionnaire_message_ignored", "questionnaire_message_ignored", "questionnaire_message_refused"]
        )
    }

    func testTheHostGetsCompletedOnlyAfterTheSubmitReturnedTheUid() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        await eventually("the answers were sent") { harness.submitted.count == 1 }
        XCTAssertEqual(harness.submitted, [answers])
        XCTAssertEqual(session.state.phase, .submitting)
        XCTAssertEqual(harness.results, [], "nothing before the server's answer")
        XCTAssertEqual(page.types(), ["init"])

        harness.answer.complete("anamnesis-0001")
        await session.idle()
        XCTAssertEqual(harness.results, ["completed anamnesis-0001"])
        XCTAssertEqual(page.received.last, submitResultMessage(nil))
        XCTAssertEqual(session.state.phase, .sent)
    }

    func testASecondSubmitWhileTheFirstIsUnderWayIsNotSent() async {
        let harness = SessionHarness()
        let (_, page) = await harness.showing()
        page.post(submit)
        page.post(submit)
        await eventually("the first answers were sent") { harness.submitted.count == 1 }
        await letOthersRun()
        XCTAssertEqual(harness.submitted.count, 1)
    }

    func testAnswersAreSentOnlyWhileThePageShowsTheQuestionnaire() async {
        let harness = SessionHarness()
        let session = await harness.session()
        let page = FakePage(session)
        page.post(ready)
        // The page got its init but has not shown a page yet.
        page.post(submit)
        await letOthersRun()
        XCTAssertEqual(harness.submitted, [])
        XCTAssertEqual(session.state.phase, .loading)
        XCTAssertEqual(harness.eventNames, ["questionnaire_message_ignored"])
        page.post(#"{"type":"pageChanged","index":0,"count":2}"#)
        page.post(submit)
        await eventually("the answers were sent") { harness.submitted.count == 1 }
        XCTAssertEqual(harness.submitted, [answers])
    }

    func testAPageChangeWhileTheAnswersAreOnTheirWayChangesNothing() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        page.post(#"{"type":"pageChanged","index":1,"count":2}"#)
        XCTAssertEqual(session.state, QuestionnaireState(phase: .submitting, pageIndex: 0, pageCount: 2))
        XCTAssertFalse(session.state.canClose, "no Close while sending")
        session.close()
        harness.answer.complete("anamnesis-0001")
        await session.idle()
        XCTAssertEqual(harness.results, ["completed anamnesis-0001"])
    }

    func testAPageFailureWhileTheAnswersAreOnTheirWayDoesNotDecideTheResult() async {
        for code in ["render_failed", "invalid_init"] {
            let harness = SessionHarness()
            let (session, page) = await harness.showing()
            page.post(submit)
            page.post("{\"type\":\"error\",\"code\":\"\(code)\"}")
            XCTAssertEqual(session.state.phase, .submitting, code)
            XCTAssertEqual(harness.results, [], code)
            harness.answer.complete("anamnesis-0001")
            await session.idle()
            XCTAssertEqual(harness.results, ["completed anamnesis-0001"], code)
            XCTAssertEqual(session.state.phase, .sent, code)
        }
    }

    func testAPageFailureWhileTheAnswersAreOnTheirWayLeavesAFailedSendToItsUsualAnswer() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        page.post(#"{"type":"error","code":"render_failed"}"#)
        harness.answer.fail(RxError.server(status: 502))
        await session.idle()
        XCTAssertEqual(page.received.last, submitResultMessage("failed"))
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(harness.results, [])
    }

    func testA400KeepsThePageAndItsAnswersAndTheNextSubmitCanSucceed() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        harness.answer.fail(RxError.validation(fields: [:], messages: []))
        await session.idle()
        XCTAssertEqual(page.received.last, submitResultMessage("invalid"))
        XCTAssertEqual(page.types().filter { $0 == "init" }.count, 1, "the page is not loaded again")
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(harness.results, [])

        harness.answer = Pending()
        harness.answer.complete("anamnesis-0002")
        page.post(#"{"type":"pageChanged","index":1,"count":2}"#)
        page.post(submit)
        await session.idle()
        XCTAssertEqual(harness.results, ["completed anamnesis-0002"])
    }

    func testAFailedSendSaysWhyAndOffersToSendAgain() async {
        let cases: [(RxError, String)] = [
            (.server(status: 502), "failed"),
            (.network(underlying: URLError(.networkConnectionLost)), "offline"),
            (.timeout, "offline"),
            (.rateLimited(retryAfter: nil), "failed"),
            (.server(status: 500), "failed"),
            (.validation(fields: [:], messages: ["Request body too large"]), "too large"),
            (.validation(fields: [:], messages: ["height_cm is invalid"]), "invalid"),
        ]
        for (error, text) in cases {
            let harness = SessionHarness()
            let (session, page) = await harness.showing()
            page.post(submit)
            harness.answer.fail(error)
            await session.idle()
            XCTAssertEqual(page.received.last, submitResultMessage(text), "\(error)")
            XCTAssertEqual(session.state.phase, .ready, "\(error)")
            XCTAssertEqual(harness.results, [], "\(error)")
        }
    }

    /// Swift has no unchecked exceptions: an error of the submit that is not an `RxError` (only the
    /// internal model view's caller can throw one) gets the general "could not be sent" text.
    func testASubmitErrorThatIsNotAnRxErrorKeepsThePageWithTheGeneralText() async {
        struct OtherError: Error {}
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        harness.answer.fail(OtherError())
        await session.idle()
        XCTAssertEqual(page.received.last, submitResultMessage("failed"))
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(harness.results, [])
    }

    /// The internal model view's caller may give up inside its submit, on a timeout of its own: its
    /// `CancellationError` comes while the session's own task goes on. The page comes back with the
    /// patient's answers and the general text, and the patient can send again. Only the cancellation
    /// of the session's own task reports nothing.
    func testASubmitThatTimesOutInsideItselfLetsThePatientSendAgain() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        session.submitter = { _ in
            // The work the submit waits for runs out of time and is cancelled, and so is its answer.
            let slow = Task<String, Error> {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return "anamnesis-0009"
            }
            slow.cancel()
            return try await slow.value
        }
        page.post(submit)
        // Bounded, so that a send that never ends fails this test in seconds.
        await eventually("the page has the send's answer") { page.received.last == submitResultMessage("failed") }
        XCTAssertEqual(page.received.last, submitResultMessage("failed"), "the page gets the general text, not silence")
        XCTAssertEqual(session.state.phase, .ready, "the page is back with the answers, not stuck sending")
        XCTAssertEqual(harness.results, [], "a timeout inside the submit is no result")

        session.submitter = { _ in "anamnesis-0003" }
        page.post(submit)
        await eventually("the second send ended") { !harness.results.isEmpty }
        XCTAssertEqual(harness.results, ["completed anamnesis-0003"], "the patient can send again")
    }

    func testASubmitToAQuestionnaireThatIsGoneFails() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        harness.answer.fail(RxError.notFound)
        await session.idle()
        XCTAssertEqual(harness.results, ["failed notFound"])
        XCTAssertEqual(session.state.phase, .unavailable)
    }

    func testClosingReportsCancelledOnceAndNotWhileTheAnswersAreOnTheirWay() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        session.close()
        page.post(#"{"type":"closeRequested"}"#)
        XCTAssertEqual(harness.results, [])

        harness.answer.fail(RxError.server(status: 502))
        await session.idle()
        page.post(#"{"type":"closeRequested"}"#)
        session.close()
        XCTAssertEqual(harness.results, ["cancelled"])
        XCTAssertEqual(session.state.phase, .closed)
    }

    func testAModelThePageCannotRenderFails() async {
        for code in ["render_failed", "invalid_init"] {
            let harness = SessionHarness()
            let (session, page) = await harness.showing()
            page.post("{\"type\":\"error\",\"code\":\"\(code)\"}")
            XCTAssertEqual(harness.results, ["failed server(200)"], code)
            XCTAssertEqual(session.state.phase, .unavailable, code)
        }
    }

    func testAnInvalidMessageErrorIsLoggedByItsCodeOnly() async {
        let harness = SessionHarness()
        let (_, page) = await harness.showing()
        page.post(#"{"type":"error","code":"invalid_message"}"#)
        page.post(#"{"type":"error","code":"Example Medicine 20 mg"}"#)
        XCTAssertEqual(harness.results, [])
        XCTAssertEqual(harness.events.values.map { $0.attributes }, [["code": "invalid_message"], ["code": "unknown"]])
        XCTAssertEqual(harness.events.values.map { $0.level }, [.error, .error])
        XCTAssertEqual(Set(harness.eventNames), ["questionnaire_page_error"])
    }

    func testTheHostGetsExactlyOneResult() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        harness.answer.complete("anamnesis-0001")
        await session.idle()
        page.post(#"{"type":"closeRequested"}"#)
        page.post(#"{"type":"error","code":"render_failed"}"#)
        page.post(ready)
        session.close()
        session.pageLoadFailed()
        session.rendererGone()
        session.retry()
        XCTAssertEqual(harness.results, ["completed anamnesis-0001"])
        XCTAssertEqual(session.state.phase, .sent, "the screen still says the answers were sent")
        XCTAssertEqual(page.types().filter { $0 == "init" }.count, 1, "no init after the result")
        XCTAssertTrue(session.hasResult)
    }

    func testAResultWhileNoScreenIsAttachedArrivesWhenOneIs() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        session.detach()
        harness.answer.complete("anamnesis-0001")
        await session.idle()
        XCTAssertEqual(harness.results, [])
        var later: [String] = []
        session.attach { later.append(resultName($0)) }
        XCTAssertEqual(later, ["completed anamnesis-0001"])
        session.detach()
        session.attach { later.append(resultName($0)) }
        XCTAssertEqual(later.count, 1, "delivered once")
    }

    func testLoadFailuresThatTryingAgainCanFixOfferToTryAgain() async {
        let harness = SessionHarness()
        let attempts = Counter()
        let session = await harness.session {
            let attempt = await attempts.next()
            if attempt == 1 {
                throw RxError.network(underlying: URLError(.cannotConnectToHost))
            }
            if attempt == 2 {
                throw RxError.server(status: 503)
            }
            return testContent
        }
        XCTAssertEqual(session.state, QuestionnaireState(phase: .loadFailed, loadFailure: .network))
        session.retry()
        await session.idle()
        XCTAssertEqual(session.state, QuestionnaireState(phase: .loadFailed, loadFailure: .other))
        session.retry()
        await session.idle()
        XCTAssertEqual(session.state.phase, .loading)
        let page = FakePage(session)
        page.post(ready)
        XCTAssertEqual(page.types(), ["init"])
        XCTAssertEqual(harness.results, [])
    }

    func testAQuestionnaireThatDoesNotExistOrCannotBeReadFails() async {
        let cases: [(RxError, String)] = [(.notFound, "failed notFound"), (.server(status: 200), "failed server(200)")]
        for (error, name) in cases {
            let harness = SessionHarness()
            let session = await harness.session {
                throw error
            }
            XCTAssertEqual(session.state.phase, .unavailable, name)
            XCTAssertEqual(harness.results, [name])
            session.retry()
            await session.idle()
            XCTAssertEqual(harness.results.count, 1, "no retry after a result")
        }
    }

    func testADeadRendererOffersToLoadThePageAgain() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        session.rendererGone()
        XCTAssertEqual(session.state, QuestionnaireState(phase: .loadFailed, loadFailure: .other))
        let generation = session.pageGeneration
        session.retry()
        XCTAssertEqual(session.pageGeneration, generation + 1)
        XCTAssertEqual(session.state.phase, .loading)
        let newPage = FakePage(session)
        newPage.post(ready)
        XCTAssertEqual(newPage.types(), ["init"])
        XCTAssertEqual(page.received.count, 1, "the old page got nothing more")
    }

    func testASubmitThatFailsAfterItsPageDiedAnswersNoOtherPage() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        session.rendererGone()
        harness.answer.fail(RxError.server(status: 502))
        await session.idle()
        XCTAssertEqual(page.types(), ["init"])
        XCTAssertEqual(session.state, QuestionnaireState(phase: .loadFailed, loadFailure: .other))
        XCTAssertEqual(harness.results, [])
        let generation = session.pageGeneration
        session.retry()
        XCTAssertEqual(session.pageGeneration, generation + 1, "the dead page is loaded again")
        XCTAssertEqual(session.state.phase, .loading)
    }

    func testASubmitThatSucceedsAfterItsPageDiedStillCompletes() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        session.rendererGone()
        XCTAssertEqual(session.state.phase, .submitting, "the screen still says the answers are on their way")
        XCTAssertFalse(session.state.canClose, "no Close and no Try again while sending")
        session.retry()
        XCTAssertEqual(session.state.phase, .submitting)
        harness.answer.complete("anamnesis-0001")
        await session.idle()
        XCTAssertEqual(harness.results, ["completed anamnesis-0001"])
        XCTAssertEqual(page.types(), ["init"])
    }

    func testAPageThatCannotLoadFails() async {
        let harness = SessionHarness()
        let (session, _) = await harness.showing()
        session.pageLoadFailed()
        XCTAssertEqual(harness.results, ["failed featureUnavailable(renderer)"])
        XCTAssertEqual(session.state.phase, .unavailable)
        session.retry()
        XCTAssertEqual(harness.results.count, 1, "trying again cannot fix it")
    }

    func testAPageThatCannotLoadWhileTheAnswersAreOnTheirWayLeavesTheResultToTheSubmit() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        session.pageLoadFailed()
        XCTAssertEqual(session.state.phase, .submitting)
        harness.answer.complete("anamnesis-0001")
        await session.idle()
        XCTAssertEqual(harness.results, ["completed anamnesis-0001"])
    }

    func testAResultBeforeTheLoadStartedIsNotUndoneByIt() async {
        var results: [String] = []
        let loads = Counter()
        let session = QuestionnaireSession()
        session.attach { results.append(resultName($0)) }
        session.pageLoadFailed()
        session.start {
            _ = await loads.next()
            return testContent
        }
        await session.idle()
        XCTAssertEqual(loads.count, 0)
        XCTAssertEqual(session.state.phase, .unavailable)
        XCTAssertEqual(results.count, 1)
    }

    func testADeeplyNestedMessageIsIgnoredAndCrashesNothing() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(#"{"type":"submit","data":"# + String(repeating: #"{"a":"#, count: 20_000) + "1" + String(repeating: "}", count: 20_000) + "}")
        await letOthersRun()
        XCTAssertEqual(harness.submitted, [])
        XCTAssertEqual(page.types(), ["init"])
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(harness.eventNames, ["questionnaire_message_ignored"])
    }

    func testAnswersTooLongToReadAreTooLargeToSend() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(#"{"type":"submit","data":{"file":""# + String(repeating: "a", count: maxMessageLength) + #""}}"#)
        await letOthersRun()
        XCTAssertEqual(harness.submitted.count, 0, "nothing is sent")
        XCTAssertEqual(page.received.last, submitResultMessage("too large"))
        XCTAssertEqual(session.state.phase, .ready)
        XCTAssertEqual(harness.results, [])

        // Not while the page is not showing the questionnaire.
        let loading = await SessionHarness().session()
        let early = FakePage(loading)
        early.post(ready)
        early.post(String(repeating: "[", count: maxMessageLength + 1))
        XCTAssertEqual(early.types(), ["init"])
    }

    func testNoAnswerReachesALogEvent() async {
        let harness = SessionHarness()
        let (session, page) = await harness.showing()
        page.post(submit)
        harness.answer.fail(RxError.validation(fields: [:], messages: []))
        await session.idle()
        FakePage(session, isMainFrame: false).post(submit)
        page.post(#"{"type":"submit","data":"Example Medicine 20 mg"}"#)
        page.post(#"{"type":"error","code":"Example Medicine 20 mg"}"#)
        XCTAssertGreaterThanOrEqual(harness.events.values.count, 3)
        for event in harness.events.values {
            let text = event.name + String(describing: event.attributes)
            XCTAssertFalse(text.contains("Example Medicine"), text)
            XCTAssertFalse(text.contains("172"), text)
        }
    }
}

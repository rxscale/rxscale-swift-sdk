import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleQuestionnaire

/// The page's origin, as WebKit names the main frame of the SDK's page.
let testOrigin = PageOrigin(scheme: "rxscale-sdk", host: "questionnaire", port: 0)

/// The app's colours as the page receives them.
let testColors: [String: String] = [
    "primary": "#0B5FFF",
    "onPrimary": "#FFFFFF",
    "background": "#FAFAFA",
    "surface": "#FFFFFF",
    "text": "#1B1B1F",
    "textSecondary": "#45464F",
    "border": "#75777F80",
    "error": "#BA1A1A",
    "success": "#2E7D32",
]

let testModel: [String: RxJSON] = ["title": .string("Example questionnaire")]
let testTheme: [String: RxJSON] = ["themeName": .string("default")]

let testContent = QuestionnaireContent(
    model: testModel,
    theme: testTheme,
    products: [
        QuestionnaireProduct(uid: "product-0001", displayName: "Example Product One"),
        QuestionnaireProduct(uid: "product-0002", displayName: "Example Product Two"),
    ]
)

let testSettings = PageSettings(colors: testColors, hasAppFont: false, locale: "en")

let testMessages = SubmitMessages(invalid: "invalid", offline: "offline", failed: "failed", tooLarge: "too large")

/// The name of a result, for comparing results: `completed <uid>`, `cancelled` or `failed <error>`.
func resultName(_ result: RxQuestionnaireResult) -> String {
    switch result {
    case .completed(let anamnesisUid):
        return "completed \(anamnesisUid)"
    case .cancelled:
        return "cancelled"
    case .failed(let error):
        return "failed \(errorName(error))"
    }
}

/// `error`'s case, with the status of `server` and the feature of `featureUnavailable`.
func errorName(_ error: RxError) -> String {
    switch error {
    case .server(let status):
        return "server(\(status))"
    case .featureUnavailable(let feature):
        return "featureUnavailable(\(feature))"
    default:
        return errorCase(error)
    }
}

/// A value the test hands over later: whoever waits for it resumes when the test completes or
/// fails it.
@MainActor
final class Pending<Value: Sendable> {
    private var outcome: Result<Value, Error>?
    private var waiting: [CheckedContinuation<Value, Error>] = []

    func value() async throws -> Value {
        if let outcome = outcome {
            return try outcome.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            waiting.append(continuation)
        }
    }

    func complete(_ value: Value) {
        finish(.success(value))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Value, Error>) {
        outcome = result
        let continuations = waiting
        waiting = []
        for continuation in continuations {
            continuation.resume(with: result)
        }
    }
}

/// Counts calls on the main actor.
@MainActor
final class Counter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

/// What a fake page received.
@MainActor
final class Inbox {
    var received: [String] = []
}

/// The page's side of the bridge: what it posts, from which frame and origin, and what it was
/// answered.
@MainActor
final class FakePage {
    let session: QuestionnaireSession
    let origin: PageOrigin
    let isMainFrame: Bool
    let reply: PageReply
    private let inbox: Inbox

    init(_ session: QuestionnaireSession, origin: PageOrigin = testOrigin, isMainFrame: Bool = true) {
        let inbox = Inbox()
        self.session = session
        self.origin = origin
        self.isMainFrame = isMainFrame
        self.inbox = inbox
        self.reply = PageReply { text in
            inbox.received.append(text)
        }
    }

    var received: [String] {
        inbox.received
    }

    func post(_ text: String) {
        session.onPageMessage(text, origin: origin, isMainFrame: isMainFrame, reply: reply)
    }

    /// The type of each message the page received, in order.
    func types() -> [String] {
        received.compactMap { JSONValue(data: Data($0.utf8))?["type"]?.stringValue }
    }
}

/// One session as the screen drives it: its results, its log, and a submit whose answer the test
/// gives with `answer`.
@MainActor
final class SessionHarness {
    let events = Recorded<RxLogEvent>()
    private(set) var results: [String] = []
    private(set) var submitted: [[String: RxJSON]] = []
    var answer = Pending<String>()

    var eventNames: [String] {
        events.values.map { $0.name }
    }

    /// A started session with the test's content, look and texts, attached and loaded.
    func session(
        _ load: @escaping @Sendable () async throws -> QuestionnaireContent = { testContent }
    ) async -> QuestionnaireSession {
        let session = QuestionnaireSession()
        let events = self.events
        session.logger = RxLogger { event in events.append(event) }
        session.messages = testMessages
        session.submitter = { [self] data in
            try await self.submit(data)
        }
        session.attach { [self] result in
            self.results.append(resultName(result))
        }
        session.settings = testSettings
        session.start(load)
        await session.idle()
        return session
    }

    /// A session whose page is ready and shows the first of two pages.
    func showing() async -> (QuestionnaireSession, FakePage) {
        let session = await self.session()
        let page = FakePage(session)
        page.post(#"{"type":"ready"}"#)
        page.post(#"{"type":"pageChanged","index":0,"count":2}"#)
        return (session, page)
    }

    func clearResults() {
        results = []
    }

    private func submit(_ data: [String: RxJSON]) async throws -> String {
        submitted.append(data)
        return try await answer.value()
    }
}

/// Waits, a few milliseconds at a time, until `condition` holds; fails after `timeout` seconds.
@MainActor
func eventually(
    _ what: String,
    timeout: TimeInterval = 10,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () -> Bool
) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    if condition() {
        return
    }
    XCTFail("timed out waiting until \(what)", file: file, line: line)
}

/// Lets other work run for `seconds`: for checks that something did not happen.
@MainActor
func letOthersRun(seconds: TimeInterval = 0.1) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

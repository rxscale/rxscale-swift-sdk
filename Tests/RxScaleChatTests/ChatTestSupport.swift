import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// Thread-safe list for values recorded from `@Sendable` closures.
final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    var count: Int {
        values.count
    }

    func removeAll() {
        lock.lock()
        stored.removeAll()
        lock.unlock()
    }
}

/// A value set and read from any thread.
final class Shared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

/// A clock that moves only when the test moves it. Whoever sleeps on it wakes when the time reaches
/// their deadline, or with `CancellationError` when their task is cancelled.
final class ManualClock: @unchecked Sendable {
    private struct Sleeper {
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Duration = .zero
    private var sleepers: [UUID: Sleeper] = [:]
    private var started = 0

    var clock: ChatClock {
        ChatClock(
            now: { self.now },
            sleep: { duration in try await self.sleep(for: duration) }
        )
    }

    var now: Duration {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// The time now in whole milliseconds.
    var millis: Int64 {
        let components = now.components
        return components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    }

    /// How many are asleep on the clock now.
    var sleeping: Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }

    /// How many sleeps started, the ones that end at once included.
    var sleepsStarted: Int {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    /// The earliest deadline of those asleep.
    var nextDeadline: Duration? {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.values.map { $0.deadline }.min()
    }

    func advance(by duration: Duration) {
        set(to: now + duration)
    }

    /// Moves the time to `time` and wakes those whose deadline it reached.
    func set(to time: Duration) {
        lock.lock()
        current = time
        let due = sleepers.filter { $0.value.deadline <= time }
        for id in due.keys {
            sleepers.removeValue(forKey: id)
        }
        lock.unlock()
        for sleeper in due.values {
            sleeper.continuation.resume()
        }
    }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                self.started += 1
                if Task.isCancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let deadline = self.current + duration
                if deadline <= self.current {
                    self.lock.unlock()
                    continuation.resume()
                    return
                }
                self.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                self.lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            let sleeper = self.sleepers.removeValue(forKey: id)
            self.lock.unlock()
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}

/// `ManualClock` as a Swift `Clock`, whose instants are the manual clock's times: for the clock the
/// chat makes from a system clock.
struct SteppedClock: Clock {
    struct Instant: InstantProtocol {
        let offset: Swift.Duration

        func advanced(by duration: Swift.Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Swift.Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    let manual: ManualClock

    init(_ manual: ManualClock) {
        self.manual = manual
    }

    var now: Instant {
        Instant(offset: manual.now)
    }

    var minimumResolution: Swift.Duration {
        .zero
    }

    func sleep(until deadline: Instant, tolerance: Swift.Duration?) async throws {
        try await manual.sleep(for: deadline.offset - manual.now)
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
func letOthersRun(seconds: TimeInterval = 0.2) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

struct ChatTestTimeout: Error, CustomStringConvertible {
    let seconds: Double

    var description: String {
        "no result within \(seconds) s"
    }
}

/// `body`'s result, or `ChatTestTimeout` after `seconds`; `body` is cancelled then.
func withTimeout<Value: Sendable>(
    _ seconds: Double,
    _ body: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask {
            try await body()
        }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw ChatTestTimeout(seconds: seconds)
        }
        defer {
            group.cancelAll()
        }
        guard let first = try await group.next() else {
            throw ChatTestTimeout(seconds: seconds)
        }
        return first
    }
}

/// The first value of `stream` within `seconds`, or its error.
func firstValue<Element: Sendable>(_ stream: AsyncThrowingStream<Element, Error>, within seconds: Double = 10) async throws -> Element? {
    try await withTimeout(seconds) { () async throws -> Element? in
        for try await value in stream {
            return value
        }
        return nil
    }
}

/// The case name of `error`, as the fixtures write it.
func errorCase(_ error: RxError) -> String {
    switch error {
    case .network:
        return "network"
    case .timeout:
        return "timeout"
    case .rateLimited:
        return "rateLimited"
    case .notFound:
        return "notFound"
    case .validation:
        return "validation"
    case .conflict:
        return "conflict"
    case .paymentRequired:
        return "paymentRequired"
    case .server:
        return "server"
    case .unauthorized:
        return "unauthorized"
    case .featureUnavailable:
        return "featureUnavailable"
    case .tokenProvider:
        return "tokenProvider"
    }
}

/// An `RxError` in the fixtures' notation, e.g. `{"case": "server", "status": 502}`.
func fixtureJSON(_ error: RxError) -> JSONValue {
    var object: [String: JSONValue] = ["case": .string(errorCase(error))]
    switch error {
    case .network, .timeout, .notFound, .paymentRequired, .tokenProvider:
        break
    case .rateLimited(let retryAfter):
        object["retryAfter"] = retryAfter.map { JSONValue.number($0) } ?? .null
    case .validation(let fields, let messages):
        object["fields"] = JSONValue.object(fields.mapValues { list in JSONValue.array(list.map { JSONValue.string($0) }) })
        object["messages"] = .array(messages.map { JSONValue.string($0) })
    case .conflict(let message):
        object["message"] = .string(message)
    case .server(let status):
        object["status"] = .number(Double(status))
    case .unauthorized(let code):
        object["code"] = code.map { JSONValue.string($0) } ?? .null
    case .featureUnavailable(let feature):
        object["feature"] = .string(feature)
    }
    return .object(object)
}

func fixtureJSON(_ session: ChatSession) -> JSONValue {
    .object([
        "conversationUid": .string(session.conversationUid),
        "expiresAt": .number(session.expiresAt.timeIntervalSince1970),
    ])
}

func fixtureJSON(_ message: ChatMessage) -> JSONValue {
    let sender: String
    switch message.sender {
    case .patient:
        sender = "patient"
    case .doctor:
        sender = "doctor"
    case .other:
        sender = "other"
    }
    let delivery: String
    switch message.delivery {
    case .sending:
        delivery = "sending"
    case .sent:
        delivery = "sent"
    case .failed:
        delivery = "failed"
    }
    return .object([
        "uid": message.uid.map { JSONValue.string($0) } ?? .null,
        "sequenceNumber": message.sequenceNumber.map { JSONValue.number(Double($0)) } ?? .null,
        "sender": .string(sender),
        "body": .string(message.body),
        "isDeleted": .bool(message.isDeleted),
        "createdAt": .number(message.createdAt.timeIntervalSince1970),
        "clientMessageUuid": message.clientMessageUuid.map { JSONValue.string($0) } ?? .null,
        "delivery": .string(delivery),
    ])
}

/// Base64url without padding.
private func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// A JWT with `claims` and a placeholder signature: the tests only need its claims.
func testJWT(_ claims: [String: Any]) -> String {
    let header = base64URL(Data("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".utf8))
    let payload = (try? JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])) ?? Data()
    return header + "." + base64URL(payload) + ".c2lnbmF0dXJl"
}

/// The message at `sequence` of the test conversation, written a minute after the one before.
func message(_ sequence: Int, _ sender: ChatSender = .doctor, body: String? = nil, deleted: Bool = false) -> ChatMessage {
    ChatMessage(
        uid: String(format: "message-%04d", sequence),
        sequenceNumber: sequence,
        sender: sender,
        body: deleted ? "" : (body ?? "Message \(sequence)"),
        isDeleted: deleted,
        createdAt: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + 60 * sequence)),
        clientMessageUuid: nil,
        delivery: .sent
    )
}

func messages(_ range: ClosedRange<Int>) -> [ChatMessage] {
    range.map { message($0) }
}

/// A message written on this device and not sent yet.
func unsent(_ uuid: String, at date: Date, _ delivery: ChatDelivery) -> ChatMessage {
    ChatMessage(
        uid: nil,
        sequenceNumber: nil,
        sender: .patient,
        body: "Thank you.",
        isDeleted: false,
        createdAt: date,
        clientMessageUuid: uuid,
        delivery: delivery
    )
}

/// What a crash report or a log line would show of `error`: its text forms, and those of the
/// error it wraps.
func errorTexts(_ error: RxError) -> [String] {
    var texts = [String(describing: error), String(reflecting: error), error.localizedDescription]
    switch error {
    case .network(let underlying), .tokenProvider(let underlying):
        texts.append(String(describing: underlying))
        texts.append((underlying as NSError).description)
        if let url = (underlying as? URLError)?.failingURL {
            texts.append(url.absoluteString)
        }
    default:
        break
    }
    return texts
}

/// Ends the test run when one test takes longer than `limit`, and names that test on standard error.
/// `swift test` does not enforce `executionTimeAllowance`, so a test that never returns would
/// otherwise hold the whole run until the CI job's own timeout, with no name in the log.
class ChatTestCase: XCTestCase {
    static let limit: TimeInterval = 60

    private var watchdog: DispatchWorkItem?

    override func setUp() {
        super.setUp()
        let name = self.name
        let limit = Self.limit
        let watchdog = DispatchWorkItem {
            FileHandle.standardError.write(Data("\(name) ran longer than \(Int(limit)) s: ending the test run\n".utf8))
            abort()
        }
        self.watchdog = watchdog
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: watchdog)
    }

    override func tearDown() {
        watchdog?.cancel()
        watchdog = nil
        super.tearDown()
    }
}

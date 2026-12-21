import Foundation
import Security
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
import RxScaleQuestionnaire
@testable import RxScaleStorefront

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

    var clock: StorefrontClock {
        StorefrontClock(
            now: { self.now },
            sleep: { duration in try await self.sleep(for: duration) }
        )
    }

    var now: Duration {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// The time now in whole seconds.
    var seconds: Int64 {
        now.components.seconds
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
/// storefront makes from a system clock.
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

/// A wait that did not end in time.
struct BoundedWaitTimeout: Error, CustomStringConvertible {
    let what: String
    let seconds: TimeInterval

    var description: String {
        "\(what) did not end within \(seconds) s"
    }
}

/// `body`'s value, if it ends within `seconds`. Otherwise the test fails, `body` is cancelled and
/// left behind, and this throws: a call that never ends fails its test in seconds instead of holding
/// the whole test run. `body` runs in a task of its own, so even a wait that ignores cancellation
/// cannot hold this one.
@discardableResult
func bounded<Value: Sendable>(
    _ what: String,
    seconds: TimeInterval = 10,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let outcome = Shared<Result<Value, Error>?>(nil)
    let task = Task {
        do {
            outcome.value = .success(try await body())
        } catch {
            outcome.value = .failure(error)
        }
    }
    let deadline = Date().addingTimeInterval(seconds)
    while outcome.value == nil && Date() < deadline {
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    guard let result = outcome.value else {
        task.cancel()
        XCTFail("\(what) did not end within \(seconds) s", file: file, line: line)
        throw BoundedWaitTimeout(what: what, seconds: seconds)
    }
    return try result.get()
}

/// Lets other work run for `seconds`: for checks that something did not happen.
@MainActor
func letOthersRun(seconds: TimeInterval = 0.2) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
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

/// `error`'s case with the values the tests compare: `server(503)`, `featureUnavailable(storefront)`,
/// `validation(<fields>|<messages>)`.
func errorName(_ error: RxError) -> String {
    switch error {
    case .server(let status):
        return "server(\(status))"
    case .featureUnavailable(let feature):
        return "featureUnavailable(\(feature))"
    case .validation(let fields, let messages):
        let named = fields.keys.sorted().map { "\($0)=\(fields[$0] ?? [])" }
        return "validation(\(named.joined(separator: ","))|\(messages.joined(separator: ",")))"
    default:
        return errorCase(error)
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

/// Kept requests in memory, for the fixtures and the flow's tests through a client.
final class MemoryTrackingTokens: TrackingTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String: KeptRequest] = [:]

    func read(slug: String) -> KeptRequest? {
        lock.lock()
        defer { lock.unlock() }
        return requests[slug]
    }

    func write(slug: String, _ request: KeptRequest) {
        lock.lock()
        requests[slug] = request
        lock.unlock()
    }

    func dropCheckout(slug: String) {
        lock.lock()
        requests[slug]?.checkoutURL = nil
        lock.unlock()
    }

    func remove(slug: String) {
        lock.lock()
        requests[slug] = nil
        lock.unlock()
    }
}

/// Keychain items in memory: what the device's Keychain holds, which tests fill, break and read.
final class MemoryKeychain: KeychainItems, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    /// Accounts whose reads fail now, as before the device's first unlock.
    var failingReads: Set<String> {
        get { locked { failingReadsStored } }
        set { locked { failingReadsStored = newValue } }
    }

    /// Accounts whose writes fail.
    var failingWrites: Set<String> {
        get { locked { failingWritesStored } }
        set { locked { failingWritesStored = newValue } }
    }

    private var failingReadsStored: Set<String> = []
    private var failingWritesStored: Set<String> = []

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// What the Keychain holds now, by account.
    var contents: [String: Data] {
        locked { items }
    }

    subscript(account: String) -> Data? {
        get { locked { items[account] } }
        set { locked { items[account] = newValue } }
    }

    func read(account: String) -> KeychainRead {
        locked { () -> KeychainRead in
            if failingReadsStored.contains(account) {
                // What the Keychain answers before the device's first unlock.
                return .failed(status: errSecInteractionNotAllowed)
            }
            guard let data = items[account] else {
                return .missing
            }
            return .found(data)
        }
    }

    func write(account: String, data: Data) -> Bool {
        locked { () -> Bool in
            if failingWritesStored.contains(account) {
                return false
            }
            items[account] = data
            return true
        }
    }

    func delete(account: String) {
        locked {
            items[account] = nil
        }
    }

    func deleteAll() {
        locked {
            items = [:]
        }
    }
}

/// The install marker in memory: what the app's defaults hold.
final class MemoryInstallMarker: InstallMarker, @unchecked Sendable {
    private let lock = NSLock()
    private var marked: Bool

    init(isSet: Bool = true) {
        marked = isSet
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return marked
    }

    func set() {
        lock.lock()
        marked = true
        lock.unlock()
    }

    /// As when the app's defaults did not keep the marker.
    func unset() {
        lock.lock()
        marked = false
        lock.unlock()
    }
}

/// The storefront the fixtures and the tests use.
let exampleSlug = "example-shop"
let exampleKey = "storefront-key-0001"
let checkoutAddress = "https://payments.example.com/checkout/0001"
let checkoutPage = URL(string: checkoutAddress)!
let trackingToken0001 = "tracking-token-0001"
let verificationToken0001 = "verification-token-0001"
let patientEmail = "patient@example.com"

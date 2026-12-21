import Foundation
@_spi(RxScaleInternal) @testable import RxScaleCore

/// The fake clock of every test: tokens expire relative to it, and it never moves.
let nowEpochSeconds: Int64 = 1_800_000_000

let testBaseURL = URL(string: "https://api.example.com")!

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// A JWT with a placeholder signature; `id` keeps tokens with the same `exp` apart.
func jwt(exp: Int64?, id: Int = 0) -> String {
    let header = base64URL(Data("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".utf8))
    let claims: String
    if let exp = exp {
        claims = "{\"sub\":\"patient\",\"jti\":\"\(id)\",\"exp\":\(exp)}"
    } else {
        claims = "{\"sub\":\"patient\",\"jti\":\"\(id)\"}"
    }
    return "\(header).\(base64URL(Data(claims.utf8))).c2lnbmF0dXJl"
}

struct FakeClientInfo: RxClientInfo {
    var appId = "com.example.app"
    var appVersion = "1.0.0"
    var osVersion = "17.4"
    var languageTag = "en-US"
}

/// Thread-safe list for values recorded from `@Sendable` closures.
final class Recorder<Value>: @unchecked Sendable {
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
}

/// Thread-safe counter for provider calls.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    /// Returns the current count, then increments it.
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let current = count
        count += 1
        return current
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

/// A token provider that answers when the test says so: `provide()` counts the call and waits until
/// `open(_:)` or `fail(_:)`. It notices when its own task is cancelled.
final class ProviderGate: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<String, Error>?
    private var calls = 0
    private var cancelled = false
    private var deaf: [CheckedContinuation<Result<String, Error>, Never>] = []

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return answer != nil
    }

    /// Whether a provider call was cancelled while it waited.
    var sawCancellation: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Answers every waiting and later call with `token`; only the first answer counts.
    func open(_ token: String) {
        settle(.success(token))
    }

    /// Fails every waiting and later call with `error`; only the first answer counts.
    func fail(_ error: Error) {
        settle(.failure(error))
    }

    func provide() async throws -> String {
        countCall()
        while true {
            if Task.isCancelled {
                markCancelled()
                throw CancellationError()
            }
            if let answer = currentAnswer() {
                return try answer.get()
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// A provider that never answers until the gate opens, even when its task is cancelled.
    func provideIgnoringCancellation() async throws -> String {
        countCall()
        let answer: Result<String, Error> = await withCheckedContinuation { continuation in
            attachDeaf(continuation)
        }
        return try answer.get()
    }

    private func settle(_ result: Result<String, Error>) {
        lock.lock()
        var waiting: [CheckedContinuation<Result<String, Error>, Never>] = []
        if answer == nil {
            answer = result
            waiting = deaf
            deaf = []
        }
        lock.unlock()
        for continuation in waiting {
            continuation.resume(returning: result)
        }
    }

    private func attachDeaf(_ continuation: CheckedContinuation<Result<String, Error>, Never>) {
        lock.lock()
        if let answer = answer {
            lock.unlock()
            continuation.resume(returning: answer)
            return
        }
        deaf.append(continuation)
        lock.unlock()
    }

    private func countCall() {
        lock.lock()
        calls += 1
        lock.unlock()
    }

    private func markCancelled() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private func currentAnswer() -> Result<String, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return answer
    }
}

struct WaitTimedOut: Error, CustomStringConvertible {
    let what: String

    var description: String {
        "timed out waiting until \(what)"
    }
}

/// Polls `condition` every 10 ms; throws `WaitTimedOut` after `timeout` seconds.
func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !(await condition()) {
        if Date() > deadline {
            throw WaitTimedOut(what: what)
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// Whether `result` is the failure `CancellationError`.
func isCancellation<Value>(_ result: Result<Value, Error>) -> Bool {
    if case .failure(let error) = result {
        return error is CancellationError
    }
    return false
}

func recordingLogger(_ events: Recorder<RxLogEvent>) -> RxLogger {
    RxLogger { event in events.append(event) }
}

/// A real `RxHttpClient` on a stubbed session; backoff waits are recorded instead of slept.
func testClient(
    info: RxClientInfo = FakeClientInfo(),
    logger: RxLogger? = nil,
    sleeps: Recorder<TimeInterval> = Recorder()
) -> RxHttpClient {
    RxHttpClient(
        baseURL: testBaseURL,
        configuration: StubServer.configuration(),
        sdkVersion: RxScale.sdkVersion,
        clientInfo: info,
        logger: logger,
        sleep: { seconds in sleeps.append(seconds) }
    )
}

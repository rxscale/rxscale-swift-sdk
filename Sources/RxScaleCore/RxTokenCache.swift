import Foundation

/// Keeps the last token of a provider in memory and asks the provider again when the token's
/// `exp` is less than 30 seconds away, in whole seconds. A token without a readable `exp` is used
/// once.
///
/// Callers that need a token while the provider is being asked wait for that one call, whatever
/// kind of token it returns, and all get its token or its error. A caller that is cancelled stops
/// waiting at once; the call goes on for the others. When the last caller waiting for it is
/// cancelled, the call is cancelled too, and the next caller asks the provider again.
@_spi(RxScaleInternal)
public actor RxTokenCache {
    static let minRemainingSeconds: Int64 = 30

    private struct Cached {
        let token: String
        let expiresAt: Int64
    }

    private let provider: @Sendable () async throws -> String
    private let now: @Sendable () -> TimeInterval
    private var cached: Cached?
    private var inFlight: SharedTokenCall?
    private var ended = 0

    public init(provider: @escaping @Sendable () async throws -> String) {
        self.init(provider: provider, now: { Date().timeIntervalSince1970 })
    }

    /// `now` returns the current time in seconds since 1970.
    init(provider: @escaping @Sendable () async throws -> String, now: @escaping @Sendable () -> TimeInterval) {
        self.provider = provider
        self.now = now
    }

    /// The cached token, or a fresh one from the provider. An error of the provider reaches the
    /// caller unchanged; a cancelled caller gets `CancellationError`.
    public func token() async throws -> String {
        let nowSeconds = Int64(now().rounded(.down))
        if let cached = cached, cached.expiresAt - nowSeconds >= Self.minRemainingSeconds {
            return cached.token
        }
        try Task.checkCancellation()
        if let running = inFlight, let waiter = running.join() {
            return try await running.wait(waiter)
        }
        let call = SharedTokenCall()
        inFlight = call
        guard let waiter = call.join() else {
            preconditionFailure("a new token call has no waiters yet, so it cannot have been abandoned")
        }
        let provider = self.provider
        // Detached, so that the closure is not isolated to this actor and both of its awaits are
        // plain hops; at the priority of the caller that starts the call, so a provider asked for a
        // screen the user waits on runs at that screen's priority. No caller's cancellation reaches
        // it (a cancelled waiter only leaves), and neither do the caller's task-local values.
        call.start(Task.detached(priority: Task.currentPriority) {
            let result: Result<String, Error>
            do {
                result = .success(try await provider())
            } catch {
                result = .failure(error)
            }
            await self.finish(call, result)
        })
        return try await call.wait(waiter)
    }

    /// Forgets `token` if it is the cached one, so that the next `token()` call asks the provider.
    public func invalidate(_ token: String) {
        if cached?.token == token {
            cached = nil
        }
    }

    /// How many callers wait for the provider call in flight; for tests.
    func waitingCallers() -> Int {
        inFlight?.waitingCount ?? 0
    }

    /// How many provider calls have ended, abandoned ones included; for tests.
    func endedCalls() -> Int {
        ended
    }

    /// Ends `call` in one step: a caller that comes after it sees the new cache, never this call.
    /// The result of a call that nobody waited for any more is dropped.
    private func finish(_ call: SharedTokenCall, _ result: Result<String, Error>) {
        if inFlight === call {
            inFlight = nil
            if !call.isAbandoned {
                if case .success(let token) = result, let expiresAt = jwtExpiry(token) {
                    cached = Cached(token: token, expiresAt: expiresAt)
                } else {
                    cached = nil
                }
            }
        }
        ended += 1
        call.complete(result)
    }
}

/// One provider call and the callers that wait for it. A caller joins, then waits; a waiting caller
/// that is cancelled leaves at once with `CancellationError`. When the last one leaves before the
/// call ends, the call is abandoned: its task is cancelled and nobody can join it any more.
final class SharedTokenCall: @unchecked Sendable {
    private let lock = NSLock()
    private var nextWaiter = 0
    private var members: Set<Int> = []
    private var continuations: [Int: CheckedContinuation<String, Error>] = [:]
    private var result: Result<String, Error>?
    private var abandoned = false
    private var task: Task<Void, Never>?

    var isAbandoned: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandoned
    }

    /// The callers that wait now.
    var waitingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return continuations.count
    }

    /// A place among the call's waiters; `nil` once the call is abandoned.
    func join() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        if abandoned {
            return nil
        }
        let waiter = nextWaiter
        nextWaiter += 1
        members.insert(waiter)
        return waiter
    }

    /// The provider task; cancelled at once when every waiter already left.
    func start(_ task: Task<Void, Never>) {
        lock.lock()
        self.task = task
        let cancelNow = abandoned
        lock.unlock()
        if cancelNow {
            task.cancel()
        }
    }

    /// The call's token or error, or `CancellationError` when the calling task is cancelled first.
    func wait(_ waiter: Int) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                self.attach(waiter, continuation)
            }
        } onCancel: {
            self.leave(waiter)
        }
    }

    func complete(_ result: Result<String, Error>) {
        lock.lock()
        self.result = result
        let waiting = Array(continuations.values)
        continuations = [:]
        members = []
        lock.unlock()
        for continuation in waiting {
            continuation.resume(with: result)
        }
    }

    private func attach(_ waiter: Int, _ continuation: CheckedContinuation<String, Error>) {
        lock.lock()
        if let result = result {
            lock.unlock()
            continuation.resume(with: result)
            return
        }
        guard members.contains(waiter) else {
            // Cancelled before it started waiting.
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        continuations[waiter] = continuation
        lock.unlock()
    }

    private func leave(_ waiter: Int) {
        lock.lock()
        guard result == nil, members.remove(waiter) != nil else {
            lock.unlock()
            return
        }
        let continuation = continuations.removeValue(forKey: waiter)
        var cancelTask: Task<Void, Never>?
        if members.isEmpty {
            abandoned = true
            cancelTask = task
        }
        lock.unlock()
        continuation?.resume(throwing: CancellationError())
        cancelTask?.cancel()
    }
}

/// The claims of a JWT; `nil` if they cannot be read. The SDK holds no signing key, so it only reads
/// the claims it needs (`exp`, `sub`) to plan its requests; the server that issued the token
/// verifies it whenever the token is used.
func jwtClaims(_ token: String) -> [String: Any]? {
    let parts = token.components(separatedBy: ".")
    guard parts.count == 3, let payload = base64URLDecoded(parts[1]) else {
        return nil
    }
    guard let object = try? JSONSerialization.jsonObject(with: payload, options: []) else {
        return nil
    }
    return object as? [String: Any]
}

/// When the JWT `token` expires: its `exp` claim, read through `jwtClaims`; `nil` if it cannot be
/// read.
@_spi(RxScaleInternal)
public func jwtExpiresAt(_ token: String) -> Date? {
    jwtExpiry(token).map { Date(timeIntervalSince1970: TimeInterval($0)) }
}

/// The `exp` claim of a JWT in whole seconds (rounded down), read through `jwtClaims`; `nil` if it
/// cannot be read.
func jwtExpiry(_ token: String) -> Int64? {
    guard
        let claims = jwtClaims(token),
        let exp = claims["exp"] as? NSNumber,
        CFGetTypeID(exp) != CFBooleanGetTypeID()
    else {
        return nil
    }
    let value = exp.doubleValue
    guard value.isFinite, abs(value) < 9.0e15 else {
        return nil
    }
    return Int64(value.rounded(.down))
}

/// Decodes base64url, with or without padding. Plain base64 (with `+` or `/`) is not base64url and
/// gives `nil`.
func base64URLDecoded(_ text: String) -> Data? {
    if text.contains("+") || text.contains("/") {
        return nil
    }
    var base64 = text
        .replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder == 1 {
        return nil
    }
    if remainder > 0 {
        base64 += String(repeating: "=", count: 4 - remainder)
    }
    return Data(base64Encoded: base64)
}

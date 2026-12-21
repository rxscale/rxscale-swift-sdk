import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The clock of the chat: its intervals between reads, the typing throttle and the waits before a
/// screen tries again. It goes on while the device sleeps, so that after the phone was locked the
/// first read on return is the latest window.
struct ChatClock: Sendable {
    /// The time since an arbitrary start.
    let now: @Sendable () -> Duration

    /// Waits for the duration; throws `CancellationError` when the task is cancelled.
    let sleep: @Sendable (Duration) async throws -> Void

    /// The system clock it counts on, by its type; `nil` for a clock made of closures (tests). Only
    /// `counting(on:)` sets it, and that clock both reads and sleeps on the one clock it names.
    let source: ObjectIdentifier?

    /// A clock made of `now` and `sleep`, which counts on no system clock: for tests.
    init(now: @escaping @Sendable () -> Duration, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.now = now
        self.sleep = sleep
        source = nil
    }

    private init(
        now: @escaping @Sendable () -> Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        source: ObjectIdentifier
    ) {
        self.now = now
        self.sleep = sleep
        self.source = source
    }
}

extension ChatClock {
    /// The time on `clock`, counted from now, and waits on it.
    static func counting<C: Clock>(on clock: C) -> ChatClock where C.Duration == Swift.Duration {
        let start = clock.now
        return ChatClock(
            now: { start.duration(to: clock.now) },
            sleep: { duration in try await clock.sleep(until: clock.now.advanced(by: duration), tolerance: nil) },
            source: ObjectIdentifier(C.self)
        )
    }

    /// The system's `ContinuousClock`, which goes on while the device sleeps. (`SuspendingClock`
    /// stops: it would count only the seconds the device was awake.)
    static let continuous: ChatClock = counting(on: ContinuousClock())
}

/// Whether the app is in the foreground, as the chat's reads see it, and a wait for a change.
///
/// `shared` follows the app: it starts as in the foreground, and `start()` (called before the first
/// read) reads the app's state and follows `UIApplication`'s background and foreground
/// notifications. Those are about the app, not one of its scenes, so another screen of the app does
/// not stop the reads. Other instances change only through `set(_:)`.
final class ChatForeground: @unchecked Sendable {
    private struct Waiter {
        let inForeground: Bool
        let continuation: CheckedContinuation<Void, Error>
    }

    /// Where the app's own state comes from: its notifications, and the state when it starts.
    struct AppSource {
        let center: NotificationCenter
        let inForeground: @MainActor () -> Bool
    }

    /// The app's own state, for every chat client.
    static let shared: ChatForeground = {
        #if canImport(UIKit)
        let source = AppSource(center: .default, inForeground: { UIApplication.shared.applicationState != .background })
        #else
        let source = AppSource(center: .default, inForeground: { true })
        #endif
        return ChatForeground(isForeground: true, following: source)
    }()

    private let lock = NSLock()
    private var current: Bool
    private var waiters: [UUID: Waiter] = [:]
    private let app: AppSource?
    private var observers: [NSObjectProtocol] = []

    /// An instance that changes only through `set(_:)`.
    init(isForeground: Bool) {
        self.current = isForeground
        self.app = nil
    }

    /// An instance that follows `app` once `start()` was called.
    init(isForeground: Bool, following app: AppSource) {
        self.current = isForeground
        self.app = app
    }

    var isForeground: Bool {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    /// How many notification observers it has: two once it follows the app.
    var observerCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return observers.count
    }

    /// The app went to the foreground (`true`) or to the background: wakes whoever waits for it.
    /// The same state again changes nothing.
    func set(_ inForeground: Bool) {
        lock.lock()
        guard current != inForeground else {
            lock.unlock()
            return
        }
        current = inForeground
        let woken = waiters.filter { $0.value.inForeground == inForeground }
        for id in woken.keys {
            waiters.removeValue(forKey: id)
        }
        lock.unlock()
        for waiter in woken.values {
            waiter.continuation.resume()
        }
    }

    /// Returns once the app is in the foreground (`inForeground`) or in the background, at once when
    /// it already is; throws `CancellationError` when the task is cancelled.
    func wait(until inForeground: Bool) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                if Task.isCancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if self.current == inForeground {
                    self.lock.unlock()
                    continuation.resume()
                    return
                }
                self.waiters[id] = Waiter(inForeground: inForeground, continuation: continuation)
                self.lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            let waiter = self.waiters.removeValue(forKey: id)
            self.lock.unlock()
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// For an instance that follows the app, the first time: reads the app's state and follows its
    /// notifications from then on. Both happen on the main actor, where the app posts the
    /// notifications, so none comes between the two. Nothing for the other instances, and nothing
    /// the second time.
    @MainActor
    func start() {
        guard let app = app, observerCount == 0 else {
            return
        }
        set(app.inForeground())
        #if canImport(UIKit)
        // The observers are never removed: `shared` follows the app for the life of the process,
        // and `start()` adds them once.
        let background = app.center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.set(false)
        }
        let foreground = app.center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.set(true)
        }
        lock.lock()
        observers.append(contentsOf: [background, foreground])
        lock.unlock()
        #endif
    }
}

/// A signal that reads at once: the chat screen's "Try again" while the reads wait for the next
/// one. It wakes only who waits for it now; a wake while nobody waits is dropped.
final class ChatWakes: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    /// Wakes every waiter.
    func wake() {
        lock.lock()
        let woken = Array(waiters.values)
        waiters = [:]
        lock.unlock()
        for continuation in woken {
            continuation.resume()
        }
    }

    /// Returns at the next `wake()`; throws `CancellationError` when the task is cancelled.
    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.lock.lock()
                if Task.isCancelled {
                    self.lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.waiters[id] = continuation
                self.lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            let waiter = self.waiters.removeValue(forKey: id)
            self.lock.unlock()
            waiter?.resume(throwing: CancellationError())
        }
    }
}

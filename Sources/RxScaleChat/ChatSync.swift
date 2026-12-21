import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// How often the chat reads, how long it waits at most after failures and how long typing is
/// throttled; tests shorten them.
struct ChatTimings: Equatable, Sendable {
    var poll: Duration = .seconds(4)
    var resync: Duration = .seconds(15)
    var typingThrottle: Duration = .seconds(4)
    var maxBackoff: Duration = .seconds(60)
}

/// How many messages one read asks for: the latest window, or the next page after a sequence
/// number.
let chatPageSize = 100

/// At most this many pages are read in a row to catch up with the newest message.
let maxCatchUpReads = 10

/// What the message sync sees, in order.
enum SyncEvent: Sendable {
    /// The app came to the foreground (`true`) or went to the background; the first event says
    /// which.
    case foreground(Bool)

    /// The latest `chatPageSize` messages, oldest first.
    case window([ChatMessage])

    /// Messages after the newest one read before, oldest first.
    case after([ChatMessage])

    /// A read failed with an error that can pass (`isPassingRead`); the next read follows after
    /// `backoff`.
    case failed(RxError)
}

/// The wait before the next try after `failures` failed tries in a row: `base` after none or one,
/// then twice as long after each further failure, at most `max`.
func chatBackoff(base: Duration, failures: Int, max maximum: Duration) -> Duration {
    var wait = min(base, maximum)
    let doublings = Swift.min(Swift.max(failures - 1, 0), 32)
    for _ in 0..<doublings {
        wait = min(wait * 2, maximum)
    }
    return wait
}

/// How a wait of the sync ended.
private enum WaitOutcome: Sendable {
    case elapsed
    case backgrounded
    case woken
}

/// Waits `duration` on `clock`, or until the app goes to the background, or until `wakes` wakes
/// it, whichever comes first.
private func waitForNextRead(
    _ duration: Duration,
    clock: ChatClock,
    foreground: ChatForeground,
    wakes: ChatWakes
) async throws -> WaitOutcome {
    try await withThrowingTaskGroup(of: WaitOutcome.self) { group in
        group.addTask {
            try await clock.sleep(duration)
            return .elapsed
        }
        group.addTask {
            try await foreground.wait(until: false)
            return .backgrounded
        }
        group.addTask {
            try await wakes.wait()
            return .woken
        }
        let outcome = try await group.next() ?? .elapsed
        group.cancelAll()
        return outcome
    }
}

/// Waits `duration` on `clock`, or until the app goes to the background: whether it went.
private func backgroundedBefore(_ duration: Duration, clock: ChatClock, foreground: ChatForeground) async throws -> Bool {
    try await withThrowingTaskGroup(of: Bool.self) { group in
        group.addTask {
            try await clock.sleep(duration)
            return false
        }
        group.addTask {
            try await foreground.wait(until: false)
            return true
        }
        let backgrounded = try await group.next() ?? false
        group.cancelAll()
        return backgrounded
    }
}

/// Keeps a conversation's messages up to date while the app is in the foreground.
///
/// - It reads the latest window (`readWindow`) at once, and again every `ChatTimings.resync`, so
///   a message deleted meanwhile arrives as its placeholder.
/// - In between, every `ChatTimings.poll`, it reads the messages after the newest one read so far
///   (`newest`, `readAfter`), page after page while a page is full.
/// - When a window starts after the newest message read before, the pages in between are read too.
/// - In the background it reads nothing; back in the foreground it reads at once. A `wakes` signal
///   also reads at once.
/// - A failure that can pass is reported. After failures in a row, the next read waits
///   `ChatTimings.poll`, then twice as long after each further failure, at most
///   `ChatTimings.maxBackoff`. A read that works, the return to the foreground and a wake go back
///   to `ChatTimings.poll`. Any other failure is thrown, and so is the task's cancellation.
///
/// The intervals are counted on `clock`, which in the app goes on while the device sleeps.
func syncMessages(
    foreground: ChatForeground,
    wakes: ChatWakes,
    clock: ChatClock,
    timings: ChatTimings,
    newest: @Sendable () -> Int?,
    readWindow: @Sendable () async throws -> [ChatMessage],
    readAfter: @Sendable (Int) async throws -> [ChatMessage],
    emit: @Sendable (SyncEvent) -> Void
) async throws {
    var reported: Bool?
    var lastRead: Duration?
    var lastWindow: Duration?
    var readNow = true
    var failures = 0
    while true {
        try Task.checkCancellation()
        let inForeground = foreground.isForeground
        if inForeground != reported {
            reported = inForeground
            emit(.foreground(inForeground))
        }
        if !inForeground {
            try await foreground.wait(until: true)
            readNow = true
            failures = 0
            continue
        }
        var wait = Duration.zero
        if !readNow, let last = lastRead {
            let sinceRead = clock.now() - last
            if failures > 0 {
                // While reads fail, the window waits for the next read like any other.
                wait = chatBackoff(base: timings.poll, failures: failures, max: timings.maxBackoff) - sinceRead
            } else {
                let untilRead = timings.poll - sinceRead
                var untilWindow = untilRead
                if let window = lastWindow {
                    let due = timings.resync - (clock.now() - window)
                    if due > .zero {
                        untilWindow = due
                    }
                }
                wait = min(untilRead, untilWindow)
            }
        }
        if wait > .zero {
            switch try await waitForNextRead(wait, clock: clock, foreground: foreground, wakes: wakes) {
            case .backgrounded:
                continue
            case .woken:
                failures = 0
            case .elapsed:
                break
            }
        }
        readNow = false
        let before = newest()
        let mark = clock.now()
        let windowDue = lastWindow.map { mark - $0 >= timings.resync } ?? true
        lastRead = mark
        do {
            if before == nil || windowDue {
                let window = try await readWindow()
                lastWindow = mark
                emit(.window(window))
                if let before = before, let first = window.first?.sequenceNumber, first > before + 1 {
                    try await catchUp(from: before, until: first, readAfter: readAfter, emit: emit)
                }
            } else if let before = before {
                try await catchUp(from: before, until: nil, readAfter: readAfter, emit: emit)
            }
            failures = 0
        } catch let error as RxError {
            guard error.isPassingRead else {
                throw error
            }
            failures += 1
            emit(.failed(error))
        }
    }
}

/// Reads the pages after `from` until one is not full, or one reaches `until`, at most
/// `maxCatchUpReads` in a row.
private func catchUp(
    from: Int,
    until: Int?,
    readAfter: @Sendable (Int) async throws -> [ChatMessage],
    emit: @Sendable (SyncEvent) -> Void
) async throws {
    var after = from
    for _ in 0..<maxCatchUpReads {
        let page = try await readAfter(after)
        emit(.after(page))
        guard let last = page.last?.sequenceNumber else {
            return
        }
        if page.count < chatPageSize {
            return
        }
        if let until = until, last >= until - 1 {
            return
        }
        after = last
    }
}

/// How long `typingStatus` waits at least after a failed read.
let typingFallbackInterval: Duration = .seconds(5)

/// The API's `poll_interval_ms` is kept within this range: never a busy loop, never a stale
/// indicator.
let typingIntervalMin: Duration = .seconds(1)
let typingIntervalMax: Duration = .seconds(30)

/// Whether the doctor is typing, read with `fetch` at once and then after the interval each answer
/// names, while the app is in the foreground, and at once on return to the foreground. A failure
/// that can pass is skipped. After failures in a row, the next read waits the last interval but at
/// least `typingFallbackInterval`, then twice as long after each further failure, at most
/// `maxBackoff`; a read that works and the return to the foreground end that. Any other failure is
/// thrown, and so is the task's cancellation.
func pollTyping(
    foreground: ChatForeground,
    clock: ChatClock,
    maxBackoff: Duration,
    emit: (Bool) -> Void,
    fetch: () async throws -> TypingWire
) async throws {
    var interval = typingFallbackInterval
    var failures = 0
    while true {
        try Task.checkCancellation()
        if !foreground.isForeground {
            try await foreground.wait(until: true)
            failures = 0
            continue
        }
        do {
            let status = try await fetch()
            let asked = Duration.milliseconds(status.pollIntervalMs)
            interval = min(max(asked, typingIntervalMin), typingIntervalMax)
            failures = 0
            emit(status.typing)
        } catch let error as RxError {
            guard error.isPassingRead else {
                throw error
            }
            failures += 1
        }
        let wait = failures == 0
            ? interval
            : chatBackoff(base: max(interval, typingFallbackInterval), failures: failures, max: maxBackoff)
        _ = try await backgroundedBefore(wait, clock: clock, foreground: foreground)
    }
}

/// Waits until a chat that could not be loaded starts over by itself, after `failures` failures in
/// a row: `chatBackoff` from `ChatTimings.poll` to `ChatTimings.maxBackoff` while the app is in the
/// foreground, and at once when the app comes back to the foreground. Time in the background does
/// not count. Returns `true` when it ends on the return to the foreground, so the count starts
/// again.
func awaitChatRestart(foreground: ChatForeground, clock: ChatClock, timings: ChatTimings, failures: Int) async throws -> Bool {
    if !foreground.isForeground {
        try await foreground.wait(until: true)
        return true
    }
    let wait = chatBackoff(base: timings.poll, failures: failures, max: timings.maxBackoff)
    guard try await backgroundedBefore(wait, clock: clock, foreground: foreground) else {
        return false
    }
    try await foreground.wait(until: true)
    return true
}

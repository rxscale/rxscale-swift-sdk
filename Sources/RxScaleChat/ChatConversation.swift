import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// What the chat shows of one conversation at a moment.
struct ChatSnapshot: Sendable {
    /// The conversation's messages ordered by sequence number, then the ones this device has not
    /// sent yet; `nil` until the first read.
    var messages: [ChatMessage]?

    /// The last read failed with this error, which can pass; `nil` after a read that worked.
    var readError: RxError?

    /// The reads ended with this error; they start again with the next consumer.
    var failure: RxError?

    /// How many times the reads of this conversation ended with a failure: tells one failure from
    /// the next.
    var failureNumber: Int = 0

    /// The reads have an outcome since they last started: a read that worked, a failure that can
    /// pass, or the failure that ended them. Until then the messages are the ones kept in memory.
    var answered: Bool = true
}

/// One conversation of a `ChatClient`, kept in memory for the client's life: its session, its
/// messages ordered by sequence number without duplicates, the messages this device has not sent
/// yet, the read marker and the typing throttle. Nothing of it is written to disk.
final class ChatConversation: @unchecked Sendable {
    let uid: String
    let sessions: RxTokenCache

    /// Reads at once when the reads wait for the next one.
    let wakes = ChatWakes()

    /// Serialises the read markers, so that a lower one never follows a higher one.
    let readMarker = ChatSerial()

    private let lock = NSLock()
    private var window: [Int: ChatMessage] = [:]

    /// The newest sequence number a read returned, `0` for a read without messages; `nil` before
    /// the first read.
    private var newest: Int?
    private var outbox: [ChatMessage] = []
    private var readError: RxError?
    private var failure: RxError?
    private var failures = 0
    private var answered = false
    private var consumers = 0
    private var sync: Task<Void, Never>?

    /// The reads that may change the conversation: a sync cancelled for a new one changes nothing.
    private var generation = 0
    private var subscribers: [UUID: @Sendable (ChatSnapshot) -> Void] = [:]

    /// Snapshots taken under `lock` and not yet handed to their subscribers, oldest first. They are
    /// handed over after `lock` is released: a subscriber yields into an `AsyncStream`, and a
    /// consumer cancelled meanwhile calls `detach`, which takes `lock`, while the Swift runtime holds
    /// the lock of its task, which the yield needs. Holding `lock` across the yield deadlocked them.
    private var outgoing: [(snapshot: ChatSnapshot, to: [@Sendable (ChatSnapshot) -> Void])] = []

    /// Hands the snapshots in `outgoing` over one delivery at a time, in the order they were taken.
    /// Never taken by `detach`, and never held while waiting for `lock`.
    private let delivery = NSLock()
    private var typingClaim: (number: Int, at: Duration)?
    private var claims = 0

    /// The highest sequence number the API accepted as read; read and set inside `readMarker`.
    private var markedUpTo: Int?

    init(uid: String, sessions: RxTokenCache) {
        self.uid = uid
        self.sessions = sessions
    }

    func newestRead() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return newest
    }

    var snapshot: ChatSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return currentSnapshot()
    }

    /// A consumer starts watching, with `subscriber`, which gets the snapshot at once and each one
    /// after it. The first consumer starts the reads with `start` (given the reads' generation).
    /// One that comes after the reads ended with a failure starts them over when `restart` is set;
    /// without it (the chat screen, shown again) it watches the failure.
    func attach(
        restart: Bool,
        start: (Int) -> Task<Void, Never>,
        subscriber: @escaping @Sendable (ChatSnapshot) -> Void
    ) -> UUID {
        let id = UUID()
        var replaced: Task<Void, Never>?
        lock.lock()
        consumers += 1
        if (failure != nil && restart) || (sync == nil && failure == nil) {
            replaced = sync
            generation += 1
            failure = nil
            readError = nil
            answered = false
            publish()
            sync = start(generation)
        }
        subscribers[id] = subscriber
        outgoing.append((snapshot: currentSnapshot(), to: [subscriber]))
        lock.unlock()
        replaced?.cancel()
        deliver()
        return id
    }

    /// A consumer stops watching; the last one stops the reads.
    func detach(_ id: UUID) {
        var stopped: Task<Void, Never>?
        lock.lock()
        if subscribers.removeValue(forKey: id) != nil {
            consumers -= 1
            if consumers == 0 {
                stopped = sync
                sync = nil
                generation += 1
            }
        }
        lock.unlock()
        stopped?.cancel()
    }

    /// What the reads of `generation` saw; nothing for reads that were replaced.
    func apply(_ event: SyncEvent, generation reads: Int) {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        guard reads == generation else {
            return
        }
        switch event {
        case .window(let messages), .after(let messages):
            received(messages)
        case .failed(let error):
            readError = error
        case .foreground:
            return
        }
        answered = true
        publish()
    }

    /// The reads of `generation` ended with `error`.
    func fail(_ error: RxError, generation reads: Int) {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        guard reads == generation else {
            return
        }
        failure = error
        failures += 1
        answered = true
        publish()
    }

    func addPending(_ message: ChatMessage) {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        outbox.append(message)
        publish()
    }

    /// The failed message `clientMessageUuid` as sending again; `nil` when no such send failed.
    func resend(_ clientMessageUuid: String) -> ChatMessage? {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        guard
            let index = outbox.firstIndex(where: { $0.clientMessageUuid == clientMessageUuid }),
            outbox[index].delivery == .failed
        else {
            return nil
        }
        outbox[index].delivery = .sending
        publish()
        return outbox[index]
    }

    func markFailed(_ clientMessageUuid: String) {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        guard let index = outbox.firstIndex(where: { $0.clientMessageUuid == clientMessageUuid }) else {
            return
        }
        outbox[index].delivery = .failed
        publish()
    }

    /// `accepted` is in the conversation now: it leaves the outbox and takes its place by sequence
    /// number. When a read brought it first, that one stays, with the device's id.
    func confirm(_ clientMessageUuid: String, accepted: ChatMessage) {
        defer { deliver() }
        lock.lock()
        defer { lock.unlock() }
        outbox.removeAll { $0.clientMessageUuid == clientMessageUuid }
        if let sequence = accepted.sequenceNumber {
            if var read = window[sequence], read.uid == accepted.uid {
                read.clientMessageUuid = clientMessageUuid
                window[sequence] = read
            } else {
                window[sequence] = accepted
            }
        }
        publish()
    }

    /// The messages this device has not sent yet, sending or failed, in the order they were written.
    func pending() -> [ChatMessage] {
        lock.lock()
        defer { lock.unlock() }
        return outbox
    }

    /// Claims the typing call when the last one is `throttle` or more before `now`; `nil` while
    /// throttled.
    func claimTyping(throttle: Duration, now: Duration) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        if let last = typingClaim, now - last.at < throttle {
            return nil
        }
        claims += 1
        typingClaim = (number: claims, at: now)
        return claims
    }

    /// A typing call that failed does not count for the throttle.
    func releaseTyping(_ claim: Int) {
        lock.lock()
        defer { lock.unlock() }
        if typingClaim?.number == claim {
            typingClaim = nil
        }
    }

    /// Runs `body` with the read marker, one call at a time: `body` gets the highest number the API
    /// accepted and returns the new one (`nil` keeps it).
    func withReadMarker(_ body: (Int?) async throws -> Int?) async throws {
        try await readMarker.run {
            let marked = self.markedReadUpTo()
            if let next = try await body(marked) {
                self.setMarkedReadUpTo(next)
            }
        }
    }

    private func markedReadUpTo() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return markedUpTo
    }

    private func setMarkedReadUpTo(_ value: Int) {
        lock.lock()
        defer { lock.unlock() }
        markedUpTo = value
    }

    /// Holds `lock`. A message read again replaces the one at its place; one this device sent keeps
    /// its client uuid.
    private func received(_ messages: [ChatMessage]) {
        for message in messages {
            guard let sequence = message.sequenceNumber else {
                continue
            }
            var kept = message
            if let known = window[sequence], known.uid == message.uid, let uuid = known.clientMessageUuid {
                kept.clientMessageUuid = uuid
            }
            window[sequence] = kept
        }
        let newestInRead = messages.compactMap { $0.sequenceNumber }.max() ?? 0
        newest = max(newest ?? 0, newestInRead)
        readError = nil
    }

    /// Holds `lock`.
    private func currentSnapshot() -> ChatSnapshot {
        let messages: [ChatMessage]? = newest == nil
            ? nil
            : window.keys.sorted().compactMap { window[$0] } + outbox
        return ChatSnapshot(
            messages: messages,
            readError: readError,
            failure: failure,
            failureNumber: failures,
            answered: answered
        )
    }

    /// Holds `lock`. Queues the snapshot for every subscriber; `deliver()` hands it over once `lock`
    /// is released.
    private func publish() {
        guard !subscribers.isEmpty else {
            return
        }
        outgoing.append((snapshot: currentSnapshot(), to: Array(subscribers.values)))
    }

    /// Does not hold `lock`. Hands the queued snapshots over in the order they were queued; a
    /// subscriber only buffers them. Whoever holds `delivery` hands over what others queue meanwhile.
    private func deliver() {
        delivery.lock()
        defer { delivery.unlock() }
        while true {
            lock.lock()
            let next = outgoing.isEmpty ? nil : outgoing.removeFirst()
            lock.unlock()
            guard let next else {
                return
            }
            for subscriber in next.to {
                subscriber(next.snapshot)
            }
        }
    }
}

/// Runs async work one call at a time, in the order the calls arrive.
final class ChatSerial: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<Value>(_ body: () async throws -> Value) async rethrows -> Value {
        await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiting.append(continuation)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    private func release() {
        lock.lock()
        if waiting.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiting.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}

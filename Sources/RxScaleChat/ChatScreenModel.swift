import Combine
import Foundation
@_spi(RxScaleInternal) import RxScaleCore
#if canImport(UIKit)
import UIKit
#endif

/// The tasks of one chat screen. They are cancelled when the screen's model goes away, also when
/// SwiftUI released the screen without it disappearing first. A send is none of them: it goes on.
private final class ChatScreenTasks {
    var reading: Task<Void, Never>?
    var typing: Task<Void, Never>?
    var restart: Task<Void, Never>?
    var read: Task<Void, Never>?
    var locale: AnyCancellable?

    deinit {
        reading?.cancel()
        typing?.cancel()
        restart?.cancel()
        read?.cancel()
    }
}

/// Has VoiceOver say `text` after what it is saying now: the chat's polite announcements.
@MainActor
func announceChatForVoiceOver(_ text: String) {
    #if canImport(UIKit)
    let announcement = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: true])
    UIAccessibility.post(notification: .announcement, argument: announcement)
    #endif
}

/// The state machine of `RxChatView`: the reads of the conversation while the screen is shown, the
/// doctor's typing, what the patient types and sends, the read marker, the screen's own tries after
/// a failure, its announcements and its events.
///
/// - `.opened` comes once per screen, when it first shows the conversation.
/// - `.failed` comes when the screen comes to a failed state; not again while it stays there (its
///   own tries); again after "Try again", or after a read that worked.
/// - Events reach the app only while the screen is shown. A send under way when the screen goes
///   finishes, but reports nothing.
@MainActor
final class ChatScreenModel: ObservableObject {
    @Published private(set) var snapshot: ChatSnapshot?
    @Published private(set) var typing = false

    /// What the patient types; in memory, in this model only.
    @Published private(set) var draft = ""

    /// The uids the screen showed when it first showed the conversation; `nil` until then.
    @Published private(set) var firstShown: Set<String>?

    /// Goes up each time the list should show its newest message.
    @Published private(set) var followRequests = 0

    /// How the screen writes times and days; made again when the device's locale or its 24-hour
    /// setting can have changed.
    @Published private(set) var times: ChatTimes

    let conversationUid: String
    let client: ChatClient

    /// Whether the list shows its newest message now: the view tells, as the patient scrolls.
    /// While this is false, a read does not include that newest message.
    var listShowsNewest = true {
        didSet {
            if oldValue != listShowsNewest {
                markVisibleRead()
            }
        }
    }

    private let announce: @MainActor (String) -> Void
    private let bundle: Bundle
    private let makeTimes: () -> ChatTimes
    private var onEvent: (RxChatEvent) -> Void
    private let tasks = ChatScreenTasks()
    private var visible = false

    /// The next start may start the reads over after a failure: the first one, the screen's own
    /// try, and "Try again". Shown again, the screen watches the failure instead.
    private var startOver = true
    private var readingGeneration = 0

    /// The failed state last reported as `.failed`; not reported again while the screen stays in it.
    private(set) var reported: ChatPhase?

    /// The screen's own tries after failures in a row, and the failure last counted.
    private(set) var restarts = 0
    private var counted: Int?
    private var restartFor: Int?

    /// The screen started over by itself: until the new start has an outcome, it keeps showing the
    /// failure.
    private var restarting = false

    /// The highest sequence a markRead call has accepted for this screen. It moves only after the
    /// request succeeds, so a failed call is sent again.
    private var markedUpTo: Int?

    /// Sequence numbers of message rows the list says are on screen. `nil` until the view reports.
    private var visibleSequences: Set<Int>?

    /// The scene is in the foreground. The screen leaving is `visible`, not this.
    private var sceneActive = true

    private enum ReadOutcome: Equatable {
        case sent
        case failed
        case cancelled
    }
    private var lastAnnounced: String?
    private var announcedPhase: ChatPhase?
    private var announcedReconnecting = false
    private var newestKey: String?
    private var resending: Set<String> = []

    /// - Parameters:
    ///   - announce: says a text to VoiceOver.
    ///   - bundle: the texts of the screen and of the announcements.
    ///   - times: how times are written now; asked again when the locale can have changed.
    ///   - localeChanges: when the device's locale, or its 24-hour setting, changed.
    init(
        conversationUid: String,
        client: ChatClient,
        announce: @escaping @MainActor (String) -> Void = announceChatForVoiceOver,
        bundle: Bundle = chatBundle,
        times: @escaping () -> ChatTimes = { ChatTimes.current() },
        localeChanges: NotificationCenter = .default,
        onEvent: @escaping (RxChatEvent) -> Void
    ) {
        self.conversationUid = conversationUid
        self.client = client
        self.announce = announce
        self.bundle = bundle
        self.makeTimes = times
        self.times = times()
        self.onEvent = onEvent
        tasks.locale = localeChanges
            .publisher(for: NSLocale.currentLocaleDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.localeChanged()
            }
    }

    /// What the screen shows now.
    var state: ChatScreenState {
        chatScreenState(snapshot, doctorTyping: typing)
    }

    /// What the composer allows for the draft.
    var composer: ComposerState {
        composerState(draft)
    }

    /// The rows of the list, oldest first.
    var rows: [ChatRow] {
        chatRows(state.messages, calendar: times.calendar)
    }

    /// Hands the next events to `handler`: the app's latest closure.
    func setEventHandler(_ handler: @escaping (RxChatEvent) -> Void) {
        onEvent = handler
    }

    /// The screen appeared: it reads the conversation.
    func appeared() {
        visible = true
        startReading()
        markVisibleRead()
    }

    /// The screen left the screen: no more reads, and no events until it appears again.
    func disappeared() {
        visible = false
        tasks.read?.cancel()
        stopReading()
    }

    /// The scene is active. The screen marks nothing read while it is not, even though the app may
    /// still be in the foreground and the conversation keeps being read.
    func setSceneActive(_ active: Bool) {
        guard sceneActive != active else {
            return
        }
        sceneActive = active
        if screenResumed {
            markVisibleRead()
        } else {
            tasks.read?.cancel()
        }
    }

    /// The view reports whether the row for `sequence` is inside the list's visible area. `nil` is
    /// a message with no sequence number, which a read cannot name.
    func setMessageOnScreen(_ sequence: Int?, _ onScreen: Bool) {
        guard let sequence else {
            return
        }
        var sequences = visibleSequences ?? []
        let changed = onScreen ? sequences.insert(sequence).inserted : sequences.remove(sequence) != nil
        guard changed || visibleSequences == nil else {
            return
        }
        visibleSequences = sequences
        markVisibleRead()
    }

    /// The device's locale or its 24-hour setting can have changed: the app came back to the
    /// foreground, or the system said so.
    func localeChanged() {
        times = makeTimes()
    }

    /// The patient typed: `text` is the draft now. Text that is more than white space tells the
    /// doctor the patient is typing.
    func updateDraft(_ text: String) {
        let wasTooLong = composer.tooLong
        draft = text
        if composer.tooLong && !wasTooLong {
            announce(chatText(.tooLong, bundle: bundle))
        }
        guard !trimMessage(text).isEmpty else {
            return
        }
        let client = self.client
        let conversationUid = self.conversationUid
        Task {
            // Only a hint for the doctor.
            try? await client.typing(conversationUid)
        }
    }

    /// "Send": sends the draft, when the API would take it.
    func send() {
        let text = draft
        guard composerState(text).canSend else {
            return
        }
        draft = ""
        let conversationUid = self.conversationUid
        deliver { client in
            _ = try await client.send(conversationUid, text: text)
        }
    }

    /// "Send again" on a message that was not sent; a second tap while it is sent again does
    /// nothing.
    func sendAgain(_ message: ChatMessage) {
        guard let uuid = message.clientMessageUuid, !resending.contains(uuid) else {
            return
        }
        resending.insert(uuid)
        let conversationUid = self.conversationUid
        deliver(finally: { [weak self] in _ = self?.resending.remove(uuid) }) { client in
            _ = try await client.retry(conversationUid, message: message)
        }
    }

    /// "Try again": after a failure it starts over (and asks your provider again); while the reads
    /// try again by themselves, it reads at once.
    func tryAgain() {
        reported = nil
        restarts = 0
        restarting = false
        if snapshot?.failure != nil {
            cancelRestart()
            startOver = true
            restartReading()
        } else {
            client.refresh(conversationUid)
        }
    }

    /// Passes `event` to the app while the screen is shown.
    private func report(_ event: RxChatEvent) {
        if visible {
            onEvent(event)
        }
    }

    /// Runs a send in a task of its own, which the screen does not cancel: it goes on when the
    /// screen goes, and reports only while the screen is shown.
    private func deliver(
        finally done: (@MainActor () -> Void)? = nil,
        _ send: @escaping @Sendable (ChatClient) async throws -> Void
    ) {
        let client = self.client
        Task { [weak self] in
            do {
                try await send(client)
                self?.report(.messageSent)
            } catch let error as RxError {
                self?.report(.sendFailed(error))
            } catch {
                // Cancelled: the message stays as not sent.
            }
            done?()
        }
    }

    private func startReading() {
        guard tasks.reading == nil else {
            return
        }
        let restart = startOver
        startOver = false
        readingGeneration += 1
        let generation = readingGeneration
        let snapshots = client.snapshots(conversationUid, restart: restart)
        tasks.reading = Task { [weak self] in
            for await snapshot in snapshots {
                guard let model = self, model.readingGeneration == generation else {
                    return
                }
                model.receive(snapshot)
            }
        }
    }

    private func stopReading() {
        tasks.reading?.cancel()
        tasks.reading = nil
        readingGeneration += 1
        stopTyping()
        cancelRestart()
    }

    private func restartReading() {
        tasks.reading?.cancel()
        tasks.reading = nil
        readingGeneration += 1
        startReading()
    }

    private func receive(_ next: ChatSnapshot) {
        // Starting over by itself, the screen keeps showing the failure until a read has an
        // outcome: the messages kept in memory are no outcome.
        if restarting && !next.answered {
            return
        }
        restarting = false
        if next.answered && next.failure == nil && next.readError == nil && next.messages != nil {
            // A read that worked: a failure after it is a new one, and its tries wait 4 s again.
            reported = nil
            restarts = 0
        }
        follow(next)
        snapshot = next
        react()
    }

    /// Asks the list to show the newest message when a new one came last: always for the patient's
    /// own message being sent, otherwise when the list showed the newest one before it came.
    private func follow(_ next: ChatSnapshot) {
        let shown = chatScreenState(next, doctorTyping: false)
        guard let newest = shown.messages.last else {
            return
        }
        let key = chatMessageKey(newest)
        guard key != newestKey else {
            return
        }
        newestKey = key
        if newest.delivery == .sending || listShowsNewest {
            followRequests += 1
        }
    }

    /// What the screen does for the state it shows now.
    private func react() {
        let shown = state
        if shown.phase.showsConversation {
            startTyping()
        } else {
            stopTyping()
        }

        if shown.phase.showsConversation && firstShown == nil {
            firstShown = Set(shown.messages.compactMap { $0.uid })
            report(.opened)
        }

        // A failure that ended the reads, or a first read's failure the screen shows as "could not
        // be loaded" while it reads again by itself.
        let failure = snapshot?.failure
        let shownFailure = failure ?? (shown.phase == .loadFailed ? snapshot?.readError : nil)
        if let error = shownFailure, reported != shown.phase {
            reported = shown.phase
            report(.failed(error))
        }

        // A chat that could not be loaded starts over by itself while the app is in the foreground.
        if failure != nil && shown.phase == .loadFailed, let number = snapshot?.failureNumber {
            if restartFor != number {
                waitToRestart(after: number)
            }
        } else {
            cancelRestart()
        }

        // What the patient sees is read, once the view has said which rows are on screen.
        markVisibleRead()

        announceChanges(shown)
    }

    private var screenResumed: Bool {
        visible && sceneActive
    }

    private func readTarget() -> Int? {
        visibleReadTarget(
            visible: visibleSequences,
            messages: state.messages,
            showsNewest: listShowsNewest,
            resumed: screenResumed
        )
    }

    private func shouldSend(_ target: Int) -> Bool {
        markedUpTo.map { target > $0 } ?? true
    }

    /// One mark at a time, for the newest message on screen. Rows reported in the same turn are one
    /// call. The cursor moves only after the call returns; a failed call is sent again.
    private func markVisibleRead() {
        guard tasks.read == nil, let target = readTarget(), shouldSend(target) else {
            return
        }
        tasks.read = Task { [weak self] in
            await Task.yield()
            guard let model = self else {
                return
            }
            await model.finishRead()
        }
    }

    private func finishRead() async {
        let target = readTarget()
        let outcome: ReadOutcome
        if !Task.isCancelled, let target, shouldSend(target) {
            outcome = await sendRead(upTo: target)
            if outcome == .sent, shouldSend(target) {
                markedUpTo = target
            }
        } else {
            outcome = .cancelled
        }
        tasks.read = nil
        guard screenResumed else {
            return
        }
        if outcome == .failed, !Task.isCancelled {
            scheduleReadRetry()
        } else {
            markVisibleRead()
        }
    }

    private func scheduleReadRetry() {
        guard tasks.read == nil, screenResumed else {
            return
        }
        let client = self.client
        tasks.read = Task { [weak self] in
            do {
                try await client.clock.sleep(client.timings.poll)
            } catch {
                guard let model = self else {
                    return
                }
                model.tasks.read = nil
                if model.screenResumed {
                    model.markVisibleRead()
                }
                return
            }
            guard let model = self else {
                return
            }
            model.tasks.read = nil
            guard model.screenResumed else {
                return
            }
            model.markVisibleRead()
        }
    }

    private func sendRead(upTo target: Int) async -> ReadOutcome {
        do {
            try await client.markRead(conversationUid, upTo: target)
            return .sent
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    /// What VoiceOver hears without moving there: the headline of a state that cannot show the
    /// conversation when the screen comes to it, the connection notice when it appears, and each
    /// new message from the other side once. Back from another screen, only the newest of the
    /// messages that came meanwhile is announced, once.
    private func announceChanges(_ shown: ChatScreenState) {
        if shown.phase != announcedPhase {
            announcedPhase = shown.phase
            if let headline = statusHeadline(shown.phase) {
                announce(chatText(headline, bundle: bundle))
            }
        }
        if shown.reconnecting && !announcedReconnecting {
            announce(chatText(.reconnecting, bundle: bundle))
        }
        announcedReconnecting = shown.reconnecting
        if let first = firstShown, let message = announcement(shown.messages, firstShown: first), message.uid != lastAnnounced {
            lastAnnounced = message.uid
            announce(chatMessageText(message, times: times, bundle: bundle).description)
        }
    }

    private func waitToRestart(after number: Int) {
        tasks.restart?.cancel()
        restartFor = number
        if counted != number {
            counted = number
            restarts += 1
        }
        let failures = restarts
        let client = self.client
        tasks.restart = Task { [weak self] in
            let back: Bool
            do {
                back = try await awaitChatRestart(foreground: client.foreground, clock: client.clock, timings: client.timings, failures: failures)
            } catch {
                return
            }
            guard let model = self, model.restartFor == number else {
                return
            }
            if back {
                model.restarts = 0
            }
            model.restartFor = nil
            model.restarting = true
            model.startOver = true
            model.restartReading()
        }
    }

    private func cancelRestart() {
        tasks.restart?.cancel()
        tasks.restart = nil
        restartFor = nil
    }

    private func startTyping() {
        guard tasks.typing == nil else {
            return
        }
        let statuses = client.typingStatus(conversationUid)
        tasks.typing = Task { [weak self] in
            do {
                for try await typing in statuses {
                    guard let model = self else {
                        return
                    }
                    model.typingChanged(typing)
                }
            } catch {
                // The indicator is a hint: a typing status that cannot be read shows nothing.
                self?.typing = false
            }
        }
    }

    private func stopTyping() {
        tasks.typing?.cancel()
        tasks.typing = nil
        typing = false
    }

    private func typingChanged(_ now: Bool) {
        let before = typing
        typing = now
        if now && !before && state.phase.showsConversation {
            announce(chatText(.typing, bundle: bundle))
        }
    }
}

/// The headline of a state that cannot show the conversation; `nil` for the others.
func statusHeadline(_ phase: ChatPhase) -> ChatString? {
    switch phase {
    case .offline:
        return .offline
    case .loadFailed:
        return .loadFailed
    case .unavailable:
        return .unavailable
    case .unauthorized:
        return .unauthorized
    case .loading, .ready, .empty:
        return nil
    }
}

/// The explanation under a state's headline; `nil` for the states that show the conversation or load.
func statusMessage(_ phase: ChatPhase) -> ChatString? {
    switch phase {
    case .offline:
        return .offlineMessage
    case .loadFailed:
        return .loadFailedMessage
    case .unavailable:
        return .unavailableMessage
    case .unauthorized:
        return .unauthorizedMessage
    case .loading, .ready, .empty:
        return nil
    }
}

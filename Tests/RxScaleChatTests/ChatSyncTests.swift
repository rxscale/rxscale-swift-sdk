import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// One run of `syncMessages` on a manual clock: the time and kind of every read ("4000 after 3"),
/// every event, and how the run ended. Its reads answer from `window` and `after`.
final class SyncRun: @unchecked Sendable {
    let clock = ManualClock()
    let foreground: ChatForeground
    let wakes = ChatWakes()
    let reads = Recorded<String>()
    let events = Recorded<SyncEvent>()
    let window: Shared<@Sendable () throws -> [ChatMessage]>
    let after: Shared<@Sendable (Int) throws -> [ChatMessage]>
    private let newest = Shared<Int?>(nil)
    private let ending = Shared<Error?>(nil)
    private let ended = Shared(false)
    private var task: Task<Void, Never>?

    init(
        inForeground: Bool = true,
        window: @escaping @Sendable () throws -> [ChatMessage] = { messages(1...3) },
        after: @escaping @Sendable (Int) throws -> [ChatMessage] = { _ in [] }
    ) {
        foreground = ChatForeground(isForeground: inForeground)
        self.window = Shared(window)
        self.after = Shared(after)
    }

    var failure: Error? {
        ending.value
    }

    var finished: Bool {
        ended.value
    }

    func start(timings: ChatTimings = ChatTimings()) {
        let clock = self.clock
        task = Task.detached { [self] in
            do {
                try await syncMessages(
                    foreground: foreground,
                    wakes: wakes,
                    clock: clock.clock,
                    timings: timings,
                    newest: { self.newest.value },
                    readWindow: {
                        self.reads.append("\(clock.millis) window")
                        return try self.window.value()
                    },
                    readAfter: { from in
                        self.reads.append("\(clock.millis) after \(from)")
                        return try self.after.value(from)
                    },
                    emit: { event in
                        self.events.append(event)
                        switch event {
                        case .window(let read), .after(let read):
                            let top = read.compactMap { $0.sequenceNumber }.max() ?? 0
                            self.newest.value = max(self.newest.value ?? 0, top)
                        case .failed, .foreground:
                            break
                        }
                    }
                )
            } catch {
                self.ending.value = error
            }
            self.ended.value = true
        }
    }

    func stop() {
        task?.cancel()
    }

    /// Waits until the run sleeps on the clock until its next read, waits for the foreground, or
    /// ended.
    @MainActor
    func settle(file: StaticString = #filePath, line: UInt = #line) async {
        await eventually("the reads wait", file: file, line: line) {
            // In the foreground the run sleeps until its next read; in the background it waits for
            // the foreground, with nothing asleep on the clock.
            self.finished || (self.foreground.isForeground ? self.clock.sleeping >= 1 : self.clock.sleeping == 0)
        }
        // A trip to the background ends the sleep through another task: let it get there.
        await letOthersRun(seconds: 0.02)
    }

    /// Moves the clock by `duration`, waking the run at each deadline on the way, as a test
    /// scheduler's virtual time does.
    @MainActor
    func run(for duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let target = clock.now + duration
        await settle(file: file, line: line)
        while let next = clock.nextDeadline, next <= target, !finished {
            let started = clock.sleepsStarted
            clock.set(to: next)
            await eventually("the run read and waits again", file: file, line: line) {
                self.finished || self.clock.sleepsStarted > started
            }
            await settle(file: file, line: line)
        }
        clock.set(to: target)
        await settle(file: file, line: line)
    }

    var foregroundEvents: [Bool] {
        events.values.compactMap { event in
            if case .foreground(let inForeground) = event {
                return inForeground
            }
            return nil
        }
    }
}

/// The message sync behind `ChatClient.messages(_:)`, on a clock that moves only when the test moves
/// it: the latest window at once and every 15 s, the messages after the newest every 4 s in
/// between, nothing in the background.
final class ChatSyncTests: ChatTestCase {
    @MainActor
    func testReadsTheWindowAtOnceThenWhatCameAfterEvery4SecondsAndTheWindowAgainEvery15() async {
        let sync = SyncRun()
        sync.start()
        defer { sync.stop() }
        await sync.settle()
        XCTAssertEqual(sync.reads.values, ["0 window"])

        await sync.run(for: .milliseconds(3_999))
        XCTAssertEqual(sync.reads.values, ["0 window"], "not before 4 s")

        await sync.run(for: .milliseconds(26_001))
        XCTAssertEqual(
            sync.reads.values,
            [
                "0 window",
                "4000 after 3",
                "8000 after 3",
                "12000 after 3",
                "15000 window",
                "19000 after 3",
                "23000 after 3",
                "27000 after 3",
                "30000 window",
            ]
        )
        XCTAssertEqual(sync.foregroundEvents, [true], "the first event says the app is in the foreground")
    }

    @MainActor
    func testTheReadsAfterGoOnFromTheNewestMessage() async {
        let next = Shared(4)
        let sync = SyncRun(after: { _ in
            let sequence = next.value
            next.value = sequence + 1
            return [message(sequence)]
        })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(8))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3", "8000 after 4"])
    }

    @MainActor
    func testNothingIsReadInTheBackgroundAndBackInTheForegroundItReadsAtOnce() async {
        let sync = SyncRun()
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(5))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3"])

        sync.foreground.set(false)
        await sync.settle()
        await sync.run(for: .seconds(2))
        sync.foreground.set(true)
        await sync.settle()
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3", "7000 after 3"], "back within 15 s: what came after, at once")

        sync.foreground.set(false)
        await sync.settle()
        await sync.run(for: .seconds(60))
        XCTAssertEqual(sync.reads.count, 3, "nothing in the background")
        sync.foreground.set(true)
        await sync.settle()
        XCTAssertEqual(sync.reads.values.last, "67000 window", "back after 15 s: the window, at once")

        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.values.last, "71000 after 3")
        XCTAssertEqual(sync.foregroundEvents, [true, false, true, false, true])
    }

    @MainActor
    func testStartingInTheBackgroundWaitsForTheForeground() async {
        let sync = SyncRun(inForeground: false)
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(30))
        XCTAssertEqual(sync.reads.values, [])
        sync.foreground.set(true)
        await sync.settle()
        XCTAssertEqual(sync.reads.values, ["30000 window"])
    }

    @MainActor
    func testAWakeReadsAtOnce() async {
        let sync = SyncRun()
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(1))
        let started = sync.clock.sleepsStarted
        sync.wakes.wake()
        await eventually("the woken read") { sync.clock.sleepsStarted > started }
        await sync.settle()
        XCTAssertEqual(sync.reads.values, ["0 window", "1000 after 3"])
        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.values.last, "5000 after 3", "the next read 4 s after the woken one")
    }

    @MainActor
    func testAFailureThatCanPassIsReportedAndTheNextReadFollows4SecondsLater() async {
        let fail = Shared(true)
        let sync = SyncRun(window: {
            if fail.value {
                throw RxError.network(underlying: URLError(.notConnectedToInternet))
            }
            return messages(1...3)
        })
        sync.start()
        defer { sync.stop() }
        await sync.settle()
        if case .failed? = sync.events.values.last {
        } else {
            XCTFail("the failure is reported: \(sync.events.values)")
        }
        fail.value = false
        await sync.run(for: .milliseconds(3_999))
        XCTAssertEqual(sync.reads.values, ["0 window"])
        await sync.run(for: .milliseconds(1))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 window"], "no window yet: the window again")
        XCTAssertNil(sync.failure)
    }

    @MainActor
    func testAFailedWindowIsReadAgainAtTheNextRead() async {
        let failWindow = Shared(false)
        let sync = SyncRun(window: {
            if failWindow.value {
                throw RxError.server(status: 503)
            }
            return messages(1...3)
        })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(14))
        failWindow.value = true
        await sync.run(for: .seconds(1))
        failWindow.value = false
        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3", "8000 after 3", "12000 after 3", "15000 window", "19000 window"])
    }

    @MainActor
    func testRepeatedFailuresWaitTwiceAsLongEachTimeUpToAMinuteAndAReadThatWorksGoesBackTo4Seconds() async {
        let fail = Shared(true)
        let sync = SyncRun(window: {
            if fail.value {
                throw RxError.server(status: 503)
            }
            return messages(1...3)
        })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .milliseconds(179_999))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 window", "12000 window", "28000 window", "60000 window", "120000 window"])
        fail.value = false
        await sync.run(for: .milliseconds(8_001))
        XCTAssertEqual(Array(sync.reads.values.suffix(3)), ["180000 window", "184000 after 3", "188000 after 3"])
        XCTAssertNil(sync.failure)
    }

    @MainActor
    func testBackInTheForegroundOrWokenItReadsAtOnceAndWaits4SecondsAgain() async {
        let sync = SyncRun(window: { throw RxError.network(underlying: URLError(.notConnectedToInternet)) })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(13))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 window", "12000 window"])
        sync.foreground.set(false)
        await sync.settle()
        await sync.run(for: .seconds(1))
        sync.foreground.set(true)
        await sync.settle()
        await sync.run(for: .seconds(4))
        XCTAssertEqual(Array(sync.reads.values.suffix(2)), ["14000 window", "18000 window"])
        await sync.run(for: .seconds(9))
        XCTAssertEqual(sync.reads.values.last, "26000 window", "then 8 s")
        await sync.run(for: .seconds(1))
        let started = sync.clock.sleepsStarted
        sync.wakes.wake()
        await eventually("the woken read") { sync.clock.sleepsStarted > started }
        await sync.run(for: .seconds(4))
        XCTAssertEqual(Array(sync.reads.values.suffix(2)), ["28000 window", "32000 window"])
    }

    @MainActor
    func testEveryFailureThatCanPassIsSkipped() async {
        let passing: [RxError] = [
            .network(underlying: URLError(.notConnectedToInternet)),
            .timeout,
            .rateLimited(retryAfter: nil),
            .server(status: 502),
            .server(status: 500),
            // The API's fixed 400 "Bad request" for some failures of its own; a read's inputs cannot be wrong.
            .validation(fields: [:], messages: ["Bad request"]),
        ]
        for error in passing {
            let sync = SyncRun(window: { throw error })
            sync.start()
            await sync.run(for: .seconds(12))
            XCTAssertEqual(sync.reads.count, 3, "\(errorCase(error)) is skipped")
            XCTAssertNil(sync.failure)
            sync.stop()
        }
    }

    @MainActor
    func testAnyOtherFailureEndsTheSync() async {
        let ending: [RxError] = [
            .featureUnavailable(feature: "chat"),
            .unauthorized(code: "invalid_token"),
            .notFound,
            // Only the API's fixed 400 body passes: a refused query, or another 4xx, does not.
            .validation(fields: ["limit": ["Not a valid integer."]], messages: []),
            .validation(fields: [:], messages: ["Method not allowed"]),
            .tokenProvider(underlying: URLError(.cannotConnectToHost)),
            // An answer the SDK cannot read reads the same 4 s later.
            .server(status: 200),
        ]
        for error in ending {
            let sync = SyncRun(window: { throw error })
            sync.start()
            await eventually("\(errorCase(error)) ends the reads") { sync.finished }
            XCTAssertEqual(sync.reads.count, 1, "\(errorCase(error)) ends it after one read")
            XCTAssertEqual((sync.failure as? RxError).map { errorCase($0) }, errorCase(error))
        }
    }

    @MainActor
    func testAFullPageIsFollowedByTheNextAtOnce() async {
        let sync = SyncRun(after: { from in
            from < 203 ? messages((from + 1)...min(from + chatPageSize, 203)) : []
        })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3", "4000 after 103", "4000 after 203"])
        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.values.last, "8000 after 203")
    }

    @MainActor
    func testAWindowThatStartsAfterTheNewestMessageReadsThePagesInBetween() async {
        let sync = SyncRun()
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(14))
        sync.reads.removeAll()
        // More messages came in than one window holds.
        sync.window.value = { messages(250...349) }
        sync.after.value = { from in messages((from + 1)...min(from + chatPageSize, 349)) }
        await sync.run(for: .seconds(1))
        XCTAssertEqual(sync.reads.values, ["15000 window", "15000 after 3", "15000 after 103", "15000 after 203"])
    }

    @MainActor
    func testCatchingUpStopsAfterTenPages() async {
        let sync = SyncRun(after: { from in messages((from + 1)...(from + chatPageSize)) })
        sync.start()
        defer { sync.stop() }
        await sync.run(for: .seconds(4))
        XCTAssertEqual(sync.reads.count, 1 + maxCatchUpReads)
    }

    @MainActor
    func testACancelledSyncReadsNothingMore() async {
        let sync = SyncRun()
        sync.start()
        await sync.run(for: .seconds(4))
        sync.stop()
        await eventually("the run ended") { sync.finished }
        await sync.run(for: .seconds(60))
        XCTAssertEqual(sync.reads.values, ["0 window", "4000 after 3"])
        XCTAssertTrue(sync.failure is CancellationError)
    }

    func testTheBackoffDoublesFromItsBaseUpToItsMaximum() {
        let waits = (0...8).map { chatBackoff(base: .seconds(4), failures: $0, max: .seconds(60)) }
        XCTAssertEqual(waits, [4, 4, 8, 16, 32, 60, 60, 60, 60].map { Duration.seconds($0) })
        XCTAssertEqual(chatBackoff(base: .seconds(4), failures: 10_000, max: .seconds(60)), .seconds(60), "a long outage stays at the maximum")
    }
}

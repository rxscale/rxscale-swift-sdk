import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleChat

/// One run of `pollTyping` on a manual clock: the time of every read in milliseconds, every value,
/// and how the run ended.
final class TypingRun: @unchecked Sendable {
    let clock = ManualClock()
    let foreground: ChatForeground
    let reads = Recorded<Int64>()
    let values = Recorded<Bool>()
    let answer: Shared<@Sendable () throws -> TypingWire>
    private let ending = Shared<Error?>(nil)
    private let ended = Shared(false)
    private var task: Task<Void, Never>?

    init(inForeground: Bool = true, answer: @escaping @Sendable () throws -> TypingWire) {
        foreground = ChatForeground(isForeground: inForeground)
        self.answer = Shared(answer)
    }

    var failure: Error? {
        ending.value
    }

    var finished: Bool {
        ended.value
    }

    func start() {
        let clock = self.clock
        task = Task.detached { [self] in
            do {
                try await pollTyping(
                    foreground: foreground,
                    clock: clock.clock,
                    maxBackoff: .seconds(60),
                    emit: { typing in self.values.append(typing) },
                    fetch: {
                        self.reads.append(clock.millis)
                        return try self.answer.value()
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

    @MainActor
    func settle(file: StaticString = #filePath, line: UInt = #line) async {
        await eventually("the reads wait", file: file, line: line) {
            self.finished || (self.foreground.isForeground ? self.clock.sleeping >= 1 : self.clock.sleeping == 0)
        }
        await letOthersRun(seconds: 0.02)
    }

    @MainActor
    func run(for duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let target = clock.now + duration
        await settle(file: file, line: line)
        while let next = clock.nextDeadline, next <= target, !finished {
            let started = clock.sleepsStarted
            clock.set(to: next)
            await eventually("the run read and waits again", file: file, line: line) {
                self.finished || self.clock.sleepsStarted > started || !self.foreground.isForeground
            }
            await settle(file: file, line: line)
        }
        clock.set(to: target)
        await settle(file: file, line: line)
    }
}

private func typingWire(_ typing: Bool, _ interval: Int64) -> TypingWire {
    TypingWire(typing: typing, pollIntervalMs: interval)
}

/// Whether the doctor is typing, behind `ChatClient.typingStatus(_:)`, on a clock that moves only
/// when the test moves it.
final class ChatTypingPollTests: ChatTestCase {
    @MainActor
    func testReadsAtOnceAndThenAfterTheIntervalEachAnswerNames() async {
        let typing = Shared(true)
        let poll = TypingRun(answer: { typingWire(typing.value, typing.value ? 1_500 : 5_000) })
        poll.start()
        defer { poll.stop() }
        await poll.settle()
        XCTAssertEqual(poll.reads.values, [0])
        await poll.run(for: .milliseconds(1_499))
        XCTAssertEqual(poll.reads.values, [0])
        await poll.run(for: .milliseconds(1))
        XCTAssertEqual(poll.reads.values, [0, 1_500])
        typing.value = false
        await poll.run(for: .milliseconds(6_500))
        XCTAssertEqual(poll.reads.values, [0, 1_500, 3_000, 8_000])
        XCTAssertEqual(poll.values.values, [true, true, false, false])
    }

    @MainActor
    func testTheIntervalIsKeptBetweenOneAnd30Seconds() async {
        let interval = Shared<Int64>(0)
        let poll = TypingRun(answer: { typingWire(false, interval.value) })
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .milliseconds(999))
        XCTAssertEqual(poll.reads.values, [0], "an interval of 0 waits 1 s")
        interval.value = 120_000
        await poll.run(for: .milliseconds(30_000))
        XCTAssertEqual(poll.reads.values, [0, 1_000], "an interval of 2 minutes waits 30 s")
        await poll.run(for: .milliseconds(1))
        XCTAssertEqual(poll.reads.values, [0, 1_000, 31_000])
    }

    @MainActor
    func testNothingIsReadInTheBackgroundAndBackInTheForegroundItReadsAtOnce() async {
        let poll = TypingRun(answer: { typingWire(false, 5_000) })
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(1))
        poll.foreground.set(false)
        await poll.settle()
        await poll.run(for: .seconds(60))
        XCTAssertEqual(poll.reads.values, [0])
        poll.foreground.set(true)
        await poll.settle()
        XCTAssertEqual(poll.reads.values, [0, 61_000])
    }

    @MainActor
    func testAFailureThatCanPassIsSkippedAndTheNextReadWaitsAtLeast5Seconds() async {
        let fail = Shared(false)
        let poll = TypingRun(answer: {
            if fail.value {
                throw RxError.network(underlying: URLError(.notConnectedToInternet))
            }
            return typingWire(true, 1_500)
        })
        poll.start()
        defer { poll.stop() }
        await poll.settle()
        fail.value = true
        await poll.run(for: .milliseconds(1_500))
        fail.value = false
        await poll.run(for: .milliseconds(6_500))
        XCTAssertEqual(poll.reads.values, [0, 1_500, 6_500, 8_000])
        XCTAssertEqual(poll.values.values, [true, true, true])
        XCTAssertNil(poll.failure)
    }

    @MainActor
    func testRepeatedFailuresWaitTwiceAsLongEachTimeUpToAMinute() async {
        let fail = Shared(false)
        let poll = TypingRun(answer: {
            if fail.value {
                throw RxError.validation(fields: [:], messages: ["Bad request"])
            }
            return typingWire(false, 5_000)
        })
        poll.start()
        defer { poll.stop() }
        await poll.settle()
        fail.value = true
        await poll.run(for: .seconds(195))
        XCTAssertEqual(poll.reads.values, [0, 5_000, 10_000, 20_000, 40_000, 80_000, 140_000])
        fail.value = false
        await poll.run(for: .seconds(10))
        XCTAssertEqual(Array(poll.reads.values.suffix(2)), [200_000, 205_000], "a read that works goes back to the API's interval")
        XCTAssertNil(poll.failure)
    }

    @MainActor
    func testBackInTheForegroundAfterFailuresItReadsAtOnceAndWaits5SecondsAgain() async {
        let poll = TypingRun(answer: { throw RxError.server(status: 503) })
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(35))
        XCTAssertEqual(poll.reads.values, [0, 5_000, 15_000, 35_000])
        poll.foreground.set(false)
        await poll.settle()
        await poll.run(for: .seconds(1))
        poll.foreground.set(true)
        await poll.settle()
        await poll.run(for: .seconds(5))
        XCTAssertEqual(Array(poll.reads.values.suffix(2)), [36_000, 41_000])
    }

    @MainActor
    func testAFirstReadThatFailsIsFollowedFiveSecondsLater() async {
        let fail = Shared(true)
        let poll = TypingRun(answer: {
            if fail.value {
                throw RxError.server(status: 503)
            }
            return typingWire(false, 5_000)
        })
        poll.start()
        defer { poll.stop() }
        await poll.settle()
        fail.value = false
        await poll.run(for: .milliseconds(4_999))
        XCTAssertEqual(poll.reads.values, [0])
        await poll.run(for: .milliseconds(1))
        XCTAssertEqual(poll.reads.values, [0, 5_000])
    }

    @MainActor
    func testAValidationOtherThanTheAPIsFixedBadRequestEndsTheReads() async {
        let poll = TypingRun(answer: { throw RxError.validation(fields: [:], messages: ["Method not allowed"]) })
        poll.start()
        await eventually("the reads end") { poll.finished }
        XCTAssertEqual(poll.reads.values, [0])
        XCTAssertEqual((poll.failure as? RxError).map { errorCase($0) }, "validation")
    }

    @MainActor
    func testAnyOtherFailureEndsTheReads() async {
        let poll = TypingRun(answer: { throw RxError.featureUnavailable(feature: "chat") })
        poll.start()
        await eventually("the reads end") { poll.finished }
        XCTAssertEqual(poll.reads.values, [0])
        XCTAssertEqual((poll.failure as? RxError).map { errorCase($0) }, "featureUnavailable")
    }
}

/// The wait before a chat screen that could not be loaded starts over by itself.
final class ChatRestartTests: ChatTestCase {
    @MainActor
    func testInTheForegroundItWaits4SecondsThenTwiceAsLongAfterEachFurtherFailureAtMostAMinute() async {
        var waits: [Int64] = []
        for failures in 1...7 {
            let clock = ManualClock()
            let foreground = ChatForeground(isForeground: true)
            let back = Shared<Bool?>(nil)
            let returnedAt = Shared<Int64?>(nil)
            let task = Task.detached {
                back.value = try? await awaitChatRestart(foreground: foreground, clock: clock.clock, timings: ChatTimings(), failures: failures)
                returnedAt.value = clock.millis
            }
            await eventually("the wait sleeps") { clock.sleeping == 1 }
            clock.set(to: clock.nextDeadline ?? .zero)
            await eventually("the wait ended") { returnedAt.value != nil }
            task.cancel()
            XCTAssertEqual(back.value, false, "in the foreground all along")
            waits.append(returnedAt.value ?? -1)
        }
        XCTAssertEqual(waits, [4_000, 8_000, 16_000, 32_000, 60_000, 60_000, 60_000])
    }

    @MainActor
    func testBackInTheForegroundItStartsOverAtOnce() async {
        let clock = ManualClock()
        let foreground = ChatForeground(isForeground: true)
        let back = Shared<Bool?>(nil)
        let returnedAt = Shared<Int64?>(nil)
        let task = Task.detached {
            back.value = try? await awaitChatRestart(foreground: foreground, clock: clock.clock, timings: ChatTimings(), failures: 5)
            returnedAt.value = clock.millis
        }
        defer { task.cancel() }
        await eventually("the wait sleeps") { clock.sleeping == 1 }
        clock.set(to: .seconds(10))
        foreground.set(false)
        await eventually("the sleep ended") { clock.sleeping == 0 }
        clock.set(to: .seconds(130))
        await letOthersRun()
        XCTAssertNil(returnedAt.value, "nothing in the background")
        foreground.set(true)
        await eventually("the wait ended") { returnedAt.value != nil }
        XCTAssertEqual(returnedAt.value, 130_000)
        XCTAssertEqual(back.value, true)
    }

    @MainActor
    func testInTheBackgroundItWaitsForTheForeground() async {
        let clock = ManualClock()
        let foreground = ChatForeground(isForeground: false)
        let returnedAt = Shared<Int64?>(nil)
        let task = Task.detached {
            _ = try? await awaitChatRestart(foreground: foreground, clock: clock.clock, timings: ChatTimings(), failures: 1)
            returnedAt.value = clock.millis
        }
        defer { task.cancel() }
        clock.set(to: .seconds(30))
        await letOthersRun()
        XCTAssertNil(returnedAt.value)
        foreground.set(true)
        await eventually("the wait ended") { returnedAt.value != nil }
        XCTAssertEqual(returnedAt.value, 30_000)
    }
}

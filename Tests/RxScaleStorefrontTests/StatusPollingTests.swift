import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleStorefront

/// One run of `pollStatus` on a manual clock: when each read happened (in whole seconds), every
/// outcome, and how the run ended. Its reads answer with `answers` in order, then `inReview`.
final class PollRun: @unchecked Sendable {
    let clock = ManualClock()
    let foreground: StorefrontForeground
    let reads = Recorded<Int64>()
    let outcomes = Recorded<String>()
    private let answers: Shared<[StatusAnswer]>
    private let ended = Shared(false)
    private var task: Task<Void, Never>?

    init(_ answers: [StatusAnswer], inForeground: Bool = true) {
        self.answers = Shared(answers)
        foreground = StorefrontForeground(isForeground: inForeground)
    }

    var finished: Bool {
        ended.value
    }

    func start() {
        let clock = self.clock
        task = Task.detached { [self] in
            do {
                try await pollStatus(
                    read: {
                        self.reads.append(clock.seconds)
                        var queue = self.answers.value
                        let next = queue.isEmpty ? StatusAnswer.status(.inReview) : queue.removeFirst()
                        self.answers.value = queue
                        switch next {
                        case .status(let status):
                            return requestStatus(status)
                        case .error(let error):
                            throw error
                        }
                    },
                    foreground: foreground,
                    clock: clock.clock,
                    timings: StatusTimings(),
                    emit: { outcome in
                        switch outcome {
                        case .read(let status):
                            self.outcomes.append("read " + fixtureName(status.status))
                        case .failed(let error):
                            self.outcomes.append("failed " + errorName(error))
                        case .ended(let error):
                            self.outcomes.append("ended " + errorName(error))
                        }
                    }
                )
            } catch {
                self.outcomes.append("thrown")
            }
            self.ended.value = true
        }
    }

    func stop() {
        task?.cancel()
    }

    /// Waits until the run sleeps on the clock until its next read, waits for the app to leave or
    /// come back, or ended.
    @MainActor
    func settle(file: StaticString = #filePath, line: UInt = #line) async {
        await eventually("the reads wait", file: file, line: line) {
            self.finished || self.clock.sleeping > 0 || self.foreground.waiting > 0
        }
        // A trip to the background ends a wait through another task: let it get there.
        await letOthersRun(seconds: 0.02)
    }

    /// Moves the clock by `duration`, waking the run at each deadline on the way, as a test
    /// scheduler's virtual time does.
    @MainActor
    func run(for duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let target = clock.now + duration
        await settle(file: file, line: line)
        while let next = clock.nextDeadline, next <= target, !finished {
            let read = reads.count
            clock.set(to: next)
            await eventually("the run read again", file: file, line: line) {
                self.finished || self.reads.count > read
            }
            await settle(file: file, line: line)
        }
        clock.set(to: target)
        await settle(file: file, line: line)
    }
}

/// The status reads on a manual clock: when each read happens and what they report. The same
/// virtual times as the other platform's tests.
final class StatusPollingTests: XCTestCase {
    @MainActor
    func testWhileThePaymentIsAwaitedTheStatusIsReadAtOnceAndThenEveryFourSeconds() async {
        let poll = PollRun(Array(repeating: .status(.awaitingPayment), count: 4))
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .milliseconds(12_001))
        XCTAssertEqual(poll.reads.values, [0, 4, 8, 12])
    }

    @MainActor
    func testAPaidRequestIsReadEveryFifteenSecondsAndOneWithADoctorEveryMinute() async {
        let poll = PollRun([
            .status(.awaitingPayment),
            .status(.awaitingReview),
            .status(.awaitingReview),
            .status(.inReview),
            .status(.needsAttention),
            .status(.unknown),
        ])
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(4 + 15 + 15 + 60 + 60))
        XCTAssertEqual(poll.reads.values, [0, 4, 19, 34, 94, 154])
    }

    @MainActor
    func testAFinishedRequestIsNotReadAgainUntilTheAppReturnsToTheForeground() async {
        for finishedStatus in [StorefrontStatus.paymentFailed, .signed, .declined, .refunded] {
            let poll = PollRun([.status(finishedStatus), .status(finishedStatus)])
            poll.start()
            await poll.run(for: .seconds(600))
            XCTAssertEqual(poll.reads.values, [0], fixtureName(finishedStatus))
            poll.foreground.set(false)
            await poll.settle()
            poll.foreground.set(true)
            // The read is recorded when it is made and its outcome once it is reported, after it
            // returned: wait for both, or the report may still be on its way.
            await eventually("\(fixtureName(finishedStatus)) is read again on return and reported") {
                poll.reads.count == 2 && poll.outcomes.count == 2
            }
            XCTAssertEqual(poll.reads.values, [0, 600], fixtureName(finishedStatus))
            XCTAssertEqual(poll.outcomes.values, ["read " + fixtureName(finishedStatus), "read " + fixtureName(finishedStatus)])
            poll.stop()
        }
    }

    @MainActor
    func testNothingIsReadInTheBackgroundAndTheReturnReadsAtOnce() async {
        let poll = PollRun(Array(repeating: .status(.awaitingPayment), count: 10))
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(1))
        poll.foreground.set(false)
        await poll.settle()
        await poll.run(for: .seconds(120))
        XCTAssertEqual(poll.reads.values, [0], "no read in the background")
        // The patient comes back to the app.
        poll.foreground.set(true)
        await eventually("the return reads at once") { poll.reads.count == 2 }
        XCTAssertEqual(poll.reads.values, [0, 121])
        await poll.run(for: .milliseconds(4_001))
        XCTAssertEqual(poll.reads.values, [0, 121, 125])
    }

    @MainActor
    func testAReturnBeforeTheWaitIsOverReadsAtOnce() async {
        let poll = PollRun([.status(.inReview), .status(.signed)])
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(10))
        poll.foreground.set(false)
        await poll.settle()
        await poll.run(for: .seconds(10))
        poll.foreground.set(true)
        await eventually("the return reads at once") { poll.reads.count == 2 }
        XCTAssertEqual(poll.reads.values, [0, 20], "not at the minute, at the return")
    }

    @MainActor
    func testStartingInTheBackgroundWaitsForTheForeground() async {
        let poll = PollRun([.status(.awaitingPayment)], inForeground: false)
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(30))
        XCTAssertEqual(poll.reads.values, [])
        poll.foreground.set(true)
        await eventually("the first read") { poll.reads.count == 1 }
        XCTAssertEqual(poll.reads.values, [30])
    }

    @MainActor
    func testFailedReadsBackOffAndAReadThatWorksGoesBackToTheInterval() async {
        let offline = RxError.network(underlying: URLError(.notConnectedToInternet))
        let poll = PollRun([
            .status(.awaitingPayment),
            .error(offline),
            .error(.timeout),
            .error(.server(status: 503)),
            .error(.rateLimited(retryAfter: nil)),
            .error(offline),
            .error(offline),
            .status(.awaitingPayment),
            .status(.awaitingPayment),
        ])
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .seconds(190))
        // 4 s, then twice as long after each failure in a row, at most 60 s; then 4 s again.
        XCTAssertEqual(Array(poll.reads.values.prefix(9)), [0, 4, 8, 16, 32, 64, 124, 184, 188])
        XCTAssertEqual(poll.outcomes.values.filter { $0.hasPrefix("failed") }.count, 6)
    }

    @MainActor
    func testAFailedReadOfARequestWithADoctorWaitsAtLeastItsMinute() async {
        let poll = PollRun([.status(.inReview), .error(.server(status: 502)), .status(.inReview)])
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .milliseconds(180_001))
        XCTAssertEqual(poll.reads.values, [0, 60, 120, 180])
    }

    @MainActor
    func testTheAPIsOwnBadRequestIsReadAgainButOtherRefusalsEndTheReads() async {
        let passing = PollRun([.error(.validation(fields: [:], messages: ["Bad request"])), .status(.inReview)])
        passing.start()
        await passing.run(for: .milliseconds(4_001))
        XCTAssertEqual(passing.reads.values, [0, 4])
        XCTAssertEqual(passing.outcomes.values.last, "read inReview")
        passing.stop()

        let ending: [RxError] = [
            .notFound,
            .validation(fields: ["tracking_token": ["Invalid."]], messages: []),
            .server(status: 200),
            .unauthorized(code: nil),
        ]
        for error in ending {
            let poll = PollRun([.error(error)])
            poll.start()
            await eventually("\(errorName(error)) ends the reads") { poll.finished }
            await poll.run(for: .seconds(600))
            XCTAssertEqual(poll.reads.values, [0], errorName(error))
            XCTAssertEqual(poll.outcomes.values, ["ended " + errorName(error)], "the reads end without throwing")
        }
    }

    @MainActor
    func testEachReadIsReportedInOrder() async {
        let poll = PollRun([.status(.awaitingPayment), .error(.timeout), .status(.awaitingReview)])
        poll.start()
        defer { poll.stop() }
        await poll.run(for: .milliseconds(12_001))
        XCTAssertEqual(Array(poll.outcomes.values.prefix(3)), ["read awaitingPayment", "failed timeout", "read awaitingReview"])
    }

    /// The app's flow counts its waits and the confirmation's hour on the clock that goes on while
    /// the device sleeps, not on the one that stops.
    func testTheAppsClockIsTheOneThatGoesOnWhileTheDeviceSleeps() {
        XCTAssertEqual(StorefrontClock.continuous.source, ObjectIdentifier(ContinuousClock.self))
        XCTAssertNotEqual(StorefrontClock.continuous.source, ObjectIdentifier(SuspendingClock.self))
    }

    @MainActor
    func testAClockCountingOnAnotherReadsAndSleepsOnIt() async throws {
        let manual = ManualClock()
        let clock = StorefrontClock.counting(on: SteppedClock(manual))
        XCTAssertEqual(clock.source, ObjectIdentifier(SteppedClock.self))
        manual.advance(by: .seconds(5))
        XCTAssertEqual(clock.now(), .seconds(5))
        let slept = Task {
            try await clock.sleep(.seconds(10))
        }
        await eventually("the sleep waits on the clock") { manual.sleeping == 1 }
        manual.advance(by: .seconds(10))
        try await bounded("the sleep") { try await slept.value }
        XCTAssertEqual(clock.now(), .seconds(15))
    }

    @MainActor
    func testTheReadsEndWithNothingMoreWhenTheirTaskIsCancelled() async {
        let poll = PollRun(Array(repeating: .status(.awaitingPayment), count: 10))
        poll.start()
        await poll.settle()
        poll.stop()
        await eventually("the run ended") { poll.finished }
        poll.clock.advance(by: .seconds(60))
        await letOthersRun()
        XCTAssertEqual(poll.reads.values, [0])
        XCTAssertEqual(poll.outcomes.values.last, "thrown", "the cancellation is thrown")
    }
}

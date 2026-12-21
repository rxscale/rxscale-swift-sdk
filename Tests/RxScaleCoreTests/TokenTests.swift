import XCTest
@_spi(RxScaleInternal) @testable import RxScaleCore

final class TokenTests: XCTestCase {
    func testRefreshesTokenBeforeExpiry() async throws {
        let fixtures = try loadFixtures("core").filter { $0.fixture.kind == "token" }
        XCTAssertGreaterThanOrEqual(fixtures.count, 5, "the token fixtures are present")
        await runFixtures(fixtures)

        let byName = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.name, $0.fixture) })
        XCTAssertEqual(byName["token-replaced-before-expiry"]?.expected.providerCalls, 2)
        XCTAssertEqual(byName["token-reused-while-valid"]?.expected.providerCalls, 1)
    }

    func testReadsExpWithoutTheSigningKey() {
        XCTAssertEqual(jwtExpiry(jwt(exp: 1_800_000_600)), 1_800_000_600)
        // base64url with '-' or '_' and without padding
        let payload = base64URL(Data("{\"exp\":1800000000,\"n\":\"??>>\"}".utf8))
        XCTAssertTrue(payload.contains("-") || payload.contains("_"), payload)
        XCTAssertEqual(jwtExpiry("e30.\(payload).x"), 1_800_000_000)
        let padded = Data("{\"exp\":1800000000.9}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        XCTAssertEqual(jwtExpiry("e30.\(padded).x"), 1_800_000_000)
        XCTAssertNil(jwtExpiry("opaque-token"))
        XCTAssertNil(jwtExpiry("e30.e30.x"))
        XCTAssertNil(jwtExpiry("e30.!!!.x"))
        XCTAssertNil(jwtExpiry("e30.\(base64URL(Data("{\"exp\":\"1800000000\"}".utf8))).x"), "a string exp is not read")
        XCTAssertNil(jwtExpiry("e30.\(base64URL(Data("{\"exp\":true}".utf8))).x"), "a boolean exp is not read")
        XCTAssertNil(jwtExpiry(jwt(exp: nil)))
    }

    func testAPayloadInPlainBase64IsUnreadable() {
        // The same claims as above in plain base64, whose alphabet has '+' and '/' instead of '-' and '_'.
        let plain = Data("{\"exp\":1800000000,\"n\":\"??>>\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        XCTAssertTrue(plain.contains("+") || plain.contains("/"), plain)
        XCTAssertNil(jwtExpiry("e30.\(plain).x"), "a JWT is base64url only")
        XCTAssertNil(jwtClaims("e30.\(plain).x"))
    }

    func testComparesExpiryInWholeSeconds() async throws {
        // The clock is read down to whole seconds: 0.7 s into a second, an exp 30 s after that second
        // still has 30 s left, which is used.
        let keptCalls = Counter()
        let kept = RxTokenCache(
            provider: {
                _ = keptCalls.next()
                return jwt(exp: nowEpochSeconds + 30)
            },
            now: { TimeInterval(nowEpochSeconds) + 0.7 }
        )
        _ = try await kept.token()
        _ = try await kept.token()
        XCTAssertEqual(keptCalls.value, 1, "30 s left in whole seconds is still used")

        // exp is read down too: 29.99 s left counts as 29 s, which is replaced.
        let replacedCalls = Counter()
        let payload = base64URL(Data("{\"exp\":\(nowEpochSeconds + 29).99}".utf8))
        let replaced = RxTokenCache(
            provider: {
                _ = replacedCalls.next()
                return "e30.\(payload).x"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        _ = try await replaced.token()
        _ = try await replaced.token()
        XCTAssertEqual(replacedCalls.value, 2, "29 s left is replaced")
    }

    func testConcurrentWaitersShareOneProviderCallForEveryKindOfToken() async throws {
        let kinds: [(kind: String, token: String)] = [
            ("opaque", "opaque-token"),
            ("unreadable exp", jwt(exp: nil)),
            ("less than 30 s left", jwt(exp: nowEpochSeconds + 10)),
            ("valid", jwt(exp: nowEpochSeconds + 600)),
        ]
        for (kind, token) in kinds {
            let gate = ProviderGate()
            let cache = RxTokenCache(provider: { try await gate.provide() }, now: { TimeInterval(nowEpochSeconds) })
            let waiters = (0..<5).map { _ in Task { try await cache.token() } }
            try await waitUntil("\(kind): five callers wait") { await cache.waitingCallers() == 5 }

            gate.open(token)

            var received: [String] = []
            for waiter in waiters {
                received.append(try await waiter.value)
            }
            XCTAssertEqual(received, [String](repeating: token, count: 5), "\(kind): every waiter gets the token")
            XCTAssertEqual(gate.callCount, 1, "\(kind): one provider call")
        }
    }

    func testACancelledWaiterStopsWaitingAndDoesNotCancelTheCallTheOtherWaits() async throws {
        for cancelFirst in [true, false] {
            let which = cancelFirst ? "first" : "last"
            let gate = ProviderGate()
            let cache = RxTokenCache(provider: { try await gate.provide() }, now: { TimeInterval(nowEpochSeconds) })
            let waiters = (0..<2).map { _ in Task { try await cache.token() } }
            try await waitUntil("two callers wait") { await cache.waitingCallers() == 2 }
            let cancelledIndex = cancelFirst ? 0 : 1
            // Opens the gate if the cancelled waiter went on waiting, so that a failure does not hang.
            let watchdog = Task {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                gate.open("opened-by-the-watchdog")
            }

            waiters[cancelledIndex].cancel()
            let cancelledResult = await waiters[cancelledIndex].result
            let answeredBeforeItEnded = gate.isOpen
            watchdog.cancel()

            XCTAssertTrue(isCancellation(cancelledResult), "the \(which) waiter throws CancellationError: \(cancelledResult)")
            XCTAssertFalse(answeredBeforeItEnded, "the cancelled \(which) waiter stops waiting before the provider answers")
            gate.open("opaque-token")
            let token = try await waiters[1 - cancelledIndex].value
            XCTAssertEqual(token, "opaque-token", "the other waiter gets the token")
            XCTAssertFalse(gate.sawCancellation, "a waiter is left, so cancelling the \(which) one leaves the provider call running")
            XCTAssertEqual(gate.callCount, 1)
        }
    }

    func testCancellingEveryWaiterCancelsTheProviderCall() async throws {
        let gate = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                if calls.next() == 0 {
                    return try await gate.provide()
                }
                return "fresh-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let waiters = (0..<2).map { _ in Task { try await cache.token() } }
        try await waitUntil("two callers wait") { await cache.waitingCallers() == 2 }

        for waiter in waiters {
            waiter.cancel()
        }
        for waiter in waiters {
            let result = await waiter.result
            XCTAssertTrue(isCancellation(result), "every waiter throws CancellationError: \(result)")
        }

        try await waitUntil("the provider call is cancelled once nobody waits for it") { gate.sawCancellation }
        let next = try await cache.token()
        XCTAssertEqual(next, "fresh-token", "the next caller starts a new call")
        XCTAssertEqual(calls.value, 2)
    }

    func testAProviderThatNeverAnswersIsAskedAgainOnceItsOnlyWaiterIsCancelled() async throws {
        let gate = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                if calls.next() == 0 {
                    // Never answers during the test, not even when its task is cancelled.
                    return try await gate.provideIgnoringCancellation()
                }
                return "second-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        // Lets the first call end if the cache kept waiting for it, so that a failure does not hang.
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            gate.open("opened-by-the-watchdog")
        }
        defer {
            watchdog.cancel()
            gate.open("the first call ends after the test")
        }
        let first = Task { try await cache.token() }
        try await waitUntil("the caller waits") { await cache.waitingCallers() == 1 }

        first.cancel()
        let firstResult = await first.result
        let second = try await cache.token()
        let answered = gate.isOpen

        XCTAssertTrue(isCancellation(firstResult), "the only waiter throws CancellationError: \(firstResult)")
        XCTAssertEqual(second, "second-token", "the next caller starts a new call, which returns")
        XCTAssertFalse(answered, "without waiting for the call that never answers")
        XCTAssertEqual(calls.value, 2)
    }

    func testTheLateAnswerOfACallNobodyWaitsForIsNotKept() async throws {
        let gate = ProviderGate()
        let calls = Counter()
        let late = jwt(exp: nowEpochSeconds + 600, id: 0)
        let cache = RxTokenCache(
            provider: {
                if calls.next() == 0 {
                    // Answers only once the gate opens, even after its task was cancelled.
                    return try await gate.provideIgnoringCancellation()
                }
                return "second-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let first = Task { try await cache.token() }
        try await waitUntil("the caller waits") { await cache.waitingCallers() == 1 }
        first.cancel()
        _ = await first.result

        // A valid JWT, which the cache would keep for 10 minutes if it took this answer.
        gate.open(late)
        try await waitUntil("the abandoned call ended") { await cache.endedCalls() == 1 }
        let next = try await cache.token()

        XCTAssertEqual(next, "second-token", "the answer of a call nobody waited for any more is dropped")
        XCTAssertEqual(calls.value, 2)
    }

    func testTheLateAnswerOfAnAbandonedCallLeavesTheCallInFlightShared() async throws {
        let abandoned = ProviderGate()
        let current = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                switch calls.next() {
                case 0:
                    return try await abandoned.provideIgnoringCancellation()
                case 1:
                    return try await current.provide()
                default:
                    return "third-token"
                }
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let first = Task { try await cache.token() }
        try await waitUntil("the first caller waits") { await cache.waitingCallers() == 1 }
        first.cancel()
        _ = await first.result
        let second = Task { try await cache.token() }
        try await waitUntil("the second caller waits for a new call") {
            let waiting = await cache.waitingCallers()
            return current.callCount == 1 && waiting == 1
        }

        // The abandoned call answers while the new one is in flight.
        abandoned.open(jwt(exp: nowEpochSeconds + 600, id: 0))
        try await waitUntil("the abandoned call ended") { await cache.endedCalls() == 1 }
        let third = Task { try await cache.token() }
        try await waitUntil("the third caller joined a call") {
            let waiting = await cache.waitingCallers()
            return waiting == 2 || calls.value > 2
        }

        XCTAssertEqual(calls.value, 2, "the third caller joins the call in flight instead of starting one")
        current.open("second-token")
        let secondToken = try await second.value
        let thirdToken = try await third.value
        XCTAssertEqual([secondToken, thirdToken], ["second-token", "second-token"])
    }

    func testTheProviderRunsAtThePriorityOfTheCallerThatStartedIt() async throws {
        // A .low caller that nothing waits on: awaiting a task would escalate it to the waiting
        // task's priority, an expectation does not. Nothing else raises it on the way: its callers
        // wait on a continuation, never on the provider's task.
        let lowPriorities = Recorder<TaskPriority>()
        let lowCache = RxTokenCache(
            provider: {
                lowPriorities.append(Task.currentPriority)
                return "opaque-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let lowDone = expectation(description: "the .low caller has its token")
        Task(priority: .low) {
            _ = try? await lowCache.token()
            lowDone.fulfill()
        }
        await fulfillment(of: [lowDone], timeout: 5)
        XCTAssertEqual(lowPriorities.values, [.low], "the provider of a .low caller runs at .low, not at a fixed priority")

        // A .high caller, awaited here: escalation could only raise it, and .high is the top.
        let highPriorities = Recorder<TaskPriority>()
        let highCache = RxTokenCache(
            provider: {
                highPriorities.append(Task.currentPriority)
                return "opaque-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        _ = try await Task(priority: .high) { try await highCache.token() }.value
        XCTAssertEqual(highPriorities.values.count, 1)
        for priority in highPriorities.values {
            XCTAssertGreaterThanOrEqual(priority.rawValue, TaskPriority.high.rawValue, "the provider of a .high caller runs at \(priority)")
        }
    }

    func testAFailedCallIsSharedAndTheNextCallAsksAgain() async throws {
        struct NoSignedInPatient: Error {}
        let gate = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                if calls.next() == 0 {
                    return try await gate.provide()
                }
                return "opaque-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let waiters = (0..<3).map { _ in Task { try await cache.token() } }
        try await waitUntil("three callers wait") { await cache.waitingCallers() == 3 }

        gate.fail(NoSignedInPatient())

        for waiter in waiters {
            let result = await waiter.result
            guard case .failure(let error) = result else {
                XCTFail("every waiter gets the failure, got \(result)")
                continue
            }
            XCTAssertTrue(error is NoSignedInPatient, "every waiter gets the provider's error, got \(error)")
        }
        let next = try await cache.token()
        XCTAssertEqual(next, "opaque-token", "the call after a failure asks the provider again")
        XCTAssertEqual(calls.value, 2)
    }

    func testConcurrent401sRefreshTheTokenOnce() async throws {
        let first = jwt(exp: nowEpochSeconds + 600, id: 0)
        let second = jwt(exp: nowEpochSeconds + 600, id: 1)
        let server = StubServer { request in
            request.header("X-RxScale-Booking-Token") == first
                ? .response(status: 401, headers: [:], body: nil)
                : .response(status: 200, headers: [:], body: Data("{}".utf8))
        }
        server.start()
        defer { server.stop() }
        // The first token waits until all three requests ask for it, so that each one sends it.
        let gate = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                let index = calls.next()
                if index == 0 {
                    return try await gate.provide()
                }
                return jwt(exp: nowEpochSeconds + 600, id: index)
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let client = testClient()
        let request = RxRequest(
            method: "GET",
            path: "/v1/conformance",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let requests = (0..<3).map { _ in Task { try await client.send(request).status } }
        try await waitUntil("three requests wait for the first token") { await cache.waitingCallers() == 3 }

        gate.open(first)

        var statuses: [Int] = []
        for pending in requests {
            statuses.append(try await pending.value)
        }
        XCTAssertEqual(statuses, [200, 200, 200])
        XCTAssertEqual(calls.value, 2, "one call for the first token, one for the refresh")
        let sent = server.requests.compactMap { $0.header("X-RxScale-Booking-Token") }
        let counts = Dictionary(grouping: sent, by: { $0 }).mapValues { $0.count }
        XCTAssertEqual(counts, [first: 3, second: 3], "each request is sent once with each token")
    }

    func testConcurrent404sRefreshTheBookingTokenOnce() async throws {
        let first = jwt(exp: nowEpochSeconds + 600, id: 0)
        let second = jwt(exp: nowEpochSeconds + 600, id: 1)
        let server = StubServer { request in
            request.header("X-RxScale-Booking-Token") == first
                ? .response(status: 404, headers: [:], body: Data("{\"error\":\"Resource not found\"}".utf8))
                : .response(status: 200, headers: [:], body: Data("{}".utf8))
        }
        server.start()
        defer { server.stop() }
        let gate = ProviderGate()
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                let index = calls.next()
                if index == 0 {
                    return try await gate.provide()
                }
                return jwt(exp: nowEpochSeconds + 600, id: index)
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let client = testClient()
        let request = RxRequest(
            method: "POST",
            path: "/v1/scheduling/holds/{uid}/confirm",
            pathArguments: ["uid": "appointment-0001"],
            headers: ["Idempotency-Key": "key-0001"],
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let requests = (0..<3).map { _ in Task { try await client.send(request).status } }
        try await waitUntil("three requests wait for the first token") { await cache.waitingCallers() == 3 }

        gate.open(first)

        var statuses: [Int] = []
        for pending in requests {
            statuses.append(try await pending.value)
        }
        XCTAssertEqual(statuses, [200, 200, 200])
        XCTAssertEqual(calls.value, 2, "one call for the first token, one for the refresh")
        let sent = server.requests
        let counts = Dictionary(grouping: sent.compactMap { $0.header("X-RxScale-Booking-Token") }, by: { $0 }).mapValues { $0.count }
        XCTAssertEqual(counts, [first: 3, second: 3], "each request is sent once with each token")
        XCTAssertEqual(sent.map { $0.header("Idempotency-Key") }, Array(repeating: "key-0001", count: sent.count))
    }

    func testA404OnAnotherTokenIsNotFoundWithoutARetry() async throws {
        let server = StubServer(replies: [
            .response(status: 404, headers: [:], body: Data("{\"error\":\"Resource not found\"}".utf8)),
        ])
        server.start()
        defer { server.stop() }
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                _ = calls.next()
                return "opaque-token"
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        do {
            _ = try await testClient().send(RxRequest(
                method: "POST",
                path: "/v1/conformance",
                auth: .token(headerName: "Authorization", scheme: "Bearer", tokens: cache)
            ))
            XCTFail("expected notFound")
        } catch RxError.notFound {
            XCTAssertEqual(server.requests.count, 1, "a 404 on a token other than the booking token is not retried")
            XCTAssertEqual(calls.value, 1)
            XCTAssertEqual(server.requests.first?.header("Authorization"), "Bearer opaque-token")
        } catch {
            XCTFail("expected RxError.notFound, got \(error)")
        }
    }

    func testACancelledRequestStopsWaitingForTheProvider() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        let gate = ProviderGate()
        let cache = RxTokenCache(provider: { try await gate.provide() }, now: { TimeInterval(nowEpochSeconds) })
        let client = testClient()
        let request = RxRequest(
            method: "GET",
            path: "/v1/conformance",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let pending = Task { try await client.send(request) }
        try await waitUntil("the request waits for its token") { await cache.waitingCallers() == 1 }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            gate.open("opened-by-the-watchdog")
        }

        pending.cancel()
        let result = await pending.result
        let answeredBeforeItEnded = gate.isOpen
        watchdog.cancel()

        XCTAssertTrue(isCancellation(result), "the caller's own cancellation is CancellationError, not tokenProvider: \(result)")
        XCTAssertFalse(answeredBeforeItEnded, "the cancelled request stops waiting before the provider answers")
        XCTAssertEqual(server.requests.count, 0, "nothing is sent")
        try await waitUntil("the provider call is cancelled: no other request waits for it") { gate.sawCancellation }
    }

    func testOtherModulesReadTheSameExpiryAsADate() {
        XCTAssertEqual(jwtExpiresAt(jwt(exp: 1_800_000_600)), Date(timeIntervalSince1970: 1_800_000_600))
        XCTAssertNil(jwtExpiresAt("opaque-token"))
        XCTAssertNil(jwtExpiresAt(jwt(exp: nil)))
    }

    func testInvalidatingAnOlderTokenKeepsTheCurrentOne() async throws {
        let calls = Counter()
        let cache = RxTokenCache(
            provider: { jwt(exp: nowEpochSeconds + 600 + Int64(calls.next())) },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let first = try await cache.token()
        await cache.invalidate("some-older-token")
        let stillFirst = try await cache.token()
        XCTAssertEqual(stillFirst, first)
        await cache.invalidate(first)
        let second = try await cache.token()
        XCTAssertEqual(second, jwt(exp: nowEpochSeconds + 601))
        XCTAssertEqual(calls.value, 2)
    }

    func testConcurrentRequestsShareOneProviderCall() async throws {
        let server = StubServer(replies: [StubReply](repeating: .response(status: 200, headers: [:], body: nil), count: 5))
        server.start()
        defer { server.stop() }
        let calls = Counter()
        let cache = RxTokenCache(
            provider: {
                let index = calls.next()
                try await Task.sleep(nanoseconds: 50_000_000)
                return jwt(exp: nowEpochSeconds + 600, id: index)
            },
            now: { TimeInterval(nowEpochSeconds) }
        )
        let client = testClient()
        let request = RxRequest(
            method: "GET",
            path: "/v1/x",
            auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
        )
        let statuses = try await withThrowingTaskGroup(of: Int.self, returning: [Int].self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await client.send(request).status
                }
            }
            var collected: [Int] = []
            for try await status in group {
                collected.append(status)
            }
            return collected
        }

        XCTAssertEqual(statuses, [200, 200, 200, 200, 200])
        XCTAssertEqual(calls.value, 1, "concurrent requests ask the provider once")
        let sent = Set(server.requests.compactMap { $0.header("X-RxScale-Booking-Token") })
        XCTAssertEqual(sent, [jwt(exp: nowEpochSeconds + 600, id: 0)])
    }

    func testSendsTheTokenWithItsScheme() async throws {
        let server = StubServer(replies: [.response(status: 200, headers: [:], body: nil)])
        server.start()
        defer { server.stop() }
        let cache = RxTokenCache(provider: { "opaque-token" }, now: { TimeInterval(nowEpochSeconds) })
        _ = try await testClient().send(RxRequest(
            method: "GET",
            path: "/v1/x",
            auth: .token(headerName: "Authorization", scheme: "Bearer", tokens: cache)
        ))
        XCTAssertEqual(server.requests.first?.header("Authorization"), "Bearer opaque-token")
    }

    func testProviderErrorsReachTheCallerAsTokenProvider() async {
        struct BackendDown: Error {}
        let cache = RxTokenCache(provider: { throw BackendDown() }, now: { TimeInterval(nowEpochSeconds) })
        do {
            _ = try await testClient().send(RxRequest(
                method: "GET",
                path: "/v1/x",
                auth: .token(headerName: "X-RxScale-Booking-Token", scheme: nil, tokens: cache)
            ))
            XCTFail("expected the provider's error")
        } catch RxError.tokenProvider(let underlying) {
            XCTAssertTrue(underlying is BackendDown, "the provider's error is underlying, got \(underlying)")
        } catch {
            XCTFail("expected RxError.tokenProvider, got \(error)")
        }
    }
}

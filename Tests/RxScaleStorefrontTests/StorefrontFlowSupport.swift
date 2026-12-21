import Foundation
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
import RxScaleQuestionnaire
@testable import RxScaleStorefront

let questionnaireModel: [String: RxJSON] = [
    "pages": .array([
        .object([
            "name": .string("about_you"),
            "elements": .array([
                .object([
                    "type": .string("text"),
                    "name": .string("height_cm"),
                    "title": .string("Your height in cm"),
                    "isRequired": .bool(true),
                ]),
            ]),
        ]),
    ]),
]

let exampleAnswers: [String: RxJSON] = ["height_cm": .string("172")]

let insuranceField = StorefrontProfileField(key: "insurance_company", name: "Health insurance", type: "string")

/// The field the age rule needs; only where a test needs that rule, and never next to a name or an
/// address.
let dateOfBirthField = StorefrontProfileField(key: "date_of_birth", name: "Date of birth", type: "date_of_birth")

let requiredText = StorefrontAcknowledgment(
    key: "review_not_prescription",
    isRequired: true,
    textUid: "acknowledgment-text-0001",
    version: 3,
    body: "You pay for a doctor's review. The doctor may decline the request."
)

let optionalText = StorefrontAcknowledgment(
    key: "product_news",
    isRequired: false,
    textUid: "acknowledgment-text-0002",
    version: 1,
    body: "Send me news about Example Shop."
)

func exampleConfigurator(
    profileFields: [StorefrontProfileField] = [insuranceField],
    acknowledgments: [StorefrontAcknowledgment] = [requiredText, optionalText],
    model: [String: RxJSON] = questionnaireModel,
    isTestMode: Bool = false
) -> StorefrontConfigurator {
    StorefrontConfigurator(
        slug: exampleSlug,
        displayName: "Example Shop",
        supportEmail: "support@example.com",
        continueURL: nil,
        isTestMode: isTestMode,
        reviewFee: StorefrontMoney(amount: 2900, currency: "EUR"),
        questionnaire: StorefrontQuestionnaire(model: model, theme: nil),
        acknowledgments: acknowledgments,
        profileFields: profileFields
    )
}

func requestStatus(_ status: StorefrontStatus) -> StorefrontRequestStatus {
    StorefrontRequestStatus(
        status: status,
        submittedAt: Date(timeIntervalSince1970: 1_800_000_000),
        destination: StorefrontDestination(pharmacyEmail: "pharmacy@example.org", canChange: true)
    )
}

/// `day` moved by `years`, then by `days` (negative is earlier), on the Gregorian calendar: the tests
/// compute every date from their fixed day, and hold no date of a person.
func shifted(_ day: StorefrontDay, years: Int = 0, days: Int = 0) -> StorefrontDay {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    var date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day))!
    date = calendar.date(byAdding: .year, value: years, to: date)!
    date = calendar.date(byAdding: .day, value: days, to: date)!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return StorefrontDay(year: parts.year!, month: parts.month!, day: parts.day!)!
}

/// `day` as `YYYY-MM-DD`.
func isoText(_ day: StorefrontDay) -> String {
    String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
}

/// `day` as `DD.MM.YYYY`.
func germanText(_ day: StorefrontDay) -> String {
    String(format: "%02d.%02d.%04d", day.day, day.month, day.year)
}

/// The latest leap year up to `day`'s year.
func leapYearBefore(_ day: StorefrontDay) -> Int {
    var year = day.year
    while !((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) {
        year -= 1
    }
    return year
}

/// A value the test hands over later: whoever waits for it resumes when the test completes or
/// fails it. It does not end with its waiter's cancellation.
final class Pending<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome: Result<Value, Error>?
    private var waiting: [CheckedContinuation<Value, Error>] = []

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
            lock.lock()
            if let outcome = outcome {
                lock.unlock()
                continuation.resume(with: outcome)
                return
            }
            waiting.append(continuation)
            lock.unlock()
        }
    }

    func complete(_ value: Value) {
        finish(.success(value))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Value, Error>) {
        lock.lock()
        outcome = result
        let continuations = waiting
        waiting = []
        lock.unlock()
        for continuation in continuations {
            continuation.resume(with: result)
        }
    }
}

extension StorefrontFlow {
    /// `idle()`, bounded: a call that never ends fails the test within 10 s instead of holding the
    /// whole test run.
    func settled(file: StaticString = #filePath, line: UInt = #line) async {
        _ = try? await bounded("the flow's calls", file: file, line: line) { [self] in
            await self.idle()
        }
    }
}

/// What a status read answers in a test.
enum StatusAnswer: Sendable {
    case status(StorefrontStatus)
    case error(RxError)
}

/// A storefront whose answers the test decides, recording every call. The kept request behaves as
/// the client keeps it: written with each submitted request.
final class FakeStorefront: @unchecked Sendable {
    let configurator = Shared<@Sendable () async throws -> StorefrontConfigurator>({ exampleConfigurator() })
    let configuratorReads = Shared(0)
    let codeRequests = Recorded<String>()
    let requestCode = Shared<@Sendable (String) async throws -> Void>({ _ in })
    let confirmations = Recorded<[String]>()
    let confirm = Shared<@Sendable (String, String) async throws -> String>({ _, _ in verificationToken0001 })
    let submitted = Recorded<StorefrontRequest>()
    let submit = Shared<@Sendable (StorefrontRequest) async throws -> SubmittedRequest>({ _ in
        SubmittedRequest(checkoutURL: checkoutPage, trackingToken: trackingToken0001)
    })

    /// The answers of the status reads in order; then `awaitingPayment`.
    let statuses = Shared<[StatusAnswer]>([])
    let statusReads = Recorded<String>()

    let kept = Shared<KeptRequest?>(nil)
    let keptFails = Shared<RxError?>(nil)
    let checkoutDrops = Shared(0)

    func answerStatuses(_ answers: StatusAnswer...) {
        statuses.value += answers
    }

    func calls() -> StorefrontCalls {
        StorefrontCalls(
            configurator: { [self] in
                configuratorReads.value += 1
                return try await configurator.value()
            },
            requestCode: { [self] email in
                codeRequests.append(email)
                try await requestCode.value(email)
            },
            confirm: { [self] email, code in
                confirmations.append([email, code])
                return try await confirm.value(email, code)
            },
            submit: { [self] request in
                submitted.append(request)
                let answer = try await submit.value(request)
                kept.value = KeptRequest(trackingToken: answer.trackingToken, checkoutURL: answer.checkoutURL)
                return answer
            },
            status: { [self] token in
                statusReads.append(token)
                var queue = statuses.value
                let next = queue.isEmpty ? StatusAnswer.status(.awaitingPayment) : queue.removeFirst()
                statuses.value = queue
                switch next {
                case .status(let status):
                    return requestStatus(status)
                case .error(let error):
                    throw error
                }
            },
            keptRequest: { [self] in
                if let error = keptFails.value {
                    throw error
                }
                return kept.value
            },
            dropCheckout: { [self] in
                checkoutDrops.value += 1
                if var request = kept.value {
                    request.checkoutURL = nil
                    kept.value = request
                }
            }
        )
    }
}

/// A flow's event by name, never more than its kind and its error's case.
func eventName(_ event: RxStorefrontEvent) -> String {
    switch event {
    case .verified:
        return "verified"
    case .submitted:
        return "submitted"
    case .statusChanged(let status):
        return "status " + fixtureName(status)
    case .failed(let error):
        return "failed " + errorName(error)
    }
}

/// The module's texts in `code`'s language.
func storefrontLanguage(_ code: String) throws -> Bundle {
    let path = try XCTUnwrap(storefrontBundle.path(forResource: code, ofType: "lproj"), "\(code).lproj is in the bundle")
    return try XCTUnwrap(Bundle(path: path))
}

/// Flows over one fake storefront, one clock and one foreground, as the screens of one app; what
/// they report and what VoiceOver hears.
@MainActor
final class FlowHarness {
    let storefront = FakeStorefront()
    let foreground = StorefrontForeground(isForeground: true)
    let clock = ManualClock()
    let english: Bundle
    var events: [String] = []
    var announcements: [String] = []
    var screens: [String] = []
    var today = StorefrontDay(year: 2027, month: 1, day: 15)!
    private(set) var flows: [StorefrontFlow] = []

    init() throws {
        english = try storefrontLanguage("en")
    }

    /// A flow on the screen, started; with `waitForStart`, once its first call has ended.
    func flow(apiBaseURL: String = "https://api.rxscale.com", waitForStart: Bool = true) async -> StorefrontFlow {
        let day = today
        let flow = StorefrontFlow(
            calls: storefront.calls(),
            foreground: foreground,
            clock: clock.clock,
            today: { day },
            apiBaseURL: URL(string: apiBaseURL)!,
            bundle: english,
            announce: { [weak self] text in self?.announcements.append(text) },
            screenChanged: { [weak self] title in self?.screens.append(title) },
            onEvent: { [weak self] event in self?.events.append(eventName(event)) }
        )
        flows.append(flow)
        flow.appeared()
        if waitForStart {
            await flow.settled()
        }
        return flow
    }

    /// Waits until the status reads wait: asleep on the clock until the next read, or waiting for the
    /// app to leave or come back.
    func settleReads(file: StaticString = #filePath, line: UInt = #line) async {
        let manual = clock
        let app = foreground
        await eventually("the reads wait", file: file, line: line) {
            manual.sleeping > 0 || app.waiting > 0
        }
        // A trip to the background ends a wait through another task: let it get there.
        await letOthersRun(seconds: 0.02)
    }

    /// Moves the clock by `duration`, waking the reads at each deadline on the way, as a test
    /// scheduler's virtual time does.
    func advance(_ duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let manual = clock
        let reads = storefront.statusReads
        let target = manual.now + duration
        await settleReads(file: file, line: line)
        while let next = manual.nextDeadline, next <= target {
            let started = manual.sleepsStarted
            let read = reads.count
            manual.set(to: next)
            // The reads read again (and then wait), or a wait that reads nothing sleeps again.
            await eventually("the reads read or wait again", file: file, line: line) {
                manual.sleepsStarted > started || reads.count > read
            }
            await settleReads(file: file, line: line)
        }
        manual.set(to: target)
        await letOthersRun(seconds: 0.02)
    }

    func atCode(_ flow: StorefrontFlow) async {
        flow.setEmail(patientEmail)
        flow.sendCode()
        await flow.settled()
    }

    func atQuestionnaire(_ flow: StorefrontFlow) async {
        await atCode(flow)
        flow.setCode("042137")
        flow.confirmCode()
        await flow.settled()
    }

    func atDetails(_ flow: StorefrontFlow) async {
        await atQuestionnaire(flow)
        flow.collectAnswers(exampleAnswers)
        flow.questionnaireCompleted()
    }

    func atAddress(_ flow: StorefrontFlow) async {
        await atDetails(flow)
        flow.setProfile("insurance_company", " Example Insurance ")
        flow.continueDetails()
    }

    func atReview(_ flow: StorefrontFlow) async {
        await atAddress(flow)
        let entries = [
            (firstNameField, "Example"),
            (lastNameField, "Patient"),
            (streetField, "street-placeholder"),
            (houseNumberField, "1"),
            (zipCodeField, "00000"),
            (cityField, "city-placeholder"),
            (countryField, "de"),
        ]
        for (field, value) in entries {
            flow.setAddress(field, value)
        }
        flow.setPharmacyEmail(" pharmacy@example.org ")
        flow.continueAddress()
    }

    func atPayment(_ flow: StorefrontFlow) async {
        await atReview(flow)
        flow.toggleAcknowledgment("acknowledgment-text-0001")
        flow.pay()
        await flow.settled()
        await settleReads()
    }
}

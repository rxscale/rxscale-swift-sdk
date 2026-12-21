import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// How often the status is read in each state; tests shorten them.
struct StatusTimings: Equatable, Sendable {
    /// While the payment is awaited: the patient comes back from paying any moment.
    var awaitingPayment: Duration = .seconds(4)

    /// Paid, on the way to a doctor: seconds to minutes.
    var awaitingReview: Duration = .seconds(15)

    /// With a doctor, needing a person, or a state this SDK version does not know: hours.
    var later: Duration = .seconds(60)

    var maxBackoff: Duration = .seconds(60)

    /// When the next read of a request in `status` follows; `nil` for a request that is finished,
    /// which is read again only when the app returns to the foreground.
    func interval(for status: StorefrontStatus) -> Duration? {
        switch status {
        case .awaitingPayment:
            return awaitingPayment
        case .awaitingReview:
            return awaitingReview
        case .inReview, .needsAttention, .unknown:
            return later
        case .paymentFailed, .signed, .declined, .refunded:
            return nil
        }
    }
}

/// One outcome of the status reads.
enum StatusPoll: Sendable {
    /// A read that worked.
    case read(StorefrontRequestStatus)

    /// A read that failed for a while (the connection, the server); the reads go on.
    case failed(RxError)

    /// A read that failed for good (the tracking token is unknown, say); the reads end.
    case ended(RxError)
}

/// More doublings than this pass the most any wait can be.
private let maxDoublings = 10

/// The status reads of one request, only while the app is in the `foreground`: at once, and then
/// after each state's interval (`StatusTimings.interval(for:)`). Nothing is read in the background;
/// back in the foreground the status is read at once, also that of a finished request. After a
/// failed read the next one waits the state's interval, but at least 4 seconds, twice as long after
/// each further failure in a row, at most 60 seconds; a read that works ends that. Only a failure
/// that passes (`RxError.isPassingRead`) is tried again: a status read's one input is the tracking
/// token, which the API answers with a `404` when it is wrong. Anything else ends the reads, and
/// the task's cancellation is thrown.
///
/// The waits are counted on `clock`, which in the app goes on while the device sleeps.
func pollStatus(
    read: @Sendable () async throws -> StorefrontRequestStatus,
    foreground: StorefrontForeground,
    clock: StorefrontClock,
    timings: StatusTimings,
    emit: @Sendable (StatusPoll) async -> Void
) async throws {
    var interval: Duration? = timings.awaitingPayment
    var failures = 0
    while true {
        try await foreground.wait(until: true)
        let wait: Duration?
        do {
            let status = try await read()
            await emit(.read(status))
            failures = 0
            interval = timings.interval(for: status.status)
            wait = interval
        } catch let error as RxError {
            guard error.isPassingRead else {
                await emit(.ended(error))
                return
            }
            await emit(.failed(error))
            failures += 1
            let backoff = timings.awaitingPayment * (1 << Swift.min(failures - 1, maxDoublings))
            wait = Swift.min(timings.maxBackoff, Swift.max(interval ?? timings.awaitingPayment, backoff))
        }
        if let wait = wait {
            // The next read after the wait; leaving the foreground ends the wait, and the return
            // reads at once.
            _ = try await backgroundedBefore(wait, clock: clock, foreground: foreground)
        } else {
            // Finished: read again when the app comes back to the foreground.
            try await foreground.wait(until: false)
        }
    }
}

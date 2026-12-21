import Foundation
import RxScaleCore

private let joinOpensBeforeStartSeconds: Int64 = 600
private let joinClosesAfterEndSeconds: Int64 = 3600
private let outsideJoinWindow = "Appointment is outside the join window"

/// Whether `now` is inside the join window of `appointment`: from 10 minutes before its start until
/// 60 minutes after its end, both included, the window the server applies. Use it to enable a join
/// button or show a countdown.
///
/// It checks the time only, not the appointment's status: inside the window it is `true` also for
/// an appointment that was cancelled (`rebook` cancels the old one), and
/// `SchedulingClient.join(appointmentUid:)` then fails with `RxError.notFound`.
public func canJoin(_ appointment: Appointment, now: Date = Date()) -> Bool {
    let start = epochSeconds(appointment.start)
    let end: Int64
    if let appointmentEnd = appointment.end {
        end = epochSeconds(appointmentEnd)
    } else {
        end = start + Int64(appointment.estimatedDurationMinutes ?? 0) * 60
    }
    let at = epochSeconds(now)
    return at >= start - joinOpensBeforeStartSeconds && at <= end + joinClosesAfterEndSeconds
}

extension RxError {
    /// `true` when `SchedulingClient.join(appointmentUid:)` failed because the appointment is
    /// outside its join window.
    public var isOutsideJoinWindow: Bool {
        if case .validation(_, let messages) = self {
            return messages.contains(outsideJoinWindow)
        }
        return false
    }
}

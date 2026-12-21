import Foundation

/// Every failure of an SDK request.
public enum RxError: Error {
    /// The request did not reach the server or the connection broke. The error's description names
    /// the method and the route of the request with placeholders for its values, such as
    /// `POST /v1/scheduling/appointments/{uid}/join`, never the values or the query string. The
    /// SDK's `underlying` is a `URLError` with the failure's code whose `failingURL` holds that
    /// route, not the values or the query either.
    case network(underlying: Error)

    /// The server did not answer in time.
    case timeout

    /// Too many requests; try again after `retryAfter` seconds when the server named it.
    case rateLimited(retryAfter: TimeInterval?)

    /// The resource does not exist, or the token does not grant access to it.
    case notFound

    /// The request was refused as invalid: `fields` maps a field (nested fields joined with dots)
    /// to its messages, `messages` holds messages that belong to no field.
    case validation(fields: [String: [String]], messages: [String])

    /// The request conflicts with the current state, for example a time slot already taken.
    case conflict(message: String)

    /// Payment is required before this request can succeed.
    case paymentRequired

    /// The server failed with `status`.
    case server(status: Int)

    /// The token was refused; `code` is the server's reason when it named one.
    case unauthorized(code: String?)

    /// The feature `feature` cannot be used: it is not enabled for the organisation, or it is not
    /// available on this device or in this app.
    case featureUnavailable(feature: String)

    /// The request needs a token and your token provider, for example
    /// `RxScaleConfiguration.bookingTokenProvider`, did not give a usable one: it threw an error,
    /// which is `underlying` as thrown, or it returned a token that an HTTP header cannot carry (a
    /// line break or another control or non-ASCII character). The request was not sent with that
    /// token, and this error never contains a token your provider returned.
    case tokenProvider(underlying: Error)
}

extension RxError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .network(let underlying):
            if let request = (underlying as NSError).userInfo[RxError.failedRequestKey] as? String {
                return "The network request failed: \(request)"
            }
            return "The network request failed"
        case .timeout:
            return "The request timed out"
        case .rateLimited:
            return "Too many requests"
        case .notFound:
            return "Not found"
        case .validation:
            return "The request is invalid"
        case .conflict(let message):
            return message
        case .paymentRequired:
            return "Payment required"
        case .server(let status):
            return "The server failed with status \(status)"
        case .unauthorized:
            return "Unauthorized"
        case .featureUnavailable(let feature):
            return "Feature not available: \(feature)"
        case .tokenProvider:
            return "The token provider failed"
        }
    }
}

extension RxError {
    /// The key under which the `underlying` error of `network` that the SDK builds holds the method
    /// and the route template of the failed request, e.g. `POST /v1/scheduling/holds/{uid}/confirm`.
    static let failedRequestKey = "RxScaleFailedRequest"

    /// The case name, as log events and the conformance fixtures write it.
    var caseName: String {
        switch self {
        case .network: return "network"
        case .timeout: return "timeout"
        case .rateLimited: return "rateLimited"
        case .notFound: return "notFound"
        case .validation: return "validation"
        case .conflict: return "conflict"
        case .paymentRequired: return "paymentRequired"
        case .server: return "server"
        case .unauthorized: return "unauthorized"
        case .featureUnavailable: return "featureUnavailable"
        case .tokenProvider: return "tokenProvider"
        }
    }
}

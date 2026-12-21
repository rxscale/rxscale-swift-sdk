import Foundation

extension RxError {
    /// Whether a failed read may work the next time, for reads whose inputs cannot be wrong: no
    /// connection, a timeout, too many requests, the server's own failure, and the API's fixed
    /// `400 {"error": "Bad request"}`, which it answers for some failures of its own. Any other
    /// `validation` does not pass. Nor does an answer the SDK cannot read (`server` with a `2xx`
    /// status): the next read would bring the same.
    @_spi(RxScaleInternal)
    public var isPassingRead: Bool {
        switch self {
        case .network, .timeout, .rateLimited:
            return true
        case .server(let status):
            return !(200...299).contains(status)
        case .validation(let fields, let messages):
            return fields.isEmpty && messages == ["Bad request"]
        case .notFound, .conflict, .paymentRequired, .unauthorized, .featureUnavailable, .tokenProvider:
            return false
        }
    }
}

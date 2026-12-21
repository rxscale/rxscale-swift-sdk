import Foundation

/// The RxScale API the SDK talks to.
public struct RxEnvironment: Equatable, Sendable {
    /// Base URL of the API, without a trailing slash.
    public let baseURL: URL

    private init(baseURL: URL) {
        self.baseURL = baseURL
    }

    /// The RxScale production API.
    public static let production = RxEnvironment(baseURL: URL(string: "https://api.rxscale.com")!)

    /// An environment at `url`, an `http` or `https` URL. A trailing slash is removed.
    @_spi(RxScaleInternal)
    public static func custom(_ url: URL) -> RxEnvironment {
        let scheme = url.scheme?.lowercased()
        precondition(scheme == "http" || scheme == "https", "RxEnvironment.custom needs an http or https URL")
        var text = url.absoluteString
        while text.hasSuffix("/") {
            text.removeLast()
        }
        guard let trimmed = URL(string: text) else {
            preconditionFailure("RxEnvironment.custom needs an http or https URL")
        }
        return RxEnvironment(baseURL: trimmed)
    }
}

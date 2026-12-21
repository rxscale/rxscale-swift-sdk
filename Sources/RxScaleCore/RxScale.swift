import Foundation

/// The entry point of the SDK. Create one instance per signed-in patient and drop it when the
/// patient signs out: the tokens and sessions it fetched for that patient live in the instance, so
/// the next patient on the device must not use it. The SDK has no sign-out call.
///
/// Feature modules add their clients to it, for example `rx.scheduling`.
public final class RxScale: @unchecked Sendable {
    /// The version of the SDK, e.g. `0.1.0`.
    public static let sdkVersion = "0.1.0"

    static let bookingTokenHeader = "X-RxScale-Booking-Token"

    public let configuration: RxScaleConfiguration

    @_spi(RxScaleInternal)
    public let http: RxHttpClient

    /// The booking token of `RxScaleConfiguration.bookingTokenProvider`; `nil` without one.
    @_spi(RxScaleInternal)
    public let bookingAuth: RxAuth?

    /// Completes the join tokens of every module into a `JoinPayload`.
    @_spi(RxScaleInternal)
    public let joinPayloads: RxJoinPayloads

    private let lock = NSRecursiveLock()
    private var clients: [ObjectIdentifier: Any] = [:]

    public convenience init(configuration: RxScaleConfiguration) {
        self.init(
            configuration: configuration,
            clientInfo: BundleClientInfo(bundle: .main),
            sessionConfiguration: RxHttpClient.defaultConfiguration()
        )
    }

    /// For tests of the SDK's other packages only: an instance whose requests are loaded by
    /// `protocolClasses` (a stub `URLProtocol` instead of a server), and whose retries wait with
    /// `sleep`. Everything else of the session is the SDK's own: ephemeral, no cache, no cookies.
    @_spi(RxScaleInternal)
    public convenience init(
        configuration: RxScaleConfiguration,
        protocolClasses: [AnyClass],
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) {
        let session = RxHttpClient.defaultConfiguration()
        session.protocolClasses = protocolClasses
        self.init(
            configuration: configuration,
            clientInfo: BundleClientInfo(bundle: .main),
            sessionConfiguration: session,
            sleep: sleep
        )
    }

    /// `sleep` is the wait before a retry; tests pass one that does not wait.
    init(
        configuration: RxScaleConfiguration,
        clientInfo: RxClientInfo,
        sessionConfiguration: URLSessionConfiguration,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = RxHttpClient.backoffSleep
    ) {
        self.configuration = configuration
        let http = RxHttpClient(
            baseURL: configuration.environment.baseURL,
            configuration: sessionConfiguration,
            sdkVersion: RxScale.sdkVersion,
            clientInfo: clientInfo,
            logger: configuration.logger,
            sleep: sleep
        )
        self.http = http
        self.joinPayloads = RxJoinPayloads(http: http, logger: configuration.logger)
        if let provider = configuration.bookingTokenProvider {
            self.bookingAuth = .token(
                headerName: RxScale.bookingTokenHeader,
                scheme: nil,
                tokens: RxTokenCache(provider: provider)
            )
        } else {
            self.bookingAuth = nil
        }
    }

    /// The one client of `type` for this instance, created by `create` on first use.
    @_spi(RxScaleInternal)
    public func client<Client>(_ type: Client.Type, create: (RxScale) -> Client) -> Client {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(type)
        if let existing = clients[key] as? Client {
            return existing
        }
        let created = create(self)
        clients[key] = created
        return created
    }
}

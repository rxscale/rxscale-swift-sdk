import Foundation

/// Everything `RxScale` needs. Only `environment` has to be set for a start; each feature names
/// the provider it needs.
public struct RxScaleConfiguration {
    /// The API the SDK talks to.
    public var environment: RxEnvironment

    /// Returns a booking token for the signed-in patient. Your backend signs it; the SDK never
    /// holds a signing secret. The SDK caches the token in memory and asks again shortly before
    /// it expires. When it throws, the SDK call that needed the token fails with
    /// `RxError.tokenProvider(underlying:)`.
    public var bookingTokenProvider: (@Sendable () async throws -> String)?

    /// Returns a chat invite token for the given conversation uid.
    public var chatTokenProvider: (@Sendable (_ conversationUid: String) async throws -> String)?

    /// The storefront the patient orders from.
    public var storefront: RxStorefrontAddress?

    /// Colours, logo and font of the SDK's screens.
    public var theme: RxTheme

    /// Receives the SDK's events. Events carry names and status codes only, never request or
    /// response bodies, tokens, names or answers.
    public var logger: RxLogger?

    public init(
        environment: RxEnvironment = .production,
        bookingTokenProvider: (@Sendable () async throws -> String)? = nil,
        chatTokenProvider: (@Sendable (_ conversationUid: String) async throws -> String)? = nil,
        storefront: RxStorefrontAddress? = nil,
        theme: RxTheme = RxTheme(),
        logger: RxLogger? = nil
    ) {
        self.environment = environment
        self.bookingTokenProvider = bookingTokenProvider
        self.chatTokenProvider = chatTokenProvider
        self.storefront = storefront
        self.theme = theme
        self.logger = logger
    }
}

/// A storefront: its `slug` and the `publishableKey` shown for it in the RxScale admin. The
/// publishable key identifies the storefront and may be shipped in an app.
public struct RxStorefrontAddress: Equatable, Sendable {
    public var slug: String
    public var publishableKey: String

    public init(slug: String, publishableKey: String) {
        self.slug = slug
        self.publishableKey = publishableKey
    }
}

import Foundation
@_spi(RxScaleInternal) import RxScaleCore
@_spi(RxScaleInternal) import RxScaleQuestionnaire

extension RxScale {
    /// The storefront client of this `RxScale`: one instance per `RxScale`.
    public var storefront: StorefrontClient {
        client(StorefrontClient.self) { rx in
            StorefrontClient(
                http: rx.http,
                address: rx.configuration.storefront,
                tokens: KeychainTrackingTokenStore.device(logger: rx.configuration.logger)
            )
        }
    }
}

/// Requests for a doctor's review through the storefront of `RxScaleConfiguration.storefront`: what
/// it offers, the patient's email code, the request with its payment, and the request's status. The
/// calls need no token of yours: the storefront's publishable key names the storefront, the code
/// proves the patient's email address, and the tracking token reads the request.
///
/// Every call throws an `RxError` when it fails, and `CancellationError` when the calling task is
/// cancelled. Without a storefront in the configuration, every call fails with
/// `RxError.featureUnavailable(feature:)` (`storefront`) before any request. A slug that cannot be
/// sent as one URL path segment, or a publishable key with a character outside visible ASCII, names
/// no storefront: `RxError.notFound` without a request, as the API answers an unknown slug or a
/// wrong key.
///
/// Too many calls from one device in a short time are `RxError.rateLimited(retryAfter:)`; wait a
/// minute.
///
/// The SDK keeps the tracking token of the newest request per storefront, with its payment page
/// while it may await payment, in the Keychain of this device, so that the patient finds the
/// request again after the app restarts (`savedTrackingToken()`). Call `forgetTrackingToken()` when
/// the patient signs out. Nothing else the patient enters is kept beyond the call.
public final class StorefrontClient: Sendable {
    /// The feature `RxError.featureUnavailable(feature:)` names without a storefront in the
    /// configuration.
    static let feature = "storefront"
    static let keyHeader = "X-Storefront-Key"

    private let http: RxHttpClient
    private let address: RxStorefrontAddress?
    private let tokens: TrackingTokenStore

    init(http: RxHttpClient, address: RxStorefrontAddress?, tokens: TrackingTokenStore) {
        self.http = http
        self.address = address
        self.tokens = tokens
    }

    /// What the storefront offers: its name, the review fee, the questionnaire, the texts to confirm
    /// and the further details it asks for.
    ///
    /// A storefront that cannot take payments at the moment fails with `RxError.validation` whose one
    /// message is `This storefront cannot take payments right now`. A questionnaire without a model
    /// is `RxError.server(status:)` with the answer's status.
    public func configurator() async throws -> StorefrontConfigurator {
        let storefront = try requestableStorefront()
        let response = try await http.send(apiRequest(storefront, "GET", "/v1/storefront/{slug}/configurator"))
        guard let configurator = try response.decode(ConfiguratorWire.self).model() else {
            throw RxError.server(status: response.status)
        }
        return configurator
    }

    /// Sends the patient a 6-digit code to `email`. The code is valid for 15 minutes; asking for a
    /// new one voids the earlier code. The API answers the same whether or not it sent a code, so
    /// that nobody learns which addresses it knows or how many codes it sent: if no code arrives,
    /// the patient checks the address and asks again a minute later.
    ///
    /// An address the API cannot read as one is `RxError.validation`. The call is not repeated after
    /// a failure, because each call sends an email.
    public func requestCode(email: String) async throws {
        let storefront = try requestableStorefront()
        let body = jsonBody(["email": email, "method": "code"])
        _ = try await http.send(apiRequest(storefront, "POST", "/v1/storefront/{slug}/verifications", body: body))
    }

    /// Confirms the patient's `email` address with the `code` from the email, exactly as the patient
    /// typed it (leading zeros count), and returns the verification token for
    /// `submitRequest(_:)`.
    ///
    /// A wrong, expired or already used code is `RxError.validation` with the one message
    /// `Invalid or expired code`; after 5 wrong codes even the right one is refused, and the patient
    /// asks for a new code.
    public func confirm(email: String, code: String) async throws -> String {
        let storefront = try requestableStorefront()
        let body = jsonBody(["email": email, "code": code])
        let response = try await http.send(apiRequest(storefront, "POST", "/v1/storefront/{slug}/verifications/confirm", body: body))
        let confirmed = try response.decode(ConfirmedWire.self)
        return try requiredValue(confirmed.verificationToken, status: response.status)
    }

    /// Submits `request` and returns where the patient pays and the request's tracking token. The
    /// tracking token is kept before this returns (`savedTrackingToken()`), in place of the one kept
    /// before, also when the calling task is cancelled once the request exists. When it cannot be
    /// kept, the one kept before is forgotten all the same, so that it is never taken for this
    /// request. The request reaches a doctor once it is paid. An answer whose payment page is no URL
    /// is `RxError.server`; the request's tracking token is kept all the same, so its status can be
    /// shown.
    ///
    /// The SDK keeps the payment page only for its own screen, `RxStorefrontView`: without the
    /// screen, keep `checkoutURL` yourself if you want to offer the page again.
    ///
    /// The API refuses a request it cannot take with `RxError.validation`: a field it names, with
    /// nested fields joined by dots (`delivery_address.country`), or messages that belong to no field
    /// (a patient under 18, the patient's own address as the pharmacy's, a text not confirmed).
    /// Medicine quantities over the storefront's limit name the limit and every line:
    /// `cart_quantity`, `max_grams` and `lines.<index>.quantity`. A verification token that expired
    /// (an hour after the code was asked for), was used for a request before, or belongs to another
    /// storefront is `RxError.notFound`: confirm the address again. The call is not repeated after a
    /// failure, because each request opens a payment.
    public func submitRequest(_ request: StorefrontRequest) async throws -> SubmittedRequest {
        let storefront = try requestableStorefront()
        let response = try await http.send(apiRequest(storefront, "POST", "/v1/storefront/{slug}/requests", body: request.body()))
        let created = try response.decode(CreatedWire.self)
        let checkout = try requiredValue(created.checkoutURL, status: response.status)
        let trackingToken = try requiredValue(created.trackingToken, status: response.status)
        // The request exists now. It is kept before this returns, with no suspension point in
        // between, so a caller cancelled meanwhile cannot skip it.
        guard let checkoutURL = URL(string: checkout) else {
            // Its payment page cannot be opened, but its status can be shown.
            tokens.write(slug: storefront.slug, KeptRequest(trackingToken: trackingToken, checkoutURL: nil))
            throw RxError.server(status: response.status)
        }
        tokens.write(slug: storefront.slug, KeptRequest(trackingToken: trackingToken, checkoutURL: checkoutURL))
        return SubmittedRequest(checkoutURL: checkoutURL, trackingToken: trackingToken)
    }

    /// The status of the request `trackingToken` names. A state this SDK version does not know is
    /// `StorefrontStatus.unknown`. An unknown, expired or withdrawn tracking token is
    /// `RxError.notFound`, and so is one that cannot be sent as one URL path segment.
    public func status(trackingToken: String) async throws -> StorefrontRequestStatus {
        let storefront = try requestableStorefront()
        try checkTrackingToken(trackingToken)
        let path = "/v1/storefront/{slug}/requests/{tracking_token}"
        let response = try await http.send(apiRequest(storefront, "GET", path, arguments: ["tracking_token": trackingToken]))
        // A submission time no calendar can hold is an answer the SDK cannot read.
        guard let status = try response.decode(StatusWire.self).model() else {
            throw RxError.server(status: response.status)
        }
        return status
    }

    /// Sends the prescription of the request `trackingToken` names to the pharmacy at `email`
    /// instead, while `StorefrontDestination.canChange` allows it, and returns where it goes now. It
    /// takes the tracking token because the API requires it: the token authorises the change, as it
    /// authorises `status(trackingToken:)`. Pass the kept one (`savedTrackingToken()`) or the one
    /// `submitRequest(_:)` returned. When a prescription was sent already, the new pharmacy gets it
    /// by email and the earlier pharmacy's download link stops working.
    ///
    /// The API refuses an address it cannot use, or the patient's own, with `RxError.validation`
    /// naming `destination_pharmacy_email`, and a change after the pharmacy's download link has
    /// expired with `RxError.validation` and a message. The call is not repeated after a failure.
    public func setDestinationPharmacyEmail(trackingToken: String, email: String) async throws -> StorefrontDestination {
        let storefront = try requestableStorefront()
        try checkTrackingToken(trackingToken)
        let path = "/v1/storefront/{slug}/requests/{tracking_token}/destination-pharmacy-email"
        let body = jsonBody(["destination_pharmacy_email": email])
        let response = try await http.send(apiRequest(storefront, "PATCH", path, arguments: ["tracking_token": trackingToken], body: body))
        return try response.decode(DestinationWire.self).model()
    }

    /// The tracking token of the newest request submitted on this device for this storefront, or
    /// `nil`. It stays until `forgetTrackingToken()` or a new request. The app's first start after
    /// it was installed again finds none.
    public func savedTrackingToken() async throws -> String? {
        try await keptRequest()?.trackingToken
    }

    /// Forgets the kept tracking token of this storefront, and its payment page, for example when the
    /// patient signs out.
    public func forgetTrackingToken() async throws {
        let slug = try storageSlug()
        tokens.remove(slug: slug)
    }

    /// The newest request kept for this storefront: its tracking token and, while kept, its payment
    /// page.
    func keptRequest() async throws -> KeptRequest? {
        let slug = try storageSlug()
        return tokens.read(slug: slug)
    }

    /// Forgets the kept payment page of this storefront and keeps its tracking token.
    func dropCheckoutURL() async throws {
        let slug = try storageSlug()
        tokens.dropCheckout(slug: slug)
    }

    private func storageSlug() throws -> String {
        guard let storefront = address else {
            throw RxError.featureUnavailable(feature: Self.feature)
        }
        return storefront.slug
    }

    /// The configured storefront, if a request can name it.
    private func requestableStorefront() throws -> RxStorefrontAddress {
        guard let storefront = address else {
            throw RxError.featureUnavailable(feature: Self.feature)
        }
        guard isPathSegment(storefront.slug), isVisibleASCII(storefront.publishableKey) else {
            throw RxError.notFound
        }
        return storefront
    }

    private func checkTrackingToken(_ trackingToken: String) throws {
        guard isPathSegment(trackingToken), isVisibleASCII(trackingToken) else {
            throw RxError.notFound
        }
    }

    /// A request to the storefront: its slug as the template's `{slug}`, and its publishable key.
    private func apiRequest(
        _ storefront: RxStorefrontAddress,
        _ method: String,
        _ path: String,
        arguments: [String: String] = [:],
        body: Data? = nil
    ) -> RxRequest {
        var pathArguments = arguments
        pathArguments["slug"] = storefront.slug
        return RxRequest(
            method: method,
            path: path,
            pathArguments: pathArguments,
            headers: [Self.keyHeader: storefront.publishableKey],
            body: body.map { RxRequestBody(data: $0, contentType: "application/json") }
        )
    }
}

/// Every character is visible ASCII, `!` to `~`, and there is at least one.
func isVisibleASCII(_ value: String) -> Bool {
    !value.isEmpty && value.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
}

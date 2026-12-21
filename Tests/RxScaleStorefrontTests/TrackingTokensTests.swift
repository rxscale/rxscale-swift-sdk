import Foundation
import Security
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleStorefront

private let kept = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)

private let exampleRequest = StorefrontRequest(
    verificationToken: verificationToken0001,
    questionnaireAnswers: ["height_cm": .number(172)],
    pharmacyEmail: "pharmacy@example.org",
    deliveryAddress: StorefrontAddress(
        firstName: "Example",
        lastName: "Patient",
        street: "street-placeholder",
        houseNumber: "1",
        zipCode: "00000",
        city: "city-placeholder",
        country: "DE"
    )
)

/// The kept request's rules over Keychain items in memory, which stand for the device's Keychain:
/// it outlives the app's process, and the app's deletion too. The device's Keychain itself is
/// tested on the iOS Simulator (`SystemKeychainTests`).
final class TrackingTokensTests: XCTestCase {
    private let keychain = MemoryKeychain()
    private let marker = MemoryInstallMarker()
    private let events = Recorded<RxLogEvent>()

    private func store() -> KeychainTrackingTokenStore {
        let events = self.events
        return KeychainTrackingTokenStore(items: keychain, marker: marker, logger: RxLogger { events.append($0) })
    }

    private var eventNames: [String] {
        events.values.map { "\($0.name) \($0.level.rawValue) \($0.attributes)" }
    }

    /// A read the Keychain could not do now, logged by its status only: before the first unlock.
    private let unavailable = "storefront_tracking_token_unavailable warning [\"error\": \"-25308\"]"

    func testARequestOneStoreWroteIsReadByTheNextOneAfterARelaunch() {
        store().write(slug: exampleSlug, kept)
        // A new process: new objects over the same Keychain.
        XCTAssertEqual(store().read(slug: exampleSlug), kept)
    }

    func testEachStorefrontKeepsItsOwnRequestUnderItsOwnItems() {
        let store = self.store()
        store.write(slug: exampleSlug, kept)
        store.write(slug: "other-shop", KeptRequest(trackingToken: "tracking-token-0002", checkoutURL: nil))
        XCTAssertEqual(store.read(slug: exampleSlug), kept)
        XCTAssertEqual(store.read(slug: "other-shop"), KeptRequest(trackingToken: "tracking-token-0002", checkoutURL: nil))
        XCTAssertEqual(
            Set(keychain.contents.keys),
            ["tracking_token:example-shop", "checkout_url:example-shop", "tracking_token:other-shop"],
            "an item of its own for each kind and storefront"
        )
        store.write(slug: exampleSlug, KeptRequest(trackingToken: "tracking-token-0003", checkoutURL: URL(string: "https://payments.example.com/checkout/0003")))
        XCTAssertEqual(store.read(slug: exampleSlug)?.trackingToken, "tracking-token-0003", "the newest one replaces the one before")
        XCTAssertNil(store.read(slug: "third-shop"))
    }

    func testARequestWithoutAPaymentPageReplacesTheOneBeforeWithItsPage() {
        let store = self.store()
        store.write(slug: exampleSlug, kept)
        store.write(slug: exampleSlug, KeptRequest(trackingToken: "tracking-token-0002", checkoutURL: nil))
        XCTAssertEqual(store.read(slug: exampleSlug), KeptRequest(trackingToken: "tracking-token-0002", checkoutURL: nil))
        XCTAssertNil(keychain["checkout_url:example-shop"])
    }

    func testThePaymentPageIsDroppedAloneAndTheTokenStays() {
        let store = self.store()
        store.write(slug: exampleSlug, kept)
        store.dropCheckout(slug: exampleSlug)
        XCTAssertEqual(store.read(slug: exampleSlug), KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil))
        XCTAssertEqual(self.store().read(slug: exampleSlug), KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil), "also after a relaunch")
    }

    /// The Keychain cannot be read before the device's first unlock since it started, say: nothing
    /// is kept for now, and nothing is lost.
    func testAKeychainThatCannotBeReadNowKeepsEverythingForTheNextRead() {
        store().write(slug: exampleSlug, kept)
        keychain.failingReads = ["tracking_token:example-shop"]
        XCTAssertNil(store().read(slug: exampleSlug))
        XCTAssertNotNil(keychain["tracking_token:example-shop"], "the token stays")
        XCTAssertNotNil(keychain["checkout_url:example-shop"], "the page stays")
        XCTAssertEqual(eventNames, [unavailable], "logged by the Keychain's status")
        keychain.failingReads = []
        XCTAssertEqual(store().read(slug: exampleSlug), kept, "the next read finds the request")
    }

    func testAPageThatCannotBeReadNowIsLeftOutAndKept() {
        store().write(slug: exampleSlug, kept)
        keychain.failingReads = ["checkout_url:example-shop"]
        XCTAssertEqual(store().read(slug: exampleSlug), KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil))
        XCTAssertNotNil(keychain["checkout_url:example-shop"], "the page stays")
        keychain.failingReads = []
        XCTAssertEqual(store().read(slug: exampleSlug), kept)
        XCTAssertEqual(eventNames, [unavailable])
    }

    func testAReadTheKeychainCannotDoNowIsLoggedByItsStatusWithoutAValueOrTheSlug() throws {
        store().write(slug: exampleSlug, kept)
        keychain.failingReads = [trackingTokenAccount(exampleSlug)]
        XCTAssertNil(store().read(slug: exampleSlug))

        XCTAssertEqual(events.values.count, 1)
        let event = try XCTUnwrap(events.values.first)
        XCTAssertEqual(event.name, "storefront_tracking_token_unavailable")
        XCTAssertEqual(event.level, .warning)
        XCTAssertEqual(event.attributes, ["error": "\(errSecInteractionNotAllowed)"])
        let text = ([event.name] + Array(event.attributes.values)).joined(separator: " ")
        for secret in [exampleSlug, trackingToken0001, checkoutPage.absoluteString] {
            XCTAssertFalse(text.contains(secret), "the event holds no \(secret)")
        }
    }

    func testATokenThatHoldsNoTextTheSDKWroteIsDroppedWithItsPageAndLoggedWithoutDetails() {
        store().write(slug: exampleSlug, kept)
        keychain["tracking_token:example-shop"] = Data([0xFF, 0xFE, 0x00, 0xC3])
        XCTAssertNil(store().read(slug: exampleSlug))
        XCTAssertEqual(keychain.contents, [:], "the token and its page are dropped")
        XCTAssertEqual(eventNames, ["storefront_tracking_token_unreadable warning [:]"])

        keychain["tracking_token:example-shop"] = Data()
        XCTAssertNil(store().read(slug: exampleSlug), "an empty token is none the SDK wrote")
        XCTAssertEqual(keychain.contents, [:])
    }

    func testAPageThatHoldsNoTextTheSDKWroteIsDroppedAndTheTokenStays() {
        store().write(slug: exampleSlug, kept)
        keychain["checkout_url:example-shop"] = Data([0xFF, 0xFE])
        XCTAssertEqual(store().read(slug: exampleSlug), KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil))
        XCTAssertNil(keychain["checkout_url:example-shop"])
        XCTAssertNotNil(keychain["tracking_token:example-shop"])
        XCTAssertEqual(eventNames, ["storefront_tracking_token_unreadable warning [:]"])
    }

    func testAPageWithoutItsTokenIsDropped() {
        keychain["checkout_url:example-shop"] = Data(checkoutAddress.utf8)
        XCTAssertNil(store().read(slug: exampleSlug))
        XCTAssertEqual(keychain.contents, [:])
    }

    /// A request that cannot be kept must not leave the one before: after a relaunch the earlier
    /// request would show as the one just paid.
    func testARequestThatCannotBeKeptLeavesNoEarlierOneBehind() {
        for failing in ["tracking_token:example-shop", "checkout_url:example-shop"] {
            keychain.failingWrites = []
            store().write(slug: exampleSlug, KeptRequest(trackingToken: "tracking-token-0000", checkoutURL: checkoutPage))
            events.removeAll()
            keychain.failingWrites = [failing]
            store().write(slug: exampleSlug, kept)
            keychain.failingWrites = []
            XCTAssertNil(store().read(slug: exampleSlug), failing)
            XCTAssertEqual(keychain.contents, [:], failing)
            XCTAssertEqual(eventNames, ["storefront_tracking_token_not_saved warning [:]"], failing)
        }
    }

    func testRemoveForgetsTheRequestOfThatStorefrontOnly() {
        let store = self.store()
        store.write(slug: exampleSlug, kept)
        store.write(slug: "other-shop", kept)
        store.remove(slug: exampleSlug)
        XCTAssertNil(store.read(slug: exampleSlug))
        XCTAssertEqual(store.read(slug: "other-shop"), kept)
    }

    /// The Keychain keeps its items when the app is deleted; the app's defaults go with it. The first
    /// start of a new installation finds the items of the one before, and drops them.
    func testTheFirstStartAfterTheAppWasInstalledAgainDropsWhatTheInstallationBeforeLeft() {
        store().write(slug: exampleSlug, kept)
        store().write(slug: "other-shop", kept)
        let installedAgain = MemoryInstallMarker(isSet: false)
        let first = KeychainTrackingTokenStore(items: keychain, marker: installedAgain, logger: nil)
        XCTAssertNil(first.read(slug: exampleSlug), "the patient before is not shown")
        XCTAssertEqual(keychain.contents, [:], "every storefront's items go")
        XCTAssertTrue(installedAgain.isSet, "the installation is marked")

        first.write(slug: exampleSlug, kept)
        let relaunched = KeychainTrackingTokenStore(items: keychain, marker: installedAgain, logger: nil)
        XCTAssertEqual(relaunched.read(slug: exampleSlug), kept, "this installation's request stays")
    }

    func testAWriteOnTheFirstStartOfAnInstallationIsKept() {
        keychain["tracking_token:old-shop"] = Data("tracking-token-0009".utf8)
        let installedAgain = MemoryInstallMarker(isSet: false)
        KeychainTrackingTokenStore(items: keychain, marker: installedAgain, logger: nil).write(slug: exampleSlug, kept)
        XCTAssertNil(keychain["tracking_token:old-shop"], "the earlier installation's item went first")
        XCTAssertEqual(KeychainTrackingTokenStore(items: keychain, marker: installedAgain, logger: nil).read(slug: exampleSlug), kept)
    }

    /// Before the device's first unlock (an app launched in the background after a restart) the
    /// Keychain cannot be read, and the app's defaults read as empty: the marker looks unset. That is
    /// no new installation: nothing goes, and the next use looks again.
    func testNoInstallationIsDecidedWhileTheKeychainCannotBeRead() {
        store().write(slug: exampleSlug, kept)
        keychain["tracking_token:old-shop"] = Data("tracking-token-0009".utf8)
        let locked = MemoryInstallMarker(isSet: false)
        keychain.failingReads = [trackingTokenAccount(exampleSlug), checkoutURLAccount(exampleSlug)]
        let early = KeychainTrackingTokenStore(items: keychain, marker: locked, logger: nil)
        XCTAssertNil(early.read(slug: exampleSlug), "nothing can be read yet")
        XCTAssertNil(early.read(slug: exampleSlug), "nor at the next use")
        XCTAssertEqual(keychain.contents.count, 3, "nothing goes while the Keychain cannot be read")
        XCTAssertFalse(locked.isSet, "the installation is not marked yet")

        // The device is unlocked: the same store looks again. The marker is still unset, so these
        // items are an earlier installation's after all.
        keychain.failingReads = []
        XCTAssertNil(early.read(slug: exampleSlug))
        XCTAssertEqual(keychain.contents, [:], "the earlier installation's items go now")
        XCTAssertTrue(locked.isSet)
    }

    /// The marker is set again with each request kept, so a marker that the app's defaults did not
    /// keep (set while they could not be written) never takes this installation's request for an
    /// earlier one's.
    func testEachKeptRequestMarksTheInstallation() {
        let marker = MemoryInstallMarker(isSet: false)
        let first = KeychainTrackingTokenStore(items: keychain, marker: marker, logger: nil)
        XCTAssertNil(first.read(slug: exampleSlug))
        XCTAssertTrue(marker.isSet)
        marker.unset()
        first.write(slug: exampleSlug, kept)
        XCTAssertTrue(marker.isSet, "marked with the request")
        XCTAssertEqual(KeychainTrackingTokenStore(items: keychain, marker: marker, logger: nil).read(slug: exampleSlug), kept)
    }

    /// The items belong to the app that wrote them: the service names the app, and no access group
    /// is named, so an extension or another app of the same team that shares a group neither reads
    /// nor deletes them.
    func testTheItemsAreTheAppsOwn() {
        let first = SystemKeychain.appService(bundleIdentifier: "com.example.first")
        let second = SystemKeychain.appService(bundleIdentifier: "com.example.second")
        XCTAssertEqual(first, "com.rxscale.patient.storefront.tracking_tokens.com.example.first")
        XCTAssertEqual(second, "com.rxscale.patient.storefront.tracking_tokens.com.example.second")
        XCTAssertEqual(SystemKeychain.appService(bundleIdentifier: nil), "com.rxscale.patient.storefront.tracking_tokens")
        XCTAssertEqual(SystemKeychain().service, SystemKeychain.appService(bundleIdentifier: Bundle.main.bundleIdentifier))
        for service in [first, second] {
            let keychain = SystemKeychain(service: service)
            for query in [keychain.query(account: nil), keychain.query(account: trackingTokenAccount(exampleSlug))] {
                XCTAssertEqual(query[kSecAttrService as String] as? String, service, "every query, deleting every item too, names this app's service")
                XCTAssertNil(query[kSecAttrAccessGroup as String], "and no access group")
            }
        }
    }

    /// Two writers of one item at once (two `RxScale` instances): both find none to update, one adds
    /// it, and the other's add finds it there. That one updates it after all instead of failing,
    /// which would forget the request.
    func testAWriteThatFindsTheItemAddedMeanwhileReplacesIt() {
        var calls: [String] = []
        var updates = [errSecItemNotFound, errSecSuccess]
        let raced = upsertKeychainItem(
            update: { calls.append("update"); return updates.removeFirst() },
            add: { calls.append("add"); return errSecDuplicateItem }
        )
        XCTAssertTrue(raced)
        XCTAssertEqual(calls, ["update", "add", "update"])

        XCTAssertTrue(upsertKeychainItem(update: { errSecSuccess }, add: { XCTFail("no add"); return errSecSuccess }))
        XCTAssertTrue(upsertKeychainItem(update: { errSecItemNotFound }, add: { errSecSuccess }))
        XCTAssertFalse(upsertKeychainItem(update: { errSecInteractionNotAllowed }, add: { XCTFail("no add"); return errSecSuccess }))
        XCTAssertFalse(upsertKeychainItem(update: { errSecItemNotFound }, add: { errSecInteractionNotAllowed }))
    }

    func testTheItemsAreTheStorefrontsOwnAndTheMarkerIsInTheAppsDefaults() {
        XCTAssertEqual(DefaultsInstallMarker.key, "com.rxscale.patient.storefront.installed")
        XCTAssertEqual(trackingTokenAccount(exampleSlug), "tracking_token:example-shop")
        XCTAssertEqual(checkoutURLAccount(exampleSlug), "checkout_url:example-shop")
    }

    func testTheInstallMarkerIsSetInTheAppsDefaults() {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: DefaultsInstallMarker.key)
        defer { defaults.set(before, forKey: DefaultsInstallMarker.key) }
        defaults.removeObject(forKey: DefaultsInstallMarker.key)
        let marker = DefaultsInstallMarker()
        XCTAssertFalse(marker.isSet)
        marker.set()
        XCTAssertTrue(marker.isSet)
        XCTAssertTrue(defaults.bool(forKey: DefaultsInstallMarker.key))
    }

    func testAKeptRequestsTextFormHoldsNeitherTheTokenNorThePage() {
        let text = String(describing: kept)
        XCTAssertFalse(text.contains(trackingToken0001), text)
        XCTAssertFalse(text.contains("payments.example.com"), text)
        XCTAssertTrue(text.contains("<redacted>"), text)
    }

    /// The request exists once the API answered: a payment page that cannot be read is no reason to
    /// lose its status. The token is kept without a page, and the answer is one the SDK cannot use.
    func testASubmittedRequestWhosePaymentPageCannotBeReadKeepsItsTokenWithoutAPage() async throws {
        // A text this runtime's URL parser refuses (the parser grew more lenient over the OS versions).
        let candidates = ["https://[pay ments/checkout", "http://[::1", "https://payments.example.com:99999999999999999999/checkout"]
        let unreadable = try XCTUnwrap(candidates.first { URL(string: $0) == nil }, "a checkout address no URL can hold")
        let server = StorefrontServer()
        server.start()
        defer { server.stop() }
        let answer = try JSONSerialization.data(withJSONObject: [
            "status": "awaiting_payment",
            "checkout_url": unreadable,
            "tracking_token": trackingToken0001,
        ])
        server.answer(requestsRoute, .json(String(decoding: answer, as: UTF8.self), status: 201))
        let client = stubbedClient(server, tokens: store())
        do {
            _ = try await bounded("the request") { try await client.submitRequest(exampleRequest) }
            XCTFail("an answer without a readable payment page is not a submitted request")
        } catch let error as RxError {
            XCTAssertEqual(errorName(error), "server(201)")
        }
        let found = try await stubbedClient(server, tokens: store()).keptRequest()
        XCTAssertEqual(found, KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil), "the token is kept, without a page")
        XCTAssertNil(keychain[checkoutURLAccount(exampleSlug)])
    }

    func testTheSubmittedRequestsTokenAndPageAreThereForANewClientAfterARelaunch() async throws {
        let server = StorefrontServer()
        server.start()
        defer { server.stop() }
        server.answer(
            requestsRoute,
            .json(#"{"status":"awaiting_payment","checkout_url":"https://payments.example.com/checkout/0001","tracking_token":"tracking-token-0001"}"#, status: 201)
        )
        let client = stubbedClient(server, tokens: store())
        let submitted = try await bounded("the request") { try await client.submitRequest(exampleRequest) }
        XCTAssertEqual(submitted, SubmittedRequest(checkoutURL: checkoutPage, trackingToken: trackingToken0001))

        // A new process: a new client over a new store over the same Keychain.
        let relaunched = stubbedClient(server, tokens: store())
        let found = try await relaunched.keptRequest()
        XCTAssertEqual(found, kept)
        let token = try await relaunched.savedTrackingToken()
        XCTAssertEqual(token, trackingToken0001)
        try await relaunched.dropCheckoutURL()
        let withoutPage = try await stubbedClient(server, tokens: store()).keptRequest()
        XCTAssertEqual(withoutPage, KeptRequest(trackingToken: trackingToken0001, checkoutURL: nil))
        try await relaunched.forgetTrackingToken()
        let forgotten = try await stubbedClient(server, tokens: store()).keptRequest()
        XCTAssertNil(forgotten, "forgetting forgets the token and the page")
        XCTAssertEqual(keychain.contents, [:])
    }
}

#if os(iOS)
import Foundation
import Security
import XCTest
@_spi(RxScaleInternal) import RxScaleCore
@testable import RxScaleStorefront

/// The device's Keychain, on the iOS Simulator: each test uses a service of its own, never the
/// storefront's, and deletes it afterwards.
final class SystemKeychainTests: XCTestCase {
    private var service = ""

    override func setUpWithError() throws {
        service = "com.rxscale.patient.storefront.tests." + UUID().uuidString.lowercased()
        try requireKeychain()
    }

    override func tearDown() {
        SystemKeychain(service: service).deleteAll()
        super.tearDown()
    }

    /// A test process without the entitlement to the Keychain cannot test it: that is the test
    /// host's setup, not the SDK's behaviour, and it is said so. Any other refusal fails.
    private func requireKeychain() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "access-check",
            kSecValueData as String: Data("access-check".utf8),
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecMissingEntitlement {
            throw XCTSkip("this test process has no access to the Keychain (errSecMissingEntitlement)")
        }
        XCTAssertEqual(status, errSecSuccess, "the Keychain takes an item")
        SystemKeychain(service: service).delete(account: "access-check")
    }

    func testAnItemIsWrittenReadReplacedAndDeleted() {
        let keychain = SystemKeychain(service: service)
        XCTAssertEqual(keychain.read(account: "tracking_token:example-shop"), .missing)
        XCTAssertTrue(keychain.write(account: "tracking_token:example-shop", data: Data("tracking-token-0001".utf8)))
        XCTAssertEqual(keychain.read(account: "tracking_token:example-shop"), .found(Data("tracking-token-0001".utf8)))
        XCTAssertTrue(keychain.write(account: "tracking_token:example-shop", data: Data("tracking-token-0002".utf8)))
        XCTAssertEqual(keychain.read(account: "tracking_token:example-shop"), .found(Data("tracking-token-0002".utf8)), "replaced")
        keychain.delete(account: "tracking_token:example-shop")
        XCTAssertEqual(keychain.read(account: "tracking_token:example-shop"), .missing)
    }

    /// The items stay on this device and are readable after its first unlock: they never move to
    /// another device in a backup.
    func testAnItemStaysOnThisDeviceAndIsReadableAfterTheFirstUnlock() throws {
        let keychain = SystemKeychain(service: service)
        XCTAssertTrue(keychain.write(account: "tracking_token:example-shop", data: Data("tracking-token-0001".utf8)))
        XCTAssertTrue(keychain.write(account: "tracking_token:example-shop", data: Data("tracking-token-0002".utf8)), "also when replaced")
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "tracking_token:example-shop",
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &result), errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    func testANewStoreOverTheKeychainReadsWhatTheLastOneWrote() {
        let request = KeptRequest(trackingToken: trackingToken0001, checkoutURL: checkoutPage)
        let marker = MemoryInstallMarker()
        KeychainTrackingTokenStore(items: SystemKeychain(service: service), marker: marker, logger: nil).write(slug: exampleSlug, request)
        let relaunched = KeychainTrackingTokenStore(items: SystemKeychain(service: service), marker: marker, logger: nil)
        XCTAssertEqual(relaunched.read(slug: exampleSlug), request)
        relaunched.remove(slug: exampleSlug)
        XCTAssertNil(KeychainTrackingTokenStore(items: SystemKeychain(service: service), marker: marker, logger: nil).read(slug: exampleSlug))
    }

    func testDeletingEveryItemOfTheServiceLeavesOtherServicesAlone() {
        let other = SystemKeychain(service: service + ".other")
        defer { other.deleteAll() }
        let keychain = SystemKeychain(service: service)
        XCTAssertTrue(keychain.write(account: "tracking_token:example-shop", data: Data("tracking-token-0001".utf8)))
        XCTAssertTrue(keychain.write(account: "checkout_url:example-shop", data: Data(checkoutAddress.utf8)))
        XCTAssertTrue(other.write(account: "tracking_token:example-shop", data: Data("tracking-token-0002".utf8)))
        keychain.deleteAll()
        XCTAssertEqual(keychain.read(account: "tracking_token:example-shop"), .missing)
        XCTAssertEqual(keychain.read(account: "checkout_url:example-shop"), .missing)
        XCTAssertEqual(other.read(account: "tracking_token:example-shop"), .found(Data("tracking-token-0002".utf8)))
    }
}
#endif

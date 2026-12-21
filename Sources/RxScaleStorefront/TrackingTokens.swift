import Foundation
import Security
import RxScaleCore

/// The request a storefront keeps for the patient: its tracking token and, while it may still await
/// payment, the payment page that the request's answer named. Its text forms leave out both.
struct KeptRequest: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var trackingToken: String
    var checkoutURL: URL?

    var description: String {
        "KeptRequest(trackingToken: \(redacted), checkoutURL: \(checkoutURL == nil ? "nil" : redacted))"
    }

    var debugDescription: String {
        description
    }

    var customMirror: Mirror {
        Mirror(self, children: ["trackingToken": redacted, "checkoutURL": checkoutURL == nil ? "nil" : redacted], displayStyle: .struct)
    }
}

/// Keeps one request per storefront, by its slug.
protocol TrackingTokenStore: AnyObject, Sendable {
    func read(slug: String) -> KeptRequest?

    /// Replaces the storefront's kept request; when it cannot be kept, none is.
    func write(slug: String, _ request: KeptRequest)

    /// Forgets the payment page and keeps the tracking token.
    func dropCheckout(slug: String)

    func remove(slug: String)
}

/// What reading one Keychain item gave.
enum KeychainRead: Equatable, Sendable {
    case found(Data)

    /// There is no such item.
    case missing

    /// The Keychain cannot be read now, for example before the device's first unlock
    /// (`errSecInteractionNotAllowed`), with the status it answered.
    case failed(status: OSStatus)
}

/// The SDK's Keychain items: generic passwords of one service, by account. The seam of the store,
/// which tests fill in memory.
protocol KeychainItems: Sendable {
    func read(account: String) -> KeychainRead

    /// Writes `data` under `account`, replacing what was there; whether it was written.
    func write(account: String, data: Data) -> Bool

    func delete(account: String)

    /// Deletes every item of the service.
    func deleteAll()
}

/// The device's Keychain. Items stay on this device: they are readable after its first unlock and
/// never move to another device in a backup. They belong to the app that wrote them: the service
/// names the app, and no access group is named, so an app extension or another app that shares a
/// Keychain access group neither reads nor deletes them.
struct SystemKeychain: KeychainItems {
    static let storefrontService = "com.rxscale.patient.storefront.tracking_tokens"

    /// The service of the app `bundleIdentifier` names; the storefront's own without one.
    static func appService(bundleIdentifier: String?) -> String {
        guard let bundleIdentifier = bundleIdentifier, !bundleIdentifier.isEmpty else {
            return storefrontService
        }
        return storefrontService + "." + bundleIdentifier
    }

    let service: String

    init(service: String = SystemKeychain.appService(bundleIdentifier: Bundle.main.bundleIdentifier)) {
        self.service = service
    }

    /// The query of `account`'s item, or of every item of the service.
    func query(account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account = account {
            query[kSecAttrAccount as String] = account
        }
        return query
    }

    func read(account: String) -> KeychainRead {
        var query = self.query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                return .failed(status: errSecDecode)
            }
            return .found(data)
        case errSecItemNotFound:
            return .missing
        default:
            return .failed(status: status)
        }
    }

    func write(account: String, data: Data) -> Bool {
        let query = self.query(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var item = query
        for (key, value) in attributes {
            item[key] = value
        }
        return upsertKeychainItem(
            update: { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) },
            add: { SecItemAdd(item as CFDictionary, nil) }
        )
    }

    func delete(account: String) {
        _ = SecItemDelete(query(account: account) as CFDictionary)
    }

    func deleteAll() {
        _ = SecItemDelete(query(account: nil) as CFDictionary)
    }
}

/// Replaces an item with `update`, or adds it with `add` when there is none. When another writer
/// added it in between, the add finds it there, and the update replaces it after all.
func upsertKeychainItem(update: () -> OSStatus, add: () -> OSStatus) -> Bool {
    let updated = update()
    if updated == errSecSuccess {
        return true
    }
    guard updated == errSecItemNotFound else {
        return false
    }
    let added = add()
    if added == errSecDuplicateItem {
        return update() == errSecSuccess
    }
    return added == errSecSuccess
}

/// Whether the SDK's storefront items belong to this installation of the app. Keychain items stay
/// when the app is deleted; the app's own defaults go with it.
protocol InstallMarker: Sendable {
    var isSet: Bool { get }
    func set()
}

/// The marker in the app's standard `UserDefaults`.
struct DefaultsInstallMarker: InstallMarker {
    static let key = "com.rxscale.patient.storefront.installed"

    var isSet: Bool {
        UserDefaults.standard.bool(forKey: Self.key)
    }

    func set() {
        UserDefaults.standard.set(true, forKey: Self.key)
    }
}

/// Kept requests in the Keychain: the tracking token and the payment page each under an account of
/// its own, named by its kind and its storefront's slug, so that a value is never read as another
/// kind or as another storefront's.
///
/// - The first use after the app was installed deletes every item an earlier installation left:
///   the Keychain keeps them after the app is deleted, and a new installation, or the next person
///   on the device, must not find them. That is decided only once the Keychain can be read: before
///   the device's first unlock the app's defaults read as empty too, and an installation that kept
///   a request would look new. Each request kept marks the installation again.
/// - A request that cannot be kept removes the one before, so that the earlier request is never
///   shown as this one.
/// - An item that cannot be read now (the device not yet unlocked since it started, say) reads as
///   none and stays, so the next read may work; it is logged with the Keychain's status only. An
///   item that holds no text the SDK wrote is dropped; a token takes its page with it. A page
///   without its token is dropped.
///
/// Failures are logged without values or storefront slugs and never thrown: the request goes on
/// without being kept.
final class KeychainTrackingTokenStore: TrackingTokenStore, @unchecked Sendable {
    private let items: KeychainItems
    private let marker: InstallMarker
    private let logger: RxLogger?
    private let lock = NSLock()
    private var installChecked = false

    init(items: KeychainItems, marker: InstallMarker, logger: RxLogger?) {
        self.items = items
        self.marker = marker
        self.logger = logger
    }

    /// The store of the app's own client: the device's Keychain and the app's defaults.
    static func device(logger: RxLogger?) -> KeychainTrackingTokenStore {
        KeychainTrackingTokenStore(items: SystemKeychain(), marker: DefaultsInstallMarker(), logger: logger)
    }

    func read(slug: String) -> KeptRequest? {
        lock.lock()
        defer { lock.unlock() }
        checkInstallation(slug)
        let token: String
        switch items.read(account: trackingTokenAccount(slug)) {
        case .missing:
            items.delete(account: checkoutURLAccount(slug))
            return nil
        case .failed(let status):
            logUnavailable(status)
            return nil
        case .found(let data):
            guard let text = storedText(data) else {
                deleteBoth(slug)
                log(Self.unreadable)
                return nil
            }
            token = text
        }
        switch items.read(account: checkoutURLAccount(slug)) {
        case .missing:
            return KeptRequest(trackingToken: token, checkoutURL: nil)
        case .failed(let status):
            logUnavailable(status)
            return KeptRequest(trackingToken: token, checkoutURL: nil)
        case .found(let data):
            guard let text = storedText(data), let url = URL(string: text) else {
                items.delete(account: checkoutURLAccount(slug))
                log(Self.unreadable)
                return KeptRequest(trackingToken: token, checkoutURL: nil)
            }
            return KeptRequest(trackingToken: token, checkoutURL: url)
        }
    }

    func write(slug: String, _ request: KeptRequest) {
        lock.lock()
        defer { lock.unlock() }
        checkInstallation(slug)
        var saved = items.write(account: trackingTokenAccount(slug), data: Data(request.trackingToken.utf8))
        if saved {
            if let url = request.checkoutURL {
                saved = items.write(account: checkoutURLAccount(slug), data: Data(url.absoluteString.utf8))
            } else {
                items.delete(account: checkoutURLAccount(slug))
            }
        }
        if saved {
            if !marker.isSet {
                marker.set()
            }
        } else {
            deleteBoth(slug)
            log(Self.notSaved)
        }
    }

    func dropCheckout(slug: String) {
        lock.lock()
        defer { lock.unlock() }
        checkInstallation(slug)
        items.delete(account: checkoutURLAccount(slug))
    }

    func remove(slug: String) {
        lock.lock()
        defer { lock.unlock() }
        checkInstallation(slug)
        deleteBoth(slug)
    }

    /// Once per store, once the Keychain can be read: without the marker, the items are an earlier
    /// installation's. While `slug`'s item cannot be read (before the device's first unlock), the
    /// app's defaults cannot be either, so nothing is decided and the next use looks again.
    private func checkInstallation(_ slug: String) {
        guard !installChecked else {
            return
        }
        if marker.isSet {
            installChecked = true
            return
        }
        if case .failed = items.read(account: trackingTokenAccount(slug)) {
            return
        }
        installChecked = true
        items.deleteAll()
        marker.set()
    }

    private func deleteBoth(_ slug: String) {
        items.delete(account: trackingTokenAccount(slug))
        items.delete(account: checkoutURLAccount(slug))
    }

    /// The text the SDK wrote: UTF-8 and not empty.
    private func storedText(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return nil
        }
        return text
    }

    private func log(_ name: String) {
        logger?.log(RxLogEvent(name: name, level: .warning))
    }

    /// A read the Keychain could not do now: its status only, a number such as `-25308`.
    private func logUnavailable(_ status: OSStatus) {
        logger?.log(RxLogEvent(name: Self.unavailable, level: .warning, attributes: ["error": "\(status)"]))
    }

    static let notSaved = "storefront_tracking_token_not_saved"
    static let unreadable = "storefront_tracking_token_unreadable"
    static let unavailable = "storefront_tracking_token_unavailable"
}

/// The account of `slug`'s tracking token.
func trackingTokenAccount(_ slug: String) -> String {
    "tracking_token:" + slug
}

/// The account of `slug`'s payment page.
func checkoutURLAccount(_ slug: String) -> String {
    "checkout_url:" + slug
}

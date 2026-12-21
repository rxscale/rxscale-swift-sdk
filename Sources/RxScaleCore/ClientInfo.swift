import Foundation

/// What the SDK tells the server about the app and the device.
protocol RxClientInfo: Sendable {
    var appId: String { get }
    var appVersion: String { get }
    var osVersion: String { get }
    var languageTag: String { get }
}

/// Reads the app id and version from a bundle's Info.plist values.
struct BundleClientInfo: RxClientInfo {
    let appId: String
    let appVersion: String
    let osVersion: String
    let languageTag: String

    init(bundle: Bundle) {
        self.init(info: bundle.infoDictionary)
    }

    init(
        info: [String: Any]?,
        osVersion: String = BundleClientInfo.systemVersion(),
        languageTag: String = Locale.preferredLanguages.first ?? "en"
    ) {
        appId = info?["CFBundleIdentifier"] as? String ?? "unknown"
        appVersion = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        self.osVersion = osVersion
        self.languageTag = languageTag
    }

    /// The OS version as the system shows it, e.g. `17.4` or `17.4.1`.
    static func systemVersion() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var text = "\(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion > 0 {
            text += ".\(version.patchVersion)"
        }
        return text
    }
}

/// `X-RxScale-SDK`, e.g. `ios/0.1.0`.
func sdkHeader(sdkVersion: String) -> String {
    "ios/\(headerSafe(sdkVersion))"
}

/// `RxScaleSDK/0.1.0 (ios 17.4; com.example.app/2.3.0)`.
func userAgent(sdkVersion: String, info: RxClientInfo) -> String {
    headerSafe("RxScaleSDK/\(sdkVersion) (ios \(info.osVersion); \(info.appId)/\(info.appVersion))")
}

/// HTTP header values must be printable ASCII; every other UTF-16 unit becomes `?`.
func headerSafe(_ text: String) -> String {
    var result = ""
    for unit in text.utf16 {
        if unit >= 0x20 && unit <= 0x7E {
            result.append(Character(UnicodeScalar(UInt8(unit))))
        } else {
            result.append("?")
        }
    }
    return result
}

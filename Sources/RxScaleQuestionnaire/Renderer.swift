import CoreText
import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// Where the questionnaire page lives: the SDK's copy of the shared renderer, in the module's
/// resource bundle, served on the SDK's own URL scheme. The page's CSP allows scripts, styles and
/// fonts from that origin (`'self'`, and `rxscale-sdk:` for fonts) and images from the configured
/// environment's origin (`imageOrigin(of:)`); it loads nothing else.
enum Renderer {
    static let scheme = "rxscale-sdk"
    static let host = "questionnaire"

    /// The page's origin, as WebKit names the frames of the page.
    static let origin = PageOrigin(scheme: Renderer.scheme, host: Renderer.host, port: 0)

    static let pagePath = "/renderer/"
    static let fontsPath = "/fonts/"

    static let pageURL = URL(string: "rxscale-sdk://questionnaire/renderer/renderer.html")!

    /// The page's message handler, `window.webkit.messageHandlers.rxscaleBridge`.
    static let bridgeName = "rxscaleBridge"

    /// The only files served under `pagePath`, from the bundle's `renderer` folder, with their
    /// types. The folder's licence notices are not served.
    static let pageFiles: [String: String] = [
        "renderer.html": "text/html; charset=utf-8",
        "renderer.js": "text/javascript; charset=utf-8",
        "renderer.css": "text/css; charset=utf-8",
    ]

    /// Production's origin, the image source the page's own CSP names (`pageImageSource`).
    static let productionImageOrigin = "https://api.rxscale.com"

    /// The page's CSP image source as the bundled page has it. `RendererFiles` serves the page with
    /// the configured environment's origin in its place.
    static let pageImageSource = "img-src https://api.rxscale.com data:;"

    /// The origin of `baseURL`, the configured environment's API: `scheme://host`, with the port
    /// when it is not the scheme's default, in lower case. Questionnaire images are served from it,
    /// so it is the one remote origin the page may load from. `RxEnvironment` has checked that
    /// `baseURL` is an `http` or `https` URL, and a URL's host holds nothing that could change the
    /// CSP or the request rules it is put into. Questionnaire images need an `https` environment.
    static func imageOrigin(of baseURL: URL) -> String {
        let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let scheme = (components?.scheme ?? "https").lowercased()
        let host = (components?.percentEncodedHost ?? "").lowercased()
        let defaultPort = scheme == "https" ? 443 : 80
        guard let port = components?.port, port != defaultPort else {
            return "\(scheme)://\(host)"
        }
        return "\(scheme)://\(host):\(port)"
    }

    /// The family name the page knows the app's font by; its files are served under `fontsPath`.
    static let fontFamily = "RxScaleAppFont"

    /// The font weights the page asks for, as `RxFont` names them.
    static let fontWeights = ["regular", "medium", "bold"]

    /// The app font's URLs by weight, as the page's `init` names them.
    static let fontURLs: [String: String] = Dictionary(
        uniqueKeysWithValues: Renderer.fontWeights.map { weight in
            (weight, "\(Renderer.scheme)://\(Renderer.host)\(Renderer.fontsPath)\(weight)")
        }
    )

    /// The script that hands a native message to the page. The message goes as the argument
    /// `message`, never into the script's text.
    static let receiveScript = "window.rxscaleRenderer.receive(message)"

    /// The name the request rules for `imageOrigin` are compiled under in WebKit's rule list store.
    static func requestRulesIdentifier(imageOrigin: String) -> String {
        "com.rxscale.patient.questionnaire.requests:\(imageOrigin)"
    }

    /// WebKit content rules behind the page's CSP: every load is blocked, except the page's own
    /// files and fonts on its scheme, questionnaire images on `imageOrigin`, and `data:` URLs.
    static func requestRules(imageOrigin: String) -> String {
        let images = jsonString("^" + regexEscaped(imageOrigin) + "/")
        return """
            [
              {"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
              {"trigger": {"url-filter": "^rxscale-sdk://questionnaire/"}, "action": {"type": "ignore-previous-rules"}},
              {"trigger": {"url-filter": \(images)}, "action": {"type": "ignore-previous-rules"}},
              {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}}
            ]
            """
    }

    /// `text` as a JSON string literal, quotes included.
    private static func jsonString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `text` as a WebKit content-rule regular expression that matches it literally: every
    /// character but letters, digits, `-`, `:` and `/` is escaped.
    private static func regexEscaped(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if character.isASCII && (character.isLetter || character.isNumber || "-:/".contains(character)) {
                escaped.append(character)
            } else {
                escaped += "\\\(character)"
            }
        }
        return escaped
    }
}

/// The origin of a frame that posted a message: scheme, host and port, as WebKit's
/// `WKSecurityOrigin` gives them (`0` for no port). Scheme and host compare without case.
struct PageOrigin: Equatable, CustomStringConvertible {
    let scheme: String
    let host: String
    let port: Int

    init(scheme: String, host: String, port: Int) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        self.port = port
    }

    var description: String {
        port == 0 ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
    }
}

/// Whether the page's web view may navigate to `url`: only its main frame, only to the page, and
/// only once, for the load the SDK starts. Every other navigation is cancelled: links, redirects,
/// reloads, `location` changes, new windows and frames.
func allowsNavigation(to url: URL?, isMainFrame: Bool, initialLoadPending: Bool) -> Bool {
    isMainFrame && initialLoadPending && url?.absoluteString == Renderer.pageURL.absoluteString
}

/// The SDK's answer to one load of the page on its scheme.
struct RendererAnswer: Equatable {
    let status: Int
    let headers: [String: String]
    let body: Data

    /// One of the page's own files was asked for and is not in the app: the page cannot start.
    let pageFileMissing: Bool

    static func notFound(pageFileMissing: Bool = false) -> RendererAnswer {
        RendererAnswer(
            status: 404,
            headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store", "Content-Length": "0"],
            body: Data(),
            pageFileMissing: pageFileMissing
        )
    }

    static func file(_ body: Data, type: String, extraHeaders: [String: String] = [:]) -> RendererAnswer {
        var headers = ["Content-Type": type, "Cache-Control": "no-store", "Content-Length": String(body.count)]
        headers.merge(extraHeaders) { _, extra in extra }
        return RendererAnswer(status: 200, headers: headers, body: body, pageFileMissing: false)
    }
}

/// What the SDK serves on its scheme: exactly the page's three files from `directory`, the bundle's
/// `renderer` folder, and the app's `RxFont` files under `/fonts/regular`, `/fonts/medium` and
/// `/fonts/bold`. Everything else is answered `404`.
struct RendererFiles {
    /// The page's files; `nil` when the app has no copy of them.
    let directory: URL?

    /// The app's font; `nil` without one.
    let font: RxFont?

    /// The file of the font with a PostScript name, or `nil`.
    let fontFile: (String) -> URL?

    /// The origin the page may load images from: the configured environment's.
    let imageOrigin: String

    init(
        directory: URL?,
        font: RxFont?,
        imageOrigin: String = Renderer.productionImageOrigin,
        fontFile: @escaping (String) -> URL? = fontFileURL(postScriptName:)
    ) {
        self.directory = directory
        self.font = font
        self.imageOrigin = imageOrigin
        self.fontFile = fontFile
    }

    /// The bundle's page files, with the app's `font` and the environment's `imageOrigin`.
    static func bundled(font: RxFont?, imageOrigin: String) -> RendererFiles {
        RendererFiles(directory: questionnaireBundle.url(forResource: "renderer", withExtension: nil), font: font, imageOrigin: imageOrigin)
    }

    func answer(url: URL?, method: String?) -> RendererAnswer {
        guard
            let url = url,
            (method ?? "GET").uppercased() == "GET",
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == Renderer.scheme,
            components.host?.lowercased() == Renderer.host,
            components.port == nil,
            components.user == nil,
            components.password == nil,
            components.percentEncodedQuery == nil
        else {
            return .notFound()
        }
        let path = components.percentEncodedPath
        if path.hasPrefix(Renderer.pagePath) {
            let name = String(path.dropFirst(Renderer.pagePath.count))
            guard let type = Renderer.pageFiles[name] else {
                return .notFound()
            }
            guard let directory = directory, let body = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
                return .notFound(pageFileMissing: true)
            }
            guard name == "renderer.html" else {
                return .file(body, type: type)
            }
            let page = String(decoding: body, as: UTF8.self)
                .replacingOccurrences(of: Renderer.pageImageSource, with: "img-src \(imageOrigin) data:;")
            return .file(Data(page.utf8), type: type)
        }
        if path.hasPrefix(Renderer.fontsPath) {
            return fontAnswer(weight: String(path.dropFirst(Renderer.fontsPath.count)))
        }
        return .notFound()
    }

    private func fontAnswer(weight: String) -> RendererAnswer {
        guard let font = font else {
            return .notFound()
        }
        let name: String
        switch weight {
        case "regular":
            name = font.regular
        case "medium":
            name = font.medium
        case "bold":
            name = font.bold
        default:
            return .notFound()
        }
        guard
            let file = fontFile(name),
            let type = fontMimeType(file),
            let body = try? Data(contentsOf: file)
        else {
            return .notFound()
        }
        // The page's origin is the scheme's own; the header also covers a WebKit that treats a
        // custom scheme's origin as opaque. Nothing but the page can load this scheme.
        return .file(body, type: type, extraHeaders: ["Access-Control-Allow-Origin": "*"])
    }
}

/// The media type of a font file by its name; `nil` for anything that is not a font file.
func fontMimeType(_ file: URL) -> String? {
    switch file.pathExtension.lowercased() {
    case "ttf":
        return "font/ttf"
    case "otf":
        return "font/otf"
    case "ttc":
        return "font/collection"
    default:
        return nil
    }
}

/// The file of the installed font whose PostScript name is `postScriptName`, such as a font the app
/// bundles; `nil` when no font has that name.
func fontFileURL(postScriptName: String) -> URL? {
    let font = CTFontCreateWithName(postScriptName as CFString, 12, nil)
    // Core Text falls back to another font for an unknown name.
    guard (CTFontCopyPostScriptName(font) as String) == postScriptName else {
        return nil
    }
    return CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
}

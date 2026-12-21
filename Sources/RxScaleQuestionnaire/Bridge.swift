import Foundation
@_spi(RxScaleInternal) import RxScaleUI

/// A message from the questionnaire page. The bridge protocol has no message that completes the
/// questionnaire: only the SDK's own submit, once the server returned the anamnesis uid, does.
enum PageMessage: Equatable {
    case ready
    case pageChanged(index: Int, count: Int)
    /// The patient completed the form; `data` are the answers. Its text form leaves them out.
    case submit(data: [String: RxJSON])
    case closeRequested
    case error(code: String)
    /// A message too long to be read. Only a submit with large files can be that long, and its
    /// answers would be larger than the SDK sends.
    case oversized
}

extension PageMessage: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        switch self {
        case .ready:
            return "ready"
        case let .pageChanged(index, count):
            return "pageChanged(index: \(index), count: \(count))"
        case .submit:
            return "submit(data: <redacted>)"
        case .closeRequested:
            return "closeRequested"
        case .error(let code):
            return "error(code: \(String(reflecting: code)))"
        case .oversized:
            return "oversized"
        }
    }

    var debugDescription: String {
        description
    }

    var customMirror: Mirror {
        Mirror(self, children: ["message": description], displayStyle: .enum)
    }
}

/// The deepest nesting of objects and arrays the SDK reads in a page message. Answers stay well
/// below it: the API accepts answers nested at most 100 levels deep, and the message adds one.
let maxMessageDepth = 128

/// The longest page message the SDK reads, in UTF-16 code units as the page's JavaScript counts
/// them: a submit with the largest answers the SDK sends, and its envelope.
let maxMessageLength = maxSubmissionBytes + 1024

/// The page's error codes that mean nothing can be shown.
let renderFailures: Set<String> = ["invalid_init", "render_failed"]

/// The page's error codes, the only ones the SDK logs.
let pageErrorCodes: Set<String> = renderFailures.union(["invalid_message"])

/// `text`, what the page posted, as a `PageMessage`; `nil` for anything that is not one of the
/// page's messages with valid fields, a `completed` claim included. A text longer than
/// `maxMessageLength` is `.oversized`, and one nested deeper than `maxMessageDepth` is `nil`;
/// neither is parsed.
func parsePageMessage(_ text: String?) -> PageMessage? {
    guard let text = text else {
        return nil
    }
    if text.utf16.count > maxMessageLength {
        return .oversized
    }
    if nestsDeeperThan(text, maxMessageDepth) {
        // A parser recurses for each level: a deep enough message would overflow the main thread's stack.
        return nil
    }
    guard
        let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: []),
        let object = parsed as? [String: Any],
        let type = object["type"] as? String
    else {
        return nil
    }
    switch type {
    case "ready":
        return .ready
    case "pageChanged":
        guard let index = whole(object["index"]), let count = whole(object["count"]), index >= 0, count >= 0 else {
            return nil
        }
        return .pageChanged(index: index, count: count)
    case "submit":
        guard let data = object["data"] as? [String: Any] else {
            return nil
        }
        return .submit(data: data.mapValues { RxJSON(foundation: $0) })
    case "closeRequested":
        return .closeRequested
    case "error":
        guard let code = object["code"] as? String else {
            return nil
        }
        return .error(code: code)
    default:
        return nil
    }
}

/// A JSON number written without a fraction or an exponent that fits in 32 bits, as the page
/// writes its page numbers; `nil` for a string, a boolean, `1.5` or `1.0`.
private func whole(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, !isBoolean(number), !CFNumberIsFloatType(number as CFNumber) else {
        return nil
    }
    guard let small = Int32(exactly: number.doubleValue) else {
        return nil
    }
    return Int(small)
}

/// Whether `text` nests objects and arrays deeper than `limit`, read in one pass without parsing:
/// brackets inside strings do not count. Text that is not JSON gets an answer as well; the parser
/// refuses it after. It reads the UTF-8 bytes: every character it looks for is ASCII, and no byte of
/// a longer character is one.
func nestsDeeperThan(_ text: String, _ limit: Int) -> Bool {
    var depth = 0
    var inString = false
    var escaped = false
    for byte in text.utf8 {
        if escaped {
            escaped = false
        } else if inString && byte == UInt8(ascii: "\\") {
            escaped = true
        } else if byte == UInt8(ascii: "\"") {
            inString.toggle()
        } else if inString {
            continue
        } else if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
            depth += 1
            if depth > limit {
                return true
            }
        } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
            depth -= 1
        }
    }
    return false
}

/// What the page shows: the questionnaire's model and theme, and the products its product
/// questions offer. Its text form leaves out the model and the theme.
struct QuestionnaireContent: Equatable, Sendable {
    let model: [String: RxJSON]
    let theme: [String: RxJSON]?
    let products: [QuestionnaireProduct]
}

extension QuestionnaireContent: CustomStringConvertible {
    var description: String {
        "QuestionnaireContent(model: <redacted>, theme: \(theme == nil ? "nil" : "<redacted>"), products: \(products.count))"
    }
}

/// How the page looks: the app's resolved colours as the page's colour tokens (`#RRGGBB`, or
/// `#RRGGBBAA` when translucent), whether the app has a font of its own, and the questionnaire's
/// language as a language tag.
struct PageSettings: Equatable, Sendable {
    let colors: [String: String]
    let hasAppFont: Bool
    let locale: String
}

/// The colour tokens of the page, as `RxResolvedColors` names them.
let pageColorTokens = ["primary", "onPrimary", "background", "surface", "text", "textSecondary", "border", "error", "success"]

/// The app's resolved colours as the page's colour tokens, in light or dark mode. A colour the
/// system cannot read is left out, and the page keeps its own for it.
func pageColors(_ colors: RxResolvedColors, darkTheme: Bool) -> [String: String] {
    let values = [
        colors.primary,
        colors.onPrimary,
        colors.background,
        colors.surface,
        colors.text,
        colors.textSecondary,
        colors.border,
        colors.error,
        colors.success,
    ]
    var tokens: [String: String] = [:]
    for (token, color) in zip(pageColorTokens, values) {
        if let hex = rxHexColor(color, darkTheme: darkTheme) {
            tokens[token] = hex
        }
    }
    return tokens
}

/// `locale` as a BCP 47 language tag, as the Android SDK sends it: `de-DE`, `en`, and a keyword as
/// an extension after the language (`de-u-ca-gregory`). The page reads the language before the
/// first `-`.
func languageTag(_ locale: Locale) -> String {
    locale.identifier(.bcp47)
}

/// The page's `init`: the content, the app's theme tokens, the language and the font URLs.
func initMessage(_ content: QuestionnaireContent, _ settings: PageSettings) -> String {
    var tokens: [String: RxJSON] = ["colors": .object(settings.colors.mapValues { RxJSON.string($0) })]
    var message: [String: RxJSON] = [
        "type": .string("init"),
        "model": .object(content.model),
        "theme": content.theme.map { RxJSON.object($0) } ?? .null,
        "locale": .string(settings.locale),
        "products": .array(content.products.map { product in
            RxJSON.object(["uid": .string(product.uid), "display_name": .string(product.displayName)])
        }),
    ]
    if settings.hasAppFont {
        tokens["fontFamily"] = .string(Renderer.fontFamily)
        message["fontUrls"] = .object(Renderer.fontURLs.mapValues { RxJSON.string($0) })
    }
    message["tokens"] = .object(tokens)
    return RxJSON.object(message).encodedText()
}

/// The page's `submitResult`: the API accepted the answers, or the submit failed with `message`
/// shown to the patient.
func submitResultMessage(_ message: String?) -> String {
    var result: [String: RxJSON] = ["type": .string("submitResult"), "ok": .bool(message == nil)]
    if let message = message {
        result["message"] = .string(message)
    }
    return RxJSON.object(result).encodedText()
}

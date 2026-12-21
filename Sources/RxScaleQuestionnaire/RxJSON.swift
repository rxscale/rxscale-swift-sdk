import Foundation

/// A JSON value: a questionnaire's SurveyJS model and theme, and a patient's answers.
///
/// Objects compare by their keys and values, whatever their order; numbers are `Double`s, as in
/// JavaScript, where the answers come from.
public enum RxJSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RxJSON])
    case object([String: RxJSON])
}

extension RxJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let flag = try? container.decode(Bool.self) {
            self = .bool(flag)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let text = try? container.decode(String.self) {
            self = .string(text)
        } else if let values = try? container.decode([RxJSON].self) {
            self = .array(values)
        } else if let values = try? container.decode([String: RxJSON].self) {
            self = .object(values)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let flag):
            try container.encode(flag)
        case .number(let number):
            try container.encode(number)
        case .string(let text):
            try container.encode(text)
        case .array(let values):
            try container.encode(values)
        case .object(let values):
            try container.encode(values)
        }
    }
}

extension RxJSON {
    /// A value as `JSONSerialization` reads it: `NSNull`, a string, an `NSNumber` (a boolean or a
    /// number), an array or a dictionary. Anything else is `null`.
    init(foundation value: Any) {
        if value is NSNull {
            self = .null
        } else if let text = value as? String {
            self = .string(text)
        } else if let number = value as? NSNumber {
            self = isBoolean(number) ? .bool(number.boolValue) : .number(number.doubleValue)
        } else if let values = value as? [Any] {
            self = .array(values.map { RxJSON(foundation: $0) })
        } else if let values = value as? [String: Any] {
            self = .object(values.mapValues { RxJSON(foundation: $0) })
        } else {
            self = .null
        }
    }

    /// The value as JSON text in UTF-8: no whitespace, the keys of each object sorted, so that the
    /// same value always gives the same text. Strings keep their characters; only what JSON must
    /// escape is escaped (`"`, `\` and the control characters).
    func encodedBytes() -> [UInt8] {
        var bytes: [UInt8] = []
        appendJSON(self, to: &bytes)
        return bytes
    }

    /// `encodedBytes()` as a string.
    func encodedText() -> String {
        String(decoding: encodedBytes(), as: UTF8.self)
    }

    /// `encodedBytes()` for the SDK's other modules, which send answers on: the same text, numbers
    /// as JavaScript writes them, the keys of each object sorted.
    @_spi(RxScaleInternal)
    public var encodedData: Data {
        Data(encodedBytes())
    }
}

/// Whether `number` is one of JSON's `true` and `false`, as `JSONSerialization` gives them.
func isBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
}

private func appendJSON(_ value: RxJSON, to bytes: inout [UInt8]) {
    switch value {
    case .null:
        bytes.append(contentsOf: "null".utf8)
    case .bool(let flag):
        bytes.append(contentsOf: (flag ? "true" : "false").utf8)
    case .number(let number):
        bytes.append(contentsOf: numberText(number).utf8)
    case .string(let text):
        appendString(text, to: &bytes)
    case .array(let values):
        bytes.append(UInt8(ascii: "["))
        for (index, element) in values.enumerated() {
            if index > 0 {
                bytes.append(UInt8(ascii: ","))
            }
            appendJSON(element, to: &bytes)
        }
        bytes.append(UInt8(ascii: "]"))
    case .object(let values):
        bytes.append(UInt8(ascii: "{"))
        for (index, key) in values.keys.sorted().enumerated() {
            if index > 0 {
                bytes.append(UInt8(ascii: ","))
            }
            appendString(key, to: &bytes)
            bytes.append(UInt8(ascii: ":"))
            appendJSON(values[key] ?? .null, to: &bytes)
        }
        bytes.append(UInt8(ascii: "}"))
    }
}

/// `number` as a JSON number, written as JavaScript's `JSON.stringify` writes it, so that the answers
/// reach the server as the page wrote them: the shortest digits that read back as the same `Double`,
/// a whole number below 10^21 in full (`172`, `100000000000000000000`), a fraction with its point
/// (`0.5`), and an exponent only below 10^-6 and from 10^21 on (`1e-7`, `1e+21`). JSON has no
/// infinity and no NaN; neither comes from JSON text, and both are written as `null`.
func numberText(_ number: Double) -> String {
    guard number.isFinite else {
        return "null"
    }
    // Below 2^53 every whole number is exact, and its own digits are its shortest form.
    if number == number.rounded(.towardZero) && abs(number) < 9_007_199_254_740_992 {
        return String(Int64(number))
    }
    let (digits, point) = shortestDigits(abs(number))
    return (number < 0 ? "-" : "") + javaScriptNumberText(digits: digits, point: point)
}

/// The shortest decimal digits that read back as `number`, which is positive and finite, taken from
/// Swift's own description of it (`172.5`, `1e-07`, `1.2345678901234568e+20`): `digits` without
/// leading or trailing zeros, and `point` such that `number` is 0.`digits` × 10^`point`.
private func shortestDigits(_ number: Double) -> (digits: String, point: Int) {
    let text = number.description
    var mantissa = Substring(text)
    var exponent = 0
    if let marker = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        mantissa = text[..<marker]
        exponent = Int(text[text.index(after: marker)...]) ?? 0
    }
    var digits: [Character] = []
    var integerDigits = 0
    var pointSeen = false
    for character in mantissa {
        if character == "." {
            pointSeen = true
        } else {
            digits.append(character)
            if !pointSeen {
                integerDigits += 1
            }
        }
    }
    var point = integerDigits + exponent
    while digits.first == "0" {
        digits.removeFirst()
        point -= 1
    }
    while digits.last == "0" {
        digits.removeLast()
    }
    return (String(digits), point)
}

/// 0.`digits` × 10^`point` as JavaScript's `Number.prototype.toString` writes it (ECMA-262,
/// Number::toString): plain digits from 10^-6 up to below 10^21, and the exponent form outside.
private func javaScriptNumberText(digits: String, point: Int) -> String {
    let count = digits.count
    if count <= point && point <= 21 {
        return digits + String(repeating: "0", count: point - count)
    }
    if 0 < point && point <= 21 {
        return String(digits.prefix(point)) + "." + String(digits.dropFirst(point))
    }
    if -6 < point && point <= 0 {
        return "0." + String(repeating: "0", count: -point) + digits
    }
    let exponent = point - 1
    let exponentText = (exponent < 0 ? "e-" : "e+") + String(abs(exponent))
    if count == 1 {
        return digits + exponentText
    }
    return String(digits.prefix(1)) + "." + String(digits.dropFirst()) + exponentText
}

private let hexDigits = Array("0123456789abcdef".utf8)

private func appendString(_ text: String, to bytes: inout [UInt8]) {
    bytes.append(UInt8(ascii: "\""))
    let utf8 = text.utf8
    if !utf8.contains(where: { $0 < 0x20 || $0 == 0x22 || $0 == 0x5C }) {
        // Most text needs no escape: it goes as it is, and a large answer is copied in one step.
        bytes.append(contentsOf: utf8)
    } else {
        for byte in utf8 {
            switch byte {
            case 0x22:
                bytes.append(contentsOf: [0x5C, 0x22])
            case 0x5C:
                bytes.append(contentsOf: [0x5C, 0x5C])
            case 0x0A:
                bytes.append(contentsOf: [0x5C, UInt8(ascii: "n")])
            case 0x0D:
                bytes.append(contentsOf: [0x5C, UInt8(ascii: "r")])
            case 0x09:
                bytes.append(contentsOf: [0x5C, UInt8(ascii: "t")])
            case 0x00..<0x20:
                bytes.append(contentsOf: [0x5C, UInt8(ascii: "u"), UInt8(ascii: "0"), UInt8(ascii: "0")])
                bytes.append(hexDigits[Int(byte >> 4)])
                bytes.append(hexDigits[Int(byte & 0x0F)])
            default:
                bytes.append(byte)
            }
        }
    }
    bytes.append(UInt8(ascii: "\""))
}

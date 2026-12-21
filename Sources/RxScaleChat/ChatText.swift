import Foundation
@_spi(RxScaleInternal) import RxScaleCore

/// The most characters one message may have after the white space around it is removed, counted
/// as the API counts them: Unicode code points, which are Swift's Unicode scalars (not grapheme
/// clusters, not UTF-16 units).
let maxMessageLength = 8192

/// The code points of the white space removed around a message: the 29 characters listed here,
/// the same on every platform of the SDK.
private let messageWhiteSpaceRanges: [ClosedRange<UInt32>] = [
    0x0009...0x000D,
    0x001C...0x0020,
    0x0085...0x0085,
    0x00A0...0x00A0,
    0x1680...0x1680,
    0x2000...0x200A,
    0x2028...0x2029,
    0x202F...0x202F,
    0x205F...0x205F,
    0x3000...0x3000,
]

/// The white space removed around a message, written out: Foundation's `.whitespacesAndNewlines`
/// keeps U+001C to U+001F, and other platforms' sets differ from it and from each other. A
/// zero-width space (U+200B) and a byte order mark (U+FEFF) are text.
let messageWhiteSpace: CharacterSet = {
    var set = CharacterSet()
    for range in messageWhiteSpaceRanges {
        for value in range {
            if let scalar = Unicode.Scalar(value) {
                set.insert(scalar)
            }
        }
    }
    return set
}()

/// `text` without the `messageWhiteSpace` around it, cut at Unicode scalars.
func trimMessage(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard
        let first = scalars.firstIndex(where: { !messageWhiteSpace.contains($0) }),
        let last = scalars.lastIndex(where: { !messageWhiteSpace.contains($0) })
    else {
        return ""
    }
    var kept = String.UnicodeScalarView()
    kept.append(contentsOf: scalars[first...last])
    return String(kept)
}

/// How many characters the API counts in `text`: its Unicode scalars.
func messageLength(_ text: String) -> Int {
    text.unicodeScalars.count
}

/// `text` without the white space around it, as a message's body; refused as the API would refuse
/// it, without a request.
func messageBody(_ text: String) throws -> String {
    let body = trimMessage(text)
    guard (1...maxMessageLength).contains(messageLength(body)) else {
        throw RxError.validation(
            fields: ["body": ["Length must be between 1 and \(maxMessageLength)."]],
            messages: []
        )
    }
    return body
}

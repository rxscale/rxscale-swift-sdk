import SwiftUI
import XCTest
@_spi(RxScaleInternal) @testable import RxScaleUI

/// The questionnaire page takes the app's colours as `#RRGGBB`, and `#RRGGBBAA` when translucent,
/// as the Android SDK writes them.
final class HexColorTests: XCTestCase {
    func testColoursAreHexWithTheAlphaLastOnlyWhenTranslucent() {
        XCTAssertEqual(hexColor(RxRGBA(argb: 0xFF0B_5FFF)), "#0B5FFF")
        XCTAssertEqual(hexColor(RxRGBA(argb: 0x0000_0000)), "#00000000")
        XCTAssertEqual(hexColor(RxRGBA(argb: 0x7812_3456)), "#12345678")
        XCTAssertEqual(hexColor(RxRGBA(argb: 0xFFFF_FFFF)), "#FFFFFF")
        XCTAssertEqual(hexColor(RxRGBA(argb: 0x8075_777F)), "#75777F80")
    }

    func testComponentsOutsideTheRangeAreClamped() {
        XCTAssertEqual(hexColor(RxRGBA(red: 1.2, green: -0.1, blue: 0.5, alpha: 1)), "#FF0080")
    }

    func testAnSRGBColourReadsBackAsItsHex() {
        let blue = Color(.sRGB, red: Double(0x0B) / 255, green: Double(0x5F) / 255, blue: 1, opacity: 1)
        XCTAssertEqual(rxHexColor(blue, darkTheme: false), "#0B5FFF")
        let border = Color(.sRGB, red: Double(0x75) / 255, green: Double(0x77) / 255, blue: Double(0x7F) / 255, opacity: Double(0x80) / 255)
        XCTAssertEqual(rxHexColor(border, darkTheme: false), "#75777F80")
    }
}

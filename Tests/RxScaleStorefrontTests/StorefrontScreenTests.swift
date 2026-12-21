#if os(iOS)
import UIKit
import XCTest
@testable import RxScaleStorefront

/// What the screen sets up for the patient's typing, on the iOS Simulator.
final class StorefrontScreenTests: XCTestCase {
    /// The postcode takes letters too: the country is not always Germany.
    func testThePostcodeKeyboardHasLetters() {
        XCTAssertEqual(addressKeyboard(zipCodeField), .asciiCapable)
        for field in AddressDraft.fields where field != zipCodeField {
            XCTAssertEqual(addressKeyboard(field), .default, field)
        }
    }
}
#endif

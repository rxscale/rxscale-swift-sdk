import SwiftUI
import XCTest
import RxScaleCore
@_spi(RxScaleInternal) @testable import RxScaleUI

/// What a view inside `rxScaleTheme(_:)` reads from its environment.
private final class ThemeReading {
    var rendered = false
    var logoLabel: String?
    var colors: RxResolvedColors?
}

/// Reads the theme the way the SDK's screens do, and records it while SwiftUI evaluates `body`.
private struct ThemeProbe: View {
    let reading: ThemeReading

    @Environment(\.rxScaleLogo) private var logo
    @Environment(\.rxScaleColors) private var colors

    var body: some View {
        let _ = reading.record(logo: logo, colors: colors)
        Color.clear.frame(width: 1, height: 1)
    }
}

private extension ThemeReading {
    func record(logo: RxLogo?, colors: RxResolvedColors) {
        rendered = true
        logoLabel = logo?.accessibilityLabel
        self.colors = colors
    }
}

/// `rxScaleTheme(_:)` hands the app's logo and colours to the SDK's screens. `ImageRenderer`
/// evaluates the view's `body` synchronously, without a window or accessibility.
final class ThemeEnvironmentTests: XCTestCase {
    private let lightPrimary = Color(rxRGB: 0x0B5FFF)
    private let lightError = Color(rxRGB: 0xB42318)
    private let darkPrimary = Color(rxRGB: 0x8AB4FF)
    private let darkError = Color(rxRGB: 0xF97066)

    @MainActor
    private func read(_ theme: RxTheme, scheme: ColorScheme = .light) -> ThemeReading {
        let rx = RxScale(configuration: RxScaleConfiguration(theme: theme))
        let reading = ThemeReading()
        let renderer = ImageRenderer(
            content: ThemeProbe(reading: reading)
                .rxScaleTheme(rx)
                .environment(\.colorScheme, scheme)
        )
        _ = renderer.cgImage
        return reading
    }

    private var brandTheme: RxTheme {
        RxTheme(
            colors: RxColors(primary: lightPrimary, error: lightError),
            darkColors: RxColors(primary: darkPrimary, error: darkError),
            logo: RxLogo(image: Image(systemName: "star.fill"), accessibilityLabel: "Example Health")
        )
    }

    @MainActor
    func testTheThemeHandsTheScreensTheAppsLogoAndColours() {
        let reading = read(brandTheme)

        XCTAssertTrue(reading.rendered, "the probe's body was evaluated")
        XCTAssertEqual(reading.logoLabel, "Example Health")
        XCTAssertEqual(reading.colors?.primary, lightPrimary)
        XCTAssertEqual(reading.colors?.error, lightError)
    }

    @MainActor
    func testDarkModeHandsTheScreensTheDarkColours() {
        let reading = read(brandTheme, scheme: .dark)

        XCTAssertTrue(reading.rendered)
        XCTAssertEqual(reading.logoLabel, "Example Health", "the logo is the same in dark mode")
        XCTAssertEqual(reading.colors?.primary, darkPrimary)
        XCTAssertEqual(reading.colors?.error, darkError)
    }

    @MainActor
    func testWithoutALogoTheScreensGetNone() {
        let reading = read(RxTheme(colors: RxColors(primary: lightPrimary)))

        XCTAssertTrue(reading.rendered, "the probe's body was evaluated")
        XCTAssertNil(reading.logoLabel)
        XCTAssertEqual(reading.colors?.primary, lightPrimary)
    }

    /// Outside `rxScaleTheme(_:)` the screens see no logo and the SDK's defaults, not the app's
    /// colours: a screen that drops the modifier loses the app's theme.
    @MainActor
    func testWithoutTheModifierThereIsNoAppTheme() {
        let reading = ThemeReading()
        _ = ImageRenderer(content: ThemeProbe(reading: reading)).cgImage

        XCTAssertTrue(reading.rendered)
        XCTAssertNil(reading.logoLabel)
        XCTAssertNotEqual(reading.colors?.primary, lightPrimary)
    }
}

import SwiftUI
import XCTest
import RxScaleCore
@_spi(RxScaleInternal) @testable import RxScaleUI

/// Colours with known sRGB components, so the contrast logic is tested without the platform's
/// colour conversion.
private final class Palette {
    private var entries: [(color: Color, rgba: RxRGBA)] = []

    func color(_ hex: UInt32, opacity: Double = 1) -> Color {
        let color = Color(rxRGB: hex, opacity: opacity)
        entries.append((color, RxRGBA(argb: (UInt32((opacity * 255).rounded()) << 24) | hex)))
        return color
    }

    func components(_ color: Color) -> RxRGBA? {
        entries.first { $0.color == color }?.rgba
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [RxLogEvent] = []

    var logger: RxLogger {
        RxLogger { [self] event in
            self.lock.lock()
            self.stored.append(event)
            self.lock.unlock()
        }
    }

    var events: [RxLogEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

final class ThemeTests: XCTestCase {
    private let palette = Palette()
    private lazy var host = RxHostColors(
        primary: palette.color(0x6200EE),
        onPrimary: palette.color(0xFFFFFF),
        background: palette.color(0xFAFAFA),
        surface: palette.color(0xFFFFFF),
        text: palette.color(0x1C1B1F),
        textSecondary: palette.color(0x49454F),
        border: palette.color(0x79747E),
        error: palette.color(0xB3261E)
    )
    private lazy var hostDark = RxHostColors(
        primary: palette.color(0xD0BCFF),
        onPrimary: palette.color(0x381E72),
        background: palette.color(0x121212),
        surface: palette.color(0x1C1B1F),
        text: palette.color(0xE6E1E5),
        textSecondary: palette.color(0xCAC4D0),
        border: palette.color(0x938F99),
        error: palette.color(0xF2B8B5)
    )
    private lazy var brand = palette.color(0x0B5FFF)

    func testThemeFallsBackToHostTheme() {
        let unset = resolveColors(theme: RxTheme(), host: host, darkTheme: false, components: palette.components)
        XCTAssertEqual(
            unset,
            RxResolvedColors(
                primary: Color(rxRGB: 0x6200EE),
                onPrimary: Color(rxRGB: 0xFFFFFF),
                background: Color(rxRGB: 0xFAFAFA),
                surface: Color(rxRGB: 0xFFFFFF),
                text: Color(rxRGB: 0x1C1B1F),
                textSecondary: Color(rxRGB: 0x49454F),
                border: Color(rxRGB: 0x79747E),
                error: Color(rxRGB: 0xB3261E),
                success: Color(rxRGB: 0x2E7D32)
            )
        )

        let tinted = resolveColors(theme: RxTheme(), host: .system(tint: .orange), darkTheme: false) { color in
            platformComponents(of: color, darkTheme: false)
        }
        XCTAssertEqual(tinted.primary, .orange, "the app's tint becomes primary")
        XCTAssertEqual(tinted.onPrimary, Color(rxRGB: 0x000000), "black reads better than white on the orange tint")
        XCTAssertEqual(RxHostColors.system().primary, .accentColor, "the default tint is the accent colour")

        let partly = resolveColors(
            theme: RxTheme(colors: RxColors(primary: brand, background: Color(rxRGB: 0xF4F7FB))),
            host: host,
            darkTheme: false,
            components: palette.components
        )
        XCTAssertEqual(partly.primary, Color(rxRGB: 0x0B5FFF))
        XCTAssertEqual(partly.background, Color(rxRGB: 0xF4F7FB))
        XCTAssertEqual(partly.onPrimary, Color(rxRGB: 0xFFFFFF), "white reads better than black on the brand primary")
        XCTAssertEqual(partly.text, Color(rxRGB: 0x1C1B1F), "unset tokens come from the host")

        let darkWithoutDarkSet = resolveColors(
            theme: RxTheme(colors: RxColors(primary: brand, onPrimary: Color(rxRGB: 0xFFFFFF), background: Color(rxRGB: 0xF4F7FB))),
            host: hostDark,
            darkTheme: true,
            components: palette.components
        )
        XCTAssertEqual(darkWithoutDarkSet.primary, Color(rxRGB: 0x0B5FFF), "dark mode keeps the brand primary")
        XCTAssertEqual(darkWithoutDarkSet.onPrimary, Color(rxRGB: 0xFFFFFF))
        XCTAssertEqual(darkWithoutDarkSet.background, Color(rxRGB: 0x121212), "light surfaces stay out of dark mode")
        XCTAssertEqual(darkWithoutDarkSet.text, Color(rxRGB: 0xE6E1E5))
        XCTAssertEqual(darkWithoutDarkSet.success, Color(rxRGB: 0x81C995))

        let darkSet = resolveColors(
            theme: RxTheme(
                colors: RxColors(primary: brand),
                darkColors: RxColors(primary: palette.color(0x8AB4FF), surface: Color(rxRGB: 0x0E1726))
            ),
            host: hostDark,
            darkTheme: true,
            components: palette.components
        )
        XCTAssertEqual(darkSet.primary, Color(rxRGB: 0x8AB4FF))
        XCTAssertEqual(darkSet.surface, Color(rxRGB: 0x0E1726))
        XCTAssertEqual(darkSet.onPrimary, Color(rxRGB: 0x000000), "black reads better than white on the light dark-mode primary")
        XCTAssertEqual(darkSet.background, Color(rxRGB: 0x121212), "unset dark tokens come from the dark host")

        let lightIgnoresDarkSet = resolveColors(
            theme: RxTheme(colors: RxColors(primary: brand), darkColors: RxColors(primary: Color(rxRGB: 0x8AB4FF))),
            host: host,
            darkTheme: false,
            components: palette.components
        )
        XCTAssertEqual(lightIgnoresDarkSet.primary, Color(rxRGB: 0x0B5FFF))
    }

    func testPicksBlackOrWhiteOnACustomerPrimary() {
        let amber = palette.color(0xFFC107)
        let indigo = palette.color(0x1A237E)
        let onAmber = resolveTheme(theme: RxTheme(colors: RxColors(primary: amber)), host: host, darkTheme: false, components: palette.components)
        XCTAssertEqual(onAmber.colors.onPrimary, Color(rxRGB: 0x000000))
        XCTAssertEqual(onAmber.customTokens, [.primary], "a picked onPrimary is the SDK's choice, not the theme's")
        let onIndigo = resolveColors(theme: RxTheme(colors: RxColors(primary: indigo)), host: host, darkTheme: false, components: palette.components)
        XCTAssertEqual(onIndigo.onPrimary, Color(rxRGB: 0xFFFFFF))
        let onIndigoDark = resolveColors(theme: RxTheme(colors: RxColors(primary: indigo)), host: hostDark, darkTheme: true, components: palette.components)
        XCTAssertEqual(onIndigoDark.onPrimary, Color(rxRGB: 0xFFFFFF), "dark mode picks for the brand primary, not the dark host's")

        let chosen = resolveColors(
            theme: RxTheme(colors: RxColors(primary: amber, onPrimary: Color(rxRGB: 0x3E2723))),
            host: host,
            darkTheme: false,
            components: palette.components
        )
        XCTAssertEqual(chosen.onPrimary, Color(rxRGB: 0x3E2723), "a set onPrimary is kept")

        let unreadable = resolveColors(theme: RxTheme(colors: RxColors(primary: amber)), host: host, darkTheme: false) { _ in nil }
        XCTAssertEqual(unreadable.onPrimary, Color(rxRGB: 0xFFFFFF), "the host's onPrimary when the primary cannot be read")

        for dark in [false, true] {
            let read: (Color) -> RxRGBA? = { platformComponents(of: $0, darkTheme: dark) }
            let platformAmber = resolveColors(theme: RxTheme(colors: RxColors(primary: Color(rxRGB: 0xFFC107))), host: .system(), darkTheme: dark, components: read)
            XCTAssertEqual(platformAmber.onPrimary, Color(rxRGB: 0x000000), "through the platform's conversion")
            let platformIndigo = resolveColors(theme: RxTheme(colors: RxColors(primary: Color(rxRGB: 0x1A237E))), host: .system(), darkTheme: dark, components: read)
            XCTAssertEqual(platformIndigo.onPrimary, Color(rxRGB: 0xFFFFFF), "through the platform's conversion")
        }
    }

    func testThemelessResolutionNeverWarns() {
        let greyHost = RxHostColors(
            primary: palette.color(0xFFC107),
            onPrimary: palette.color(0xFFFFFF),
            background: palette.color(0xFAFAFA),
            surface: palette.color(0xFFFFFF),
            text: palette.color(0x8A8A8A),
            textSecondary: palette.color(0x49454F),
            border: palette.color(0x79747E),
            error: palette.color(0xB3261E)
        )
        let themeless = resolveTheme(theme: RxTheme(), host: greyHost, darkTheme: false, components: palette.components)
        XCTAssertEqual(themeless.customTokens, [])
        XCTAssertEqual(lowContrastPairs(themeless, components: palette.components), [], "the host's own pairs never warn")
        let events = EventRecorder()
        warnOnLowContrast(themeless, debug: true, logger: events.logger, components: palette.components)
        XCTAssertEqual(events.events, [])

        let themed = resolveTheme(
            theme: RxTheme(colors: RxColors(primary: brand, background: palette.color(0xFFFFFF))),
            host: greyHost,
            darkTheme: false,
            components: palette.components
        )
        XCTAssertEqual(
            lowContrastPairs(themed, components: palette.components).map { $0.pair },
            ["text/background"],
            "a host text on the theme's background is measured"
        )
    }

    func testSystemHostColorsResolveOnThePlatform() {
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let read: (Color) -> RxRGBA? = { platformComponents(of: $0, darkTheme: dark) }
            let hosts: [(name: String, host: RxHostColors, readableTint: Bool)] = [
                ("orange tint", RxHostColors.system(tint: .orange), true),
                ("default tint", RxHostColors.system(), false),
            ]
            for entry in hosts {
                let context = "\(entry.name), \(mode) mode"
                let resolution = resolveTheme(theme: RxTheme(), host: entry.host, darkTheme: dark, components: read)
                XCTAssertEqual(resolution.customTokens, [], context)
                let events = EventRecorder()
                warnOnLowContrast(resolution, debug: true, logger: events.logger, components: read)
                XCTAssertEqual(events.events, [], "the system colours never warn (\(context))")
                let onPrimary = resolution.colors.onPrimary
                XCTAssertTrue(onPrimary == Color(rxRGB: 0x000000) || onPrimary == Color(rxRGB: 0xFFFFFF), context)
                #if os(iOS)
                for token in RxColorToken.allCases where token != .primary || entry.readableTint {
                    XCTAssertNotNil(read(resolution.colors.color(token)), "\(token.rawValue) is readable (\(context))")
                }
                #endif
            }
            let orange = resolveColors(theme: RxTheme(), host: .system(tint: .orange), darkTheme: dark, components: read)
            XCTAssertEqual(orange.onPrimary, Color(rxRGB: 0x000000), "black reads better on the orange tint (\(mode))")
        }
    }

    func testWarnsOnLowContrastInDebug() {
        let readable = resolveTheme(theme: RxTheme(), host: host, darkTheme: false, components: palette.components)
        let grey = resolveTheme(
            theme: RxTheme(colors: RxColors(
                primary: brand,
                background: palette.color(0xFFFFFF),
                surface: palette.color(0xFFFFFF),
                text: palette.color(0x8A8A8A)
            )),
            host: host,
            darkTheme: false,
            components: palette.components
        )

        XCTAssertEqual(lowContrastPairs(readable, components: palette.components), [])
        // #8A8A8A on white: relative luminance 0.2542, (1.0 + 0.05) / (0.2542 + 0.05) = 3.45
        let findings = lowContrastPairs(grey, components: palette.components)
        XCTAssertEqual(findings.map { $0.pair }, ["text/background", "text/surface"])
        XCTAssertEqual(findings.first?.ratio ?? 0, 3.452, accuracy: 0.001)

        let debug = EventRecorder()
        warnOnLowContrast(grey, debug: true, logger: debug.logger, components: palette.components)
        XCTAssertEqual(debug.events, [
            RxLogEvent(name: "theme_low_contrast", level: .warning, attributes: ["pair": "text/background", "ratio": "3.45"]),
            RxLogEvent(name: "theme_low_contrast", level: .warning, attributes: ["pair": "text/surface", "ratio": "3.45"]),
        ])

        let release = EventRecorder()
        warnOnLowContrast(grey, debug: false, logger: release.logger, components: palette.components)
        XCTAssertEqual(release.events, [], "release builds stay silent")

        let readableEvents = EventRecorder()
        warnOnLowContrast(readable, debug: true, logger: readableEvents.logger, components: palette.components)
        XCTAssertEqual(readableEvents.events, [])

        warnOnLowContrast(grey, debug: true, logger: nil, components: palette.components)

        let whiteOnAmber = resolveTheme(
            theme: RxTheme(colors: RxColors(primary: palette.color(0xFFC107), onPrimary: palette.color(0xFFFFFF))),
            host: host,
            darkTheme: false,
            components: palette.components
        )
        let amberEvents = EventRecorder()
        warnOnLowContrast(whiteOnAmber, debug: true, logger: amberEvents.logger, components: palette.components)
        XCTAssertEqual(
            amberEvents.events,
            [RxLogEvent(name: "theme_low_contrast", level: .warning, attributes: ["pair": "onPrimary/primary", "ratio": "1.63"])],
            "a pair the theme set still warns"
        )
    }

    func testMeasuresWcagContrastRatios() {
        let black = RxRGBA(argb: 0xFF00_0000)
        let white = RxRGBA(argb: 0xFFFF_FFFF)
        XCTAssertEqual(contrastRatio(black, white), 21.0, accuracy: 0.001)
        XCTAssertEqual(contrastRatio(white, black), 21.0, accuracy: 0.001)
        XCTAssertEqual(contrastRatio(white, white), 1.0, accuracy: 0.001)
        // #767676 on white is the classic 4.54:1 grey
        XCTAssertEqual(contrastRatio(RxRGBA(argb: 0xFF76_7676), white), 4.54, accuracy: 0.01)
        // black at alpha 0x80 on white blends to grey 127 of 255 (4.00:1)
        XCTAssertEqual(contrastRatio(RxRGBA(argb: 0x8000_0000), white), 4.004, accuracy: 0.001)
    }

    func testReadsSrgbComponentsFromThePlatform() throws {
        let components = try XCTUnwrap(platformComponents(of: Color(rxRGB: 0x336699), darkTheme: false))
        XCTAssertEqual(components.red, 0x33 / 255.0, accuracy: 0.005)
        XCTAssertEqual(components.green, 0x66 / 255.0, accuracy: 0.005)
        XCTAssertEqual(components.blue, 0x99 / 255.0, accuracy: 0.005)
        XCTAssertEqual(components.alpha, 1, accuracy: 0.005)

        let read: (Color) -> RxRGBA? = { platformComponents(of: $0, darkTheme: false) }
        let grey = resolveTheme(
            theme: RxTheme(colors: RxColors(
                primary: Color(rxRGB: 0x0B5FFF),
                onPrimary: Color(rxRGB: 0xFFFFFF),
                background: Color(rxRGB: 0xFFFFFF),
                surface: Color(rxRGB: 0xFFFFFF),
                text: Color(rxRGB: 0x8A8A8A),
                textSecondary: Color(rxRGB: 0x595959),
                error: Color(rxRGB: 0xB3261E)
            )),
            host: .system(),
            darkTheme: false,
            components: read
        )
        let findings = lowContrastPairs(grey, components: read)
        XCTAssertEqual(findings.map { $0.pair }, ["text/background", "text/surface"])
    }
}

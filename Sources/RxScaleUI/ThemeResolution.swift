import Foundation
import SwiftUI
@_spi(RxScaleInternal) import RxScaleCore

/// The colours the SDK's screens draw with: the app's `RxTheme` resolved against the host.
@_spi(RxScaleInternal)
public struct RxResolvedColors: Equatable {
    public var primary: Color
    public var onPrimary: Color
    public var background: Color
    public var surface: Color
    public var text: Color
    public var textSecondary: Color
    public var border: Color
    public var error: Color
    public var success: Color

    public init(
        primary: Color,
        onPrimary: Color,
        background: Color,
        surface: Color,
        text: Color,
        textSecondary: Color,
        border: Color,
        error: Color,
        success: Color
    ) {
        self.primary = primary
        self.onPrimary = onPrimary
        self.background = background
        self.surface = surface
        self.text = text
        self.textSecondary = textSecondary
        self.border = border
        self.error = error
        self.success = success
    }
}

/// What the host app offers for the tokens a theme leaves unset. iOS has no app-wide colour
/// scheme: the app's tint is `primary`, and the system's semantic colours fill the rest.
@_spi(RxScaleInternal)
public struct RxHostColors: Equatable {
    public var primary: Color
    public var onPrimary: Color
    public var background: Color
    public var surface: Color
    public var text: Color
    public var textSecondary: Color
    public var border: Color
    public var error: Color

    public init(
        primary: Color,
        onPrimary: Color,
        background: Color,
        surface: Color,
        text: Color,
        textSecondary: Color,
        border: Color,
        error: Color
    ) {
        self.primary = primary
        self.onPrimary = onPrimary
        self.background = background
        self.surface = surface
        self.text = text
        self.textSecondary = textSecondary
        self.border = border
        self.error = error
    }

    /// The app's `tint` as `primary` and the system colours, which follow light and dark mode by
    /// themselves. `onPrimary` is white; the resolution uses it only when it cannot read the
    /// tint to pick black or white.
    public static func system(tint: Color = .accentColor) -> RxHostColors {
        #if os(iOS)
        return RxHostColors(
            primary: tint,
            onPrimary: onColorWhite,
            background: Color(uiColor: .systemBackground),
            surface: Color(uiColor: .secondarySystemBackground),
            text: Color(uiColor: .label),
            textSecondary: Color(uiColor: .secondaryLabel),
            border: Color(uiColor: .separator),
            error: Color(uiColor: .systemRed)
        )
        #elseif os(macOS)
        return RxHostColors(
            primary: tint,
            onPrimary: onColorWhite,
            background: Color(nsColor: .windowBackgroundColor),
            surface: Color(nsColor: .controlBackgroundColor),
            text: Color(nsColor: .labelColor),
            textSecondary: Color(nsColor: .secondaryLabelColor),
            border: Color(nsColor: .separatorColor),
            error: Color(nsColor: .systemRed)
        )
        #else
        return RxHostColors(
            primary: tint,
            onPrimary: onColorWhite,
            background: .white,
            surface: .white,
            text: .black,
            textSecondary: .gray,
            border: .gray,
            error: .red
        )
        #endif
    }
}

extension Color {
    /// A colour from `0xRRGGBB` in sRGB.
    init(rxRGB hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

/// The system has no success colour; these are the SDK's own.
let successLight = Color(rxRGB: 0x2E7D32)
let successDark = Color(rxRGB: 0x81C995)

/// WCAG AA for normal text.
let minTextContrast = 4.5

/// Black and white, the only colours the SDK picks for text on `primary`.
let onColorBlack = Color(rxRGB: 0x000000)
let onColorWhite = Color(rxRGB: 0xFFFFFF)

/// A colour token of `RxResolvedColors`, named as in the contrast pairs.
enum RxColorToken: String, CaseIterable {
    case primary
    case onPrimary
    case background
    case surface
    case text
    case textSecondary
    case border
    case error
    case success
}

/// The resolved colours, and the tokens whose colour comes from the app's `RxTheme`.
struct RxThemeResolution: Equatable {
    var colors: RxResolvedColors
    var customTokens: Set<RxColorToken>
}

/// Resolves `theme` for light or dark mode. A token the theme leaves unset comes from `host`.
/// Without dark colours, dark mode keeps the brand's `primary` and `onPrimary` and takes
/// everything else from `host`. An unset `onPrimary` is black or white, whichever has the higher
/// contrast with the resolved `primary` (the theme's or the app's tint); `components` reads that
/// colour, and when it cannot, the host's `onPrimary` is used.
func resolveTheme(
    theme: RxTheme,
    host: RxHostColors,
    darkTheme: Bool,
    components: (Color) -> RxRGBA?
) -> RxThemeResolution {
    let set: RxColors? = darkTheme ? theme.darkColors : theme.colors
    let brand: RxColors? = (darkTheme && theme.darkColors == nil) ? theme.colors : nil
    var custom: Set<RxColorToken> = []
    func pick(_ token: RxColorToken, _ value: Color?, _ fallback: Color) -> Color {
        guard let value = value else {
            return fallback
        }
        custom.insert(token)
        return value
    }
    let primary = pick(.primary, set?.primary ?? brand?.primary, host.primary)
    let onPrimary: Color
    if let chosen = set?.onPrimary ?? brand?.onPrimary {
        onPrimary = pick(.onPrimary, chosen, host.onPrimary)
    } else {
        onPrimary = readableOn(primary, components: components) ?? host.onPrimary
    }
    let colors = RxResolvedColors(
        primary: primary,
        onPrimary: onPrimary,
        background: pick(.background, set?.background, host.background),
        surface: pick(.surface, set?.surface, host.surface),
        text: pick(.text, set?.text, host.text),
        textSecondary: pick(.textSecondary, set?.textSecondary, host.textSecondary),
        border: pick(.border, set?.border, host.border),
        error: pick(.error, set?.error, host.error),
        success: pick(.success, set?.success, darkTheme ? successDark : successLight)
    )
    return RxThemeResolution(colors: colors, customTokens: custom)
}

/// The colours of `resolveTheme(theme:host:darkTheme:components:)`.
func resolveColors(
    theme: RxTheme,
    host: RxHostColors,
    darkTheme: Bool,
    components: (Color) -> RxRGBA?
) -> RxResolvedColors {
    resolveTheme(theme: theme, host: host, darkTheme: darkTheme, components: components).colors
}

/// Black or white, whichever has the higher contrast on `background`; `nil` when `components`
/// cannot read it.
func readableOn(_ background: Color, components: (Color) -> RxRGBA?) -> Color? {
    guard let behind = components(background) else {
        return nil
    }
    let black = contrastRatio(RxRGBA(red: 0, green: 0, blue: 0), behind)
    let white = contrastRatio(RxRGBA(red: 1, green: 1, blue: 1), behind)
    return black > white ? onColorBlack : onColorWhite
}

extension RxResolvedColors {
    func color(_ token: RxColorToken) -> Color {
        switch token {
        case .primary: return primary
        case .onPrimary: return onPrimary
        case .background: return background
        case .surface: return surface
        case .text: return text
        case .textSecondary: return textSecondary
        case .border: return border
        case .error: return error
        case .success: return success
        }
    }
}

/// A colour as sRGB components from 0 to 1.
struct RxRGBA: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// `0xAARRGGBB`, as Android colour ints write it.
    init(argb: UInt32) {
        self.init(
            red: Double((argb >> 16) & 0xFF) / 255,
            green: Double((argb >> 8) & 0xFF) / 255,
            blue: Double(argb & 0xFF) / 255,
            alpha: Double((argb >> 24) & 0xFF) / 255
        )
    }
}

/// A text colour on a background colour whose WCAG contrast ratio is below 4.5:1.
struct RxLowContrast: Equatable {
    var pair: String
    var ratio: Double
}

/// The text/background pairs the SDK's screens draw, as (text token, background token).
let textPairs: [(text: RxColorToken, background: RxColorToken)] = [
    (.text, .background),
    (.text, .surface),
    (.textSecondary, .background),
    (.textSecondary, .surface),
    (.onPrimary, .primary),
    (.error, .background),
]

/// The pairs below 4.5:1, as `"<text token>/<background token>"`. Only pairs with at least one
/// colour from the app's theme are measured: the system's and the SDK's own colours never warn.
/// `components` turns a colour into sRGB components; a pair whose colours it cannot read is
/// skipped.
func lowContrastPairs(_ resolution: RxThemeResolution, components: (Color) -> RxRGBA?) -> [RxLowContrast] {
    var findings: [RxLowContrast] = []
    for pair in textPairs {
        guard resolution.customTokens.contains(pair.text) || resolution.customTokens.contains(pair.background) else {
            continue
        }
        guard
            let text = components(resolution.colors.color(pair.text)),
            let background = components(resolution.colors.color(pair.background))
        else {
            continue
        }
        let ratio = contrastRatio(text, background)
        if ratio < minTextContrast {
            findings.append(RxLowContrast(pair: "\(pair.text.rawValue)/\(pair.background.rawValue)", ratio: ratio))
        }
    }
    return findings
}

/// Logs one `theme_low_contrast` warning per pair of `lowContrastPairs`, with the pair and its
/// ratio, only in debug builds.
func warnOnLowContrast(
    _ resolution: RxThemeResolution,
    debug: Bool,
    logger: RxLogger?,
    components: (Color) -> RxRGBA?
) {
    guard debug, let logger = logger else {
        return
    }
    for finding in lowContrastPairs(resolution, components: components) {
        let ratio = String(format: "%.2f", finding.ratio)
        logger.log(RxLogEvent(
            name: "theme_low_contrast",
            level: .warning,
            attributes: ["pair": finding.pair, "ratio": ratio]
        ))
    }
}

/// WCAG 2 contrast ratio of `foreground` drawn over `background`. A translucent foreground is
/// blended over the background first; the background is taken as opaque.
func contrastRatio(_ foreground: RxRGBA, _ background: RxRGBA) -> Double {
    let alpha = foreground.alpha
    func blend(_ front: Double, _ back: Double) -> Double {
        front * alpha + back * (1 - alpha)
    }
    let text = relativeLuminance(
        blend(foreground.red, background.red),
        blend(foreground.green, background.green),
        blend(foreground.blue, background.blue)
    )
    let behind = relativeLuminance(background.red, background.green, background.blue)
    return (max(text, behind) + 0.05) / (min(text, behind) + 0.05)
}

private func relativeLuminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
    func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
}

import SwiftUI

/// Colours, logo and font of the SDK's screens. Everything is optional: an unset `primary`
/// comes from your app's tint, the other colours from the system colours, and the font is the
/// system font.
public struct RxTheme {
    /// Colours in light mode, and in dark mode when `darkColors` is not set. In that case dark
    /// mode keeps `RxColors.primary` and `RxColors.onPrimary` and takes the other colours from
    /// the system's dark colours.
    public var colors: RxColors?

    /// Colours in dark mode.
    public var darkColors: RxColors?

    public var logo: RxLogo?

    public var font: RxFont?

    public init(colors: RxColors? = nil, darkColors: RxColors? = nil, logo: RxLogo? = nil, font: RxFont? = nil) {
        self.colors = colors
        self.darkColors = darkColors
        self.logo = logo
        self.font = font
    }
}

/// Colour tokens. Only `primary` is required. An unset `onPrimary` is black or white, whichever
/// has the higher contrast with `primary`; every other token left `nil` comes from the system.
///
/// In debug builds the SDK logs a `theme_low_contrast` event when a text colour has less than
/// 4.5:1 contrast with the colour behind it and at least one of the two is set here.
public struct RxColors: Equatable {
    public var primary: Color
    public var onPrimary: Color?
    public var background: Color?
    public var surface: Color?
    public var text: Color?
    public var textSecondary: Color?
    public var border: Color?
    public var error: Color?
    public var success: Color?

    public init(
        primary: Color,
        onPrimary: Color? = nil,
        background: Color? = nil,
        surface: Color? = nil,
        text: Color? = nil,
        textSecondary: Color? = nil,
        border: Color? = nil,
        error: Color? = nil,
        success: Color? = nil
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

/// Your logo, with the label VoiceOver reads.
public struct RxLogo {
    public var image: Image
    public var accessibilityLabel: String

    public init(image: Image, accessibilityLabel: String) {
        self.image = image
        self.accessibilityLabel = accessibilityLabel
    }
}

/// One font family in three weights, by the PostScript names of fonts your app bundles.
public struct RxFont: Equatable, Sendable {
    public var regular: String
    public var medium: String
    public var bold: String

    public init(regular: String, medium: String, bold: String) {
        self.regular = regular
        self.medium = medium
        self.bold = bold
    }
}

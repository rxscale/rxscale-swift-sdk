import SwiftUI
@_spi(RxScaleInternal) import RxScaleCore

#if DEBUG
let isDebugBuild = true
#else
let isDebugBuild = false
#endif

private struct RxScaleColorsKey: EnvironmentKey {
    static var defaultValue: RxResolvedColors {
        resolveColors(theme: RxTheme(), host: .system(), darkTheme: false) { color in
            platformComponents(of: color, darkTheme: false)
        }
    }
}

private struct RxScaleLogoKey: EnvironmentKey {
    static var defaultValue: RxLogo? {
        nil
    }
}

private struct RxScaleFontKey: EnvironmentKey {
    static var defaultValue: RxFont? {
        nil
    }
}

extension EnvironmentValues {
    /// The resolved colours inside `rxScaleTheme(_:)`.
    @_spi(RxScaleInternal)
    public var rxScaleColors: RxResolvedColors {
        get { self[RxScaleColorsKey.self] }
        set { self[RxScaleColorsKey.self] = newValue }
    }

    /// The app's logo inside `rxScaleTheme(_:)`.
    @_spi(RxScaleInternal)
    public var rxScaleLogo: RxLogo? {
        get { self[RxScaleLogoKey.self] }
        set { self[RxScaleLogoKey.self] = newValue }
    }

    /// The app's font inside `rxScaleTheme(_:)`; `nil` means the system font.
    @_spi(RxScaleInternal)
    public var rxScaleFont: RxFont? {
        get { self[RxScaleFontKey.self] }
        set { self[RxScaleFontKey.self] = newValue }
    }
}

extension View {
    /// Applies the app's `RxTheme` to the SDK's screens: unset colours come from `tint` and the
    /// system colours, and the content sees the result in `rxScaleColors`, `rxScaleLogo` and
    /// `rxScaleFont`. In debug builds, text/background pairs below 4.5:1 contrast are reported to
    /// the configured logger when at least one of their colours comes from the app's theme; the
    /// system's colours never warn.
    @_spi(RxScaleInternal)
    public func rxScaleTheme(_ rx: RxScale, tint: Color = .accentColor) -> some View {
        modifier(RxScaleThemeModifier(theme: rx.configuration.theme, logger: rx.configuration.logger, tint: tint))
    }
}

private struct RxContrastCheck: Equatable {
    let resolution: RxThemeResolution
    let darkTheme: Bool
}

private struct RxScaleThemeModifier: ViewModifier {
    let theme: RxTheme
    let logger: RxLogger?
    let tint: Color

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let darkTheme = colorScheme == .dark
        let resolution = resolveTheme(theme: theme, host: .system(tint: tint), darkTheme: darkTheme) { color in
            platformComponents(of: color, darkTheme: darkTheme)
        }
        let logger = self.logger
        return content
            .environment(\.rxScaleColors, resolution.colors)
            .environment(\.rxScaleLogo, theme.logo)
            .environment(\.rxScaleFont, theme.font)
            .tint(resolution.colors.primary)
            .task(id: RxContrastCheck(resolution: resolution, darkTheme: darkTheme)) {
                warnOnLowContrast(resolution, debug: isDebugBuild, logger: logger) { color in
                    platformComponents(of: color, darkTheme: darkTheme)
                }
            }
    }
}

import SwiftUI

#if os(iOS)
import UIKit

/// The sRGB components of `color` in light or dark mode; `nil` when the system cannot convert it.
func platformComponents(of color: Color, darkTheme: Bool) -> RxRGBA? {
    let traits = UITraitCollection(userInterfaceStyle: darkTheme ? .dark : .light)
    let resolved = UIColor(color).resolvedColor(with: traits)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
        return nil
    }
    return clamped(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
}
#elseif os(macOS)
import AppKit

/// The sRGB components of `color` in the current appearance; `nil` when the system cannot
/// convert it. Light and dark are not told apart on macOS.
func platformComponents(of color: Color, darkTheme: Bool) -> RxRGBA? {
    guard let converted = NSColor(color).usingColorSpace(.sRGB) else {
        return nil
    }
    return clamped(
        red: Double(converted.redComponent),
        green: Double(converted.greenComponent),
        blue: Double(converted.blueComponent),
        alpha: Double(converted.alphaComponent)
    )
}
#else
func platformComponents(of color: Color, darkTheme: Bool) -> RxRGBA? {
    nil
}
#endif

/// Extended sRGB can leave 0...1; contrast is measured on the displayable range.
private func clamped(red: Double, green: Double, blue: Double, alpha: Double) -> RxRGBA {
    func unit(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
    return RxRGBA(red: unit(red), green: unit(green), blue: unit(blue), alpha: unit(alpha))
}

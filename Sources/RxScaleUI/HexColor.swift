import SwiftUI

/// `color` as `#RRGGBB`, or `#RRGGBBAA` when it is translucent, in light or dark mode: the notation
/// the questionnaire page takes. `nil` when the system cannot read the colour's components.
@_spi(RxScaleInternal)
public func rxHexColor(_ color: Color, darkTheme: Bool) -> String? {
    platformComponents(of: color, darkTheme: darkTheme).map(hexColor)
}

private let hexDigits = Array("0123456789ABCDEF")

/// `rgba` as `#RRGGBB`, with `AA` after it only when it is not opaque.
func hexColor(_ rgba: RxRGBA) -> String {
    func byte(_ component: Double) -> Int {
        Int((min(max(component, 0), 1) * 255).rounded())
    }
    func hex(_ value: Int) -> String {
        String([hexDigits[value >> 4], hexDigits[value & 0x0F]])
    }
    let rgb = "#" + hex(byte(rgba.red)) + hex(byte(rgba.green)) + hex(byte(rgba.blue))
    let alpha = byte(rgba.alpha)
    return alpha == 255 ? rgb : rgb + hex(alpha)
}

import UIKit

extension UIColor {
    /// Builds a color from an Android-style `#RRGGBB` literal.
    convenience init(hexRGB: UInt32, alpha: CGFloat = 1.0) {
        self.init(red: CGFloat((hexRGB >> 16) & 0xFF) / 255.0,
                  green: CGFloat((hexRGB >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(hexRGB & 0xFF) / 255.0,
                  alpha: alpha)
    }

    /// Builds a color from an Android-style `#AARRGGBB` literal (e.g. `0x1A78CCCC`).
    convenience init(hexARGB: UInt32) {
        self.init(red: CGFloat((hexARGB >> 16) & 0xFF) / 255.0,
                  green: CGFloat((hexARGB >> 8) & 0xFF) / 255.0,
                  blue: CGFloat(hexARGB & 0xFF) / 255.0,
                  alpha: CGFloat((hexARGB >> 24) & 0xFF) / 255.0)
    }
}

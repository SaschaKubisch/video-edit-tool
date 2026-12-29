import SwiftUI

/// Colours and spacing of the design brief (app/DESIGN.md).
enum Theme {
    static let window = Color(hex: 0x1C1C1E)
    static let panel = Color(hex: 0x232326)
    static let viewer = Color(hex: 0x141416)
    static let line = Color(hex: 0x3A3A3E)
    static let text = Color(hex: 0xE6E6E8)
    static let secondary = Color(hex: 0x9A9AA0)
    static let accent = Color(hex: 0x3D84F7)
    static let error = Color(hex: 0xFF6961)
    static let warning = Color(hex: 0x4A3A12)

    static let listWidth: CGFloat = 300
    static let chatWidth: CGFloat = 280
    static let timelineHeight: CGFloat = 200
    static let space: CGFloat = 8
    static let padding: CGFloat = 12
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }
}

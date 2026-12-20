import SwiftUI

/// The app's colours. One dark look everywhere: a video app is mostly used with the lights down.
enum Theme {
    static let background = Color(hex: 0x0B0C0F)
    static let panel = Color(hex: 0x101216)
    static let card = Color(hex: 0x191B21)
    static let cardHigh = Color(hex: 0x23262E)
    static let stroke = Color(hex: 0x2A2D36)
    static let text = Color(hex: 0xF4F4F6)
    static let dim = Color(hex: 0xA0A4AE)
    static let faint = Color(hex: 0x6C7180)
    static let accent = Color(hex: 0xFF7A45)
    static let live = Color(hex: 0xFF4757)
    static let gold = Color(hex: 0xFFC53D)
    static let error = Color(hex: 0xFF7B72)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

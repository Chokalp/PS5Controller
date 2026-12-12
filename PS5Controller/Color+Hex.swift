import SwiftUI

extension Color {
    /// The menu's accent colour.
    static let hackCyan = Color(red: 0x5A / 255.0, green: 0xB4 / 255.0, blue: 0xFF / 255.0)

    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

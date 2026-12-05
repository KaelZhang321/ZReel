import SwiftUI

enum ZReelTheme {
    static let void = Color(hex: "#090A0D")
    static let surface = Color(hex: "#12141B")
    static let cartridge = Color(hex: "#161922")
    static let tungsten = Color(hex: "#E8A849")
    static let doubanGreen = Color(hex: "#39C573")
    static let dolbySilver = Color(hex: "#E4E8F0")
    static let textPrimary = Color(hex: "#F4F5F7")
    static let textSecondary = Color(hex: "#9CA3B5")
    static let textMuted = Color(hex: "#61697C")
    static let hairline = Color.white.opacity(0.09)
    static let hairlineHi = Color.white.opacity(0.18)
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        switch cleaned.count {
        case 6:
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        default:
            r = 0.91; g = 0.66; b = 0.29
        }
        self.init(red: r, green: g, blue: b)
    }
}

struct SprocketStrip: View {
    var body: some View {
        GeometryReader { geo in
            let count = max(1, Int(geo.size.width / 22))
            HStack(spacing: 12) {
                ForEach(0..<count, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.white.opacity(0.11))
                        .frame(width: 10, height: 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 4)
    }
}

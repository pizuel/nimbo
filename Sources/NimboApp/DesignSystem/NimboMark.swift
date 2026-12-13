import SwiftUI

/// Small Nimbo logo (navy tile with an orange square), drawn in code so it stays sharp at any size.
struct NimboMark: View {
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
            .fill(Color(red: 0x10 / 255, green: 0x2A / 255, blue: 0x48 / 255))
            .overlay {
                Rectangle()
                    .fill(Color(red: 0xEF / 255, green: 0x6C / 255, blue: 0x4A / 255))
                    .frame(width: size * 0.3125, height: size * 0.3125)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

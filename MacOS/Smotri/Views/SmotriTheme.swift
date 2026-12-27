import SwiftUI

/// Layout values transcribed from the AniLibrix Vue/Vuetify renderer.
/// Source: pavloniym/anilibrix (MIT), master dfb96174.
enum SmotriTheme {
    static let background = Color(red: 0.071, green: 0.071, blue: 0.071)
    static let surface = Color(white: 0.118)
    static let button = Color(white: 0.149)
    static let muted = Color(white: 0.62)
    static let accent = Color(red: 179 / 255, green: 33 / 255, blue: 33 / 255)
    static let catalogPoster = CGSize(width: 160, height: 240)
    static let releaseAvatar: CGFloat = 220
    static let playerInset: CGFloat = 32
    static let playerDrawerWidth: CGFloat = 400
    static let playerControlSize: CGFloat = 48
    static let playerControlSpacing: CGFloat = 8
    static let playerPlaySize: CGFloat = 90
    static let playerSpeeds: [Float] = [2, 1.75, 1.5, 1.25, 1, 0.75, 0.5]
    static func playbackFraction(_ value: Double, maximum: Double) -> Double {
        guard value.isFinite, maximum.isFinite, maximum > 0 else { return 0 }
        return min(max(value / maximum, 0), 1)
    }
    static func playbackValue(_ fraction: Double, maximum: Double) -> Double {
        guard fraction.isFinite, maximum.isFinite, maximum > 0 else { return 0 }
        return min(max(fraction, 0), 1) * maximum
    }
    static let toolbarHeight: CGFloat = 64
    static func sideInset(_ width: CGFloat) -> CGFloat { width * 0.05 }
    static func carouselPoster(_ size: CGSize) -> CGSize {
        CGSize(width: max(175, size.width * 0.145), height: max(250, size.height * 0.345))
    }
}

struct LibrixButtonStyle: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(filled ? SmotriTheme.button : .clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .fill(.white.opacity(configuration.isPressed ? 0.16 : 0))
            }
    }
}

struct LibrixIconButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.white.opacity(isEnabled ? 1 : 0.30))
            .frame(width: size, height: size)
            .contentShape(Circle())
            .background(.white.opacity(configuration.isPressed ? 0.18 : 0), in: Circle())
    }
}


/// Original Material Design icon silhouettes from the same MDI release as AniLibrix.
struct LibrixIcon: View {
    let name: String
    var size: CGFloat = 24

    var body: some View {
        Image("mdi-" + name)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

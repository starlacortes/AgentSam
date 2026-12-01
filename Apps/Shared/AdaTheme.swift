import SwiftUI

/// Ada's colors, matching the web app (dark only).
enum AdaTheme {
    static let background = Color(red: 10 / 255, green: 16 / 255, blue: 13 / 255)
    static let gold = Color(red: 226 / 255, green: 200 / 255, blue: 140 / 255)
    static let deepGreen = Color(red: 23 / 255, green: 58 / 255, blue: 36 / 255)
}

/// The gold "A" tile, as in the web app's top bar.
struct AdaMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
                    .fill(LinearGradient(colors: [AdaTheme.deepGreen, Color(red: 10 / 255, green: 31 / 255, blue: 21 / 255)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("A")
                    .font(.system(size: side * 0.62, weight: .bold))
                    .foregroundStyle(AdaTheme.gold)
            }
            .frame(width: side, height: side)
        }
        .accessibilityHidden(true)
    }
}

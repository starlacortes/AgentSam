import SwiftUI

/// First launch: how should Ada open? Voice chat is picked already; one tap on Continue keeps it.
/// The choice is saved and can be changed later in the account menu (Start Ada with).
struct StartScreenChoiceView: View {
    @State private var selection: StartScreen = .voice
    let choose: (StartScreen) -> Void

    static let options: [StartScreen] = [.voice, .newChat]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 14) {
                    AdaMark(size: 56)
                        .accessibilityHidden(true)
                    Text("How should Ada open?")
                        .font(AdaFont.title2)
                        .foregroundStyle(AdaTheme.bright)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("Pick what you see each time you open the app.")
                        .font(.callout)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 36)

                VStack(spacing: 12) {
                    ForEach(Self.options) { option in
                        StartScreenOption(screen: option, selected: selection == option) {
                            selection = option
                        }
                    }
                }

                VStack(spacing: 12) {
                    Button {
                        choose(selection)
                    } label: {
                        Text(selection == .voice ? "Start talking" : "Start a chat")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .accessibilityIdentifier("startScreen.continue")

                    Text("You can change this any time in the account menu, under Start Ada with.")
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.dim)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AdaTheme.background.ignoresSafeArea())
        .sensoryFeedback(.selection, trigger: selection)
        .interactiveDismissDisabled()
    }
}

private struct StartScreenOption: View {
    let screen: StartScreen
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: screen.systemImage)
                    .font(.title2)
                    .foregroundStyle(selected ? AdaTheme.accent : AdaTheme.gold2)
                    .frame(width: 34)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(screen.title)
                            .font(AdaFont.headline)
                            .foregroundStyle(AdaTheme.bright)
                        if screen == .voice {
                            Text("Recommended")
                                .font(AdaFont.kicker)
                                .tracking(0.6)
                                .foregroundStyle(AdaTheme.gold2)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(AdaTheme.gold.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(screen.detail)
                        .font(.subheadline)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? AdaTheme.accent : AdaTheme.dim)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? AdaTheme.accent.opacity(0.08) : AdaTheme.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? AdaTheme.accent.opacity(0.55) : AdaTheme.line, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("startScreen.\(screen.rawValue)")
    }
}

#Preview {
    StartScreenChoiceView { _ in }
        .preferredColorScheme(.dark)
}

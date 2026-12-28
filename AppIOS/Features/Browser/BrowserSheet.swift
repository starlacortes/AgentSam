import SwiftUI
import WebKit

/// Ada's browser as a sheet over the chat. It rises halfway when Ada starts browsing, so the chat stays
/// in view and usable above it, and goes full height to take over. The status strip says what Ada is
/// doing and who is in control; the big buttons below the picture change it.
struct BrowserSheet: View {
    @Bindable var model: BrowserModel
    @Binding var detent: PresentationDetent
    @State private var confirmErase = false
    @State private var confirmSignOut = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                BrowserStatusStrip(glance: model.glance)
                if let countdown = model.countdown {
                    countdownBar(countdown)
                }
                if let error = model.errorMessage {
                    ChatNoticeBar(kind: .error, message: error, dismiss: { model.dismissError() })
                        .padding(.horizontal, -12)
                }
                ForEach(model.approvals) { action in
                    ActionCardView(action: action, busy: model.decidingAction) { approve in
                        Task { await model.decide(action, approve: approve) }
                    }
                }
                BrowserScreen(model: model)
                if model.personDrives, model.phase == .live {
                    typeBar
                }
                controls
                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 24)
            .frame(maxWidth: AdaTheme.readingWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AdaTheme.background)
        .confirmationDialog(browserText("Sign out of every site in Ada’s browser?"), isPresented: $confirmErase, titleVisibility: .visible) {
            Button(browserText("Erase sign-ins"), role: .destructive) { Task { await model.eraseSignIns() } }
            Button(browserText("Cancel"), role: .cancel) {}
        } message: {
            Text(browserText("Ada’s browser forgets every saved sign-in and opens a fresh window."))
        }
        .confirmationDialog(browserText("Sign this iPhone out of the live window?"), isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button(browserText("Sign out of the live window"), role: .destructive) { Task { await model.signOutOfLiveWindow() } }
            Button(browserText("Cancel"), role: .cancel) {}
        } message: {
            Text(browserText("You’ll need your Ada password to watch again. Ada keeps working either way."))
        }
        // Haptics: a warning when Ada needs a yes, a firm tap when control changes, success when she's done.
        .sensoryFeedback(trigger: model.glance.kind) { old, new in
            switch new {
            case .approval: .warning
            case .person where old != .person: .impact(weight: .medium)
            case .adaWorking where old == .person || old == .paused: .impact(weight: .light)
            case .done: .success
            case .disconnected where old != .disconnected: .error
            default: nil
            }
        }
        .onChange(of: model.control) { _, control in
            // Taking over needs room for fingers: the sheet goes full height.
            if control == .person { detent = .large } else { typing = false }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "macwindow")
                .font(.body.weight(.semibold))
                .foregroundStyle(AdaTheme.gold2)
                .accessibilityHidden(true)
            Text(browserText("Ada’s browser"))
                .font(AdaFont.title3)
                .foregroundStyle(AdaTheme.bright)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                detent = detent == .large ? BrowserDock.halfDetent : .large
            } label: {
                Image(systemName: detent == .large ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(detent == .large ? browserText("Show the chat") : browserText("Fill the screen with the browser"))
            .accessibilityIdentifier("browser.size")
            Button { model.close() } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(AdaTheme.panel2, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(browserText("Fold away Ada’s browser"))
            .accessibilityHint(browserText("Ada keeps working. The strip at the top of the chat opens it again."))
            .accessibilityIdentifier("browser.close")
        }
        .foregroundStyle(AdaTheme.secondaryText)
    }

    private func countdownBar(_ seconds: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { countdownText(seconds); Spacer(minLength: 4); countdownButtons }
            VStack(alignment: .leading, spacing: 8) { countdownText(seconds); HStack(spacing: 10) { countdownButtons } }
        }
        .padding(12)
        .background(AdaTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser.countdown")
    }

    private func countdownText(_ seconds: Int) -> some View {
        Label {
            Text(browserText("Folding away in \(max(seconds, 0)) s"))
                .monospacedDigit()
        } icon: {
            Image(systemName: "timer")
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(AdaTheme.accent2)
    }

    @ViewBuilder private var countdownButtons: some View {
        Button(browserText("Keep open")) { model.keepOpen() }
            .buttonStyle(AdaSecondaryButtonStyle())
            .accessibilityIdentifier("browser.keepOpen")
        Button(browserText("Close now")) { model.close() }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AdaTheme.secondaryText)
            .frame(minHeight: 44)
    }

    private var typeBar: some View {
        HStack(spacing: 10) {
            TextField(browserText("Type into the page"), text: $model.typedText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($typing)
                .onSubmit { model.sendTyped(); typing = true }
                .adaField(focused: typing)
                .accessibilityLabel(browserText("Text to type in the browser"))
                .accessibilityHint(browserText("Send with nothing typed presses Enter."))
                .accessibilityIdentifier("browser.type")
            Button {
                model.sendTyped()
            } label: {
                Image(systemName: model.typedText.isEmpty ? "return" : "arrow.up")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(AdaTheme.onAccent)
                    .frame(width: 50, height: 50)
                    .background(AdaTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityLabel(model.typedText.isEmpty ? browserText("Press Enter") : browserText("Type it"))
            .accessibilityIdentifier("browser.send")
        }
    }

    @ViewBuilder private var controls: some View {
        if model.drivable {
            VStack(spacing: 10) {
                if model.control == .person {
                    Button { Task { await model.setControl(.ada) } } label: {
                        Label(browserText("Hand back to Ada"), systemImage: "arrow.uturn.left.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .accessibilityHint(browserText("Ada carries on from where you leave the page."))
                    .accessibilityIdentifier("browser.handBack")
                } else {
                    Button { Task { await model.setControl(.person) } } label: {
                        Label(browserText("Take over"), systemImage: "hand.point.up.left.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .accessibilityHint(browserText("Ada stops using the browser until you hand it back. Use it to sign in to a site."))
                    .accessibilityIdentifier("browser.takeOver")
                }
                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                    if model.control == .ada {
                        Button { Task { await model.setControl(.paused) } } label: {
                            Label(browserText("Pause Ada"), systemImage: "pause.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(BrowserBigButtonStyle())
                        .accessibilityIdentifier("browser.pause")
                    } else if model.control == .paused {
                        Button { Task { await model.setControl(.ada) } } label: {
                            Label(browserText("Resume"), systemImage: "play.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(BrowserBigButtonStyle())
                        .accessibilityIdentifier("browser.resume")
                    }
                    stopButton
                }
            }
            .disabled(model.isChangingControl)
        } else {
            stopButton
        }
    }

    private var stopButton: some View {
        Button { Task { await model.stopBrowser() } } label: {
            Label(browserText("Stop browser"), systemImage: "stop.fill").frame(maxWidth: .infinity)
        }
        .buttonStyle(BrowserBigButtonStyle(destructive: true))
        .disabled(model.isStopping)
        .accessibilityHint(browserText("Closes Ada’s browser. It starts again the next time she needs it."))
        .accessibilityIdentifier("browser.stop")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $model.autoOpenEnabled) {
                Text(browserText("Open by itself when Ada uses it"))
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.ink)
            }
            .tint(AdaTheme.accent)
            .accessibilityIdentifier("browser.autoOpen")
            Text(model.drivable
                 ? browserText("Ada uses this window herself and you see every step. To sign in to a site, tap Take over, sign in, then Hand back: Ada never types passwords. Signing in, submitting forms, paying, sending and deleting always ask you first.")
                 : browserText("A window for the public web. You are in control; Ada cannot use it yet. It stops by itself when nobody is watching."))
                .font(.footnote)
                .foregroundStyle(AdaTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { footerLinks }
                VStack(alignment: .leading, spacing: 4) { footerLinks }
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder private var footerLinks: some View {
        if model.drivable {
            Button(browserText("Erase sign-ins")) { confirmErase = true }
                .disabled(model.isChangingControl)
                .accessibilityIdentifier("browser.erase")
        }
        Button(browserText("Sign out of the live window")) { confirmSignOut = true }
            .accessibilityIdentifier("browser.signOut")
    }
}

/// Large outlined buttons for Pause, Resume and Stop: 50 points tall, full width, easy to hit.
struct BrowserBigButtonStyle: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let color = destructive ? AdaTheme.danger : AdaTheme.ink
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(isEnabled ? color : AdaTheme.dim)
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(AdaTheme.panel2.opacity(configuration.isPressed ? 0.6 : 1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(destructive ? AdaTheme.danger.opacity(0.4) : AdaTheme.line2, lineWidth: 1))
    }
}

/// The picture area: the live page, or what stands in for it while starting, signing in or disconnected.
struct BrowserScreen: View {
    @Bindable var model: BrowserModel

    var body: some View {
        if model.phase == .signIn {
            // The sign-in needs more room than the picture's shape gives on a phone.
            BrowserSignInCard(model: model)
                .background(alignment: .topLeading) {
                    // The page stays in the window so its sign-in keeps running at full speed.
                    if let viewer = model.viewer as? BrowserViewer {
                        BrowserWebView(webView: viewer.webView).frame(width: 2, height: 2).opacity(0.01).accessibilityHidden(true)
                    }
                }
        } else {
            picture
        }
    }

    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AdaTheme.deep)
            if let viewer = model.viewer as? BrowserViewer {
                BrowserWebView(webView: viewer.webView)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .opacity(model.phase == .live ? 1 : 0)
                    .allowsHitTesting(model.phase == .live && model.personDrives)
            } else if model.phase == .live {
                BrowserPagePlaceholder()
            }
            overlay
        }
        .aspectRatio(16 / 10, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(frameColor, lineWidth: model.control == .person && model.phase == .live ? 2 : 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(browserText("Live picture of Ada’s browser"))
        .accessibilityIdentifier("browser.screen")
    }

    private var frameColor: Color {
        if model.phase == .live, model.control == .person { return AdaTheme.gold2.opacity(0.8) }
        return AdaTheme.line2
    }

    @ViewBuilder private var overlay: some View {
        switch model.phase {
        case .starting, .connecting, .closed:
            VStack(spacing: 10) {
                ProgressView().tint(AdaTheme.accent)
                Text(model.phase == .connecting ? browserText("Connecting…") : browserText("Starting the browser…"))
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.secondaryText)
            }
            .accessibilityElement(children: .combine)
        case .signIn:
            EmptyView()
        case .ended(let message):
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(AdaTheme.danger)
                    .accessibilityHidden(true)
                Text(message ?? browserText("The live window is not connected."))
                    .font(.subheadline)
                    .foregroundStyle(AdaTheme.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button(browserText("Reconnect")) { model.reconnect() }
                    .buttonStyle(AdaSecondaryButtonStyle())
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("browser.reconnect")
            }
            .padding(16)
        case .live:
            if model.personDrives {
                EmptyView()
            } else {
                // A quiet hint that the picture is for watching: taking over makes it touchable.
                Label(browserText("Watching"), systemImage: "eye")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AdaTheme.ink)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(8)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The web view that draws the live picture.
struct BrowserWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Stands in for the live page in screenshots and previews: a sketch of a web page.
struct BrowserPagePlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.18)).frame(width: 7, height: 7) }
                RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.1)).frame(height: 14).padding(.leading, 8)
            }
            .padding(10)
            .background(Color(hex: 0x1C2621))
            VStack(alignment: .leading, spacing: 9) {
                RoundedRectangle(cornerRadius: 4).fill(Color(hex: 0x2F6FEB).opacity(0.85)).frame(width: 120, height: 14)
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.75)).frame(height: 10)
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.55)).frame(width: 200, height: 8)
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.08)).frame(height: 58) }
                }
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.4)).frame(height: 8)
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.4)).frame(width: 160, height: 8)
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(hex: 0xF5F7F6))
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
    }
}

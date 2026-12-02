import SwiftUI

/// The whole app: Ada's web app full screen, with a small screen to choose the server and one for when it can't be reached.
struct AdaRootView: View {
    @ObservedObject var model: AdaModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            AdaTheme.background.ignoresSafeArea()
            if model.serverURL != nil {
                // Keep the keyboard out of the way but let the page run under the notch and home bar.
                AdaWebView(model: model).ignoresSafeArea(.container)
            }
            if model.serverURL != nil, !model.hasLoaded, model.loadError == nil, !model.isChoosingServer {
                SplashView().transition(.opacity)
            }
            if let error = model.loadError, model.serverURL != nil, !model.isChoosingServer {
                UnreachableView(model: model, message: error)
            }
            if model.serverURL == nil || model.isChoosingServer {
                ServerSetupView(model: model)
            }
        }
        .overlay(alignment: .top) {
            LoadingBar(progress: model.progress, active: model.isLoading && model.hasLoaded)
        }
        .animation(.easeOut(duration: 0.25), value: model.hasLoaded)
        .onChange(of: scenePhase) { phase in
            if phase == .active { model.returnedToApp() }
        }
        // The share extension opens the app this way after saving what was shared.
        .onOpenURL { _ in model.deliverShares() }
        .preferredColorScheme(.dark)
        .tint(AdaTheme.gold)
    }
}

/// Shown while Ada's page is first loading, instead of a blank screen.
struct SplashView: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            AdaTheme.background.ignoresSafeArea()
            AdaMark()
                .frame(width: 64, height: 64)
                .opacity(pulse ? 1 : 0.5)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

/// A thin gold line at the top while a page loads.
struct LoadingBar: View {
    let progress: Double
    let active: Bool

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(AdaTheme.gold)
                .frame(width: proxy.size.width * max(0.05, min(progress, 1)), height: 2)
                .opacity(active ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: progress)
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

struct ServerSetupView: View {
    @ObservedObject var model: AdaModel
    @State private var text = ""
    @State private var invalid = false

    var body: some View {
        VStack(spacing: 18) {
            AdaMark().frame(width: 72, height: 72)
            Text("Connect to Ada").font(.title2.weight(.semibold))
            Text("Enter the address of your Ada server.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            TextField("ada.example.com", text: $text)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .onSubmit(connect)
                .onAppear { text = model.serverURL?.absoluteString ?? "" }
            if invalid {
                Text("That doesn't look like a server address. Use one that starts with https://.")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button(action: connect) {
                Text("Connect").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            if model.serverURL != nil {
                Button("Cancel") { model.isChoosingServer = false }
            }
        }
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AdaTheme.background)
    }

    private func connect() {
        invalid = !model.submitServer(text)
    }
}

struct UnreachableView: View {
    @ObservedObject var model: AdaModel
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            AdaMark().frame(width: 56, height: 56)
            Text("Can't reach Ada").font(.title3.weight(.semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again") { model.reload() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button("Change server") { model.askForServer() }
        }
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AdaTheme.background)
    }
}

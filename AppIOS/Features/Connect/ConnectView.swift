import SwiftUI

struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var serverURL = ""
    @State private var token = ""
    @FocusState private var focusedField: Field?

    private enum Field {
        case server
        case token
    }

    private var isValidating: Bool { model.state == .validating }
    private var errorMessage: String? {
        if case let .failed(message, _) = model.state { return message }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    AdaBrand()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Your assistant, wherever you are.")
                            .font(AdaFont.title2)
                            .foregroundStyle(AdaTheme.bright)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Connect to your Ada server with a personal app token. Your conversations and work stay on your server.")
                            .font(.body)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Server URL")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AdaTheme.ink)
                            TextField("ada.example.com", text: $serverURL)
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.next)
                                .focused($focusedField, equals: .server)
                                .onSubmit { focusedField = .token }
                                .adaField(focused: focusedField == .server)
                                .accessibilityIdentifier("connection.serverURL")
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Personal app token")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AdaTheme.ink)
                            SecureField(model.hasSavedToken ? "Saved on this iPhone" : "asam_…", text: $token)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.go)
                                .focused($focusedField, equals: .token)
                                .onSubmit(connect)
                                .adaField(focused: focusedField == .token)
                                .accessibilityIdentifier("connection.token")
                        }

                        Text("In Ada on the web, open Account → App tokens and create a token for this iPhone. You can revoke it there at any time.")
                            .font(.footnote)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(20)
                    .adaCard()

                    if let errorMessage {
                        AdaErrorMessage(message: errorMessage)
                    }

                    Button(action: connect) {
                        HStack(spacing: 10) {
                            if isValidating { ProgressView().controlSize(.small).tint(AdaTheme.dim) }
                            Text(isValidating ? "Connecting…" : "Connect to Ada")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(AdaPrimaryButtonStyle())
                    .disabled(isValidating)
                    .accessibilityIdentifier("connection.connect")
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 32)
                .frame(maxWidth: 540)
                .frame(maxWidth: .infinity)
            }
            .background(AdaTheme.background)
            .scrollDismissesKeyboard(.interactively)
            .navigationBarHidden(true)
            .onAppear {
                if serverURL.isEmpty { serverURL = model.savedServerURL ?? "" }
            }
        }
    }

    private func connect() {
        guard !isValidating else { return }
        focusedField = nil
        Task { await model.connect(rawURL: serverURL, rawToken: token) }
    }
}

#Preview {
    ConnectView()
        .environment(AppModel())
}

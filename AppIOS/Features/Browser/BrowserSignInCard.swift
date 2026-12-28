import SwiftUI

/// The one-time sign-in for the live picture. The server streams Ada's browser only to a signed-in
/// browser session, never to an app token, so the first watch asks for the Ada password once. The
/// password goes straight to the server's sign-in and is not kept; the session lasts 14 days.
struct BrowserSignInCard: View {
    @Bindable var model: BrowserModel
    @State private var password = ""
    @FocusState private var field: Field?

    private enum Field { case email, password }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AdaTheme.gold2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(browserText("Sign in once to watch live"))
                        .font(.headline)
                        .foregroundStyle(AdaTheme.bright)
                        .accessibilityAddTraits(.isHeader)
                    Text(browserText("Whoever holds the live picture sees everything in it, so it needs your Ada password rather than the app token. This iPhone stays signed in for 14 days."))
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField(browserText("Email"), text: $model.signInEmail)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($field, equals: .email)
                .onSubmit { field = .password }
                .adaField(focused: field == .email)
                .accessibilityIdentifier("browser.signIn.email")
            SecureField(browserText("Ada password"), text: $password)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($field, equals: .password)
                .onSubmit(submit)
                .adaField(focused: field == .password)
                .accessibilityIdentifier("browser.signIn.password")
            if let problem = model.signInError {
                AdaErrorMessage(message: problem)
            }
            Button(action: submit) {
                HStack(spacing: 8) {
                    if model.isSigningIn { ProgressView().tint(AdaTheme.onAccent) }
                    Text(browserText("Sign in and watch"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(AdaPrimaryButtonStyle())
            .disabled(model.isSigningIn || password.isEmpty || model.signInEmail.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityIdentifier("browser.signIn.submit")
            Text(browserText("You can still pause, take over or stop Ada with the buttons below without signing in."))
                .font(.caption)
                .foregroundStyle(AdaTheme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .adaCard(cornerRadius: 14)
        .sensoryFeedback(.error, trigger: model.signInError) { _, new in new != nil }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        let typed = password
        Task {
            await model.signIn(password: typed)
            // Clear the field once it has been used, whether or not it worked.
            password = ""
        }
    }
}

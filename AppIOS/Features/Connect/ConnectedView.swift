import SwiftUI

/// Milestone 1 destination. Milestone 2 replaces this with the conversation list.
struct ConnectedView: View {
    @Environment(AppModel.self) private var model
    let me: Me

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(AdaTheme.accent)
                            .accessibilityHidden(true)
                        Text("Connected to Ada")
                            .font(.title2.bold())
                        Text("Your server and account are ready. Conversations arrive in the next milestone.")
                            .foregroundStyle(AdaTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
                }

                Section("Connection") {
                    LabeledContent("Account", value: me.name)
                    LabeledContent("Role", value: me.role.displayName)
                    if let host = model.connectedServerURL?.host {
                        LabeledContent("Server", value: host)
                    }
                }

                Section {
                    Button("Sign out", role: .destructive) { model.signOut() }
                        .accessibilityIdentifier("connection.signOut")
                } footer: {
                    Text("Signing out removes the token from this iPhone. Revoke it in Ada's web Account page to invalidate it on the server.")
                }
            }
            .navigationTitle("Ada")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

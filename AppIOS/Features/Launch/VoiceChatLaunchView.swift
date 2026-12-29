import SwiftUI

/// Talk to Ada: makes a new chat and opens it straight into voice mode. If voice mode closes before
/// anything was said, the chat is deleted again, so no empty chat is left behind.
struct VoiceChatLaunchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var conversation: Conversation?
    @State private var errorMessage: String?
    @State private var creating = false

    let projectName: String
    let client: any AdaAPIClientProtocol
    let authenticationFailed: () -> Void
    let replyCompleted: () async -> Void

    var body: some View {
        Group {
            if let conversation {
                ConversationView(
                    conversationID: conversation.id,
                    client: client,
                    authenticationFailed: authenticationFailed,
                    replyCompleted: replyCompleted,
                    opensVoice: true,
                    voiceClosed: { empty in voiceClosed(conversation, empty: empty) }
                )
            } else if let errorMessage {
                VStack(spacing: 16) {
                    AdaErrorMessage(message: errorMessage)
                    Button("Try again") { Task { await create() } }
                        .buttonStyle(AdaSecondaryButtonStyle())
                        .accessibilityIdentifier("voiceLaunch.retry")
                }
                .padding(24)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AdaTheme.background)
            } else {
                ProgressView("Starting voice chat…")
                    .foregroundStyle(AdaTheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AdaTheme.background)
                    .accessibilityIdentifier("voiceLaunch.starting")
            }
        }
        .task { if conversation == nil { await create() } }
    }

    private func create() async {
        guard !creating else { return }
        creating = true
        errorMessage = nil
        defer { creating = false }
        do {
            conversation = try await client.createConversation(projectName: projectName)
        } catch let error as AdaAPIError where error == .invalidCredentials {
            authenticationFailed()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func voiceClosed(_ conversation: Conversation, empty: Bool) {
        // Something was said: the list picks up the chat with its new title.
        guard empty else {
            Task { await replyCompleted() }
            return
        }
        Task {
            try? await (client as? any ChatListAPI)?.deleteConversation(id: conversation.id)
            dismiss()
        }
    }
}

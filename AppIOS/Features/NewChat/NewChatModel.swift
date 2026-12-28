import Foundation
import Observation

/// A chat that exists only on this iPhone until its first message is sent. Nothing is saved on the
/// server before then, so opening New chat and backing out leaves no empty chat behind.
@MainActor
@Observable
final class NewChatModel {
    var draft = ""
    var projectName: String
    private(set) var digest: ContextDigest?
    private(set) var cards: [PromptCard] = []
    private(set) var cardsLoaded = false
    private(set) var isSending = false
    /// The digest line being marked done or removed.
    private(set) var digestBusy: UUID?
    var errorMessage: String?
    /// Set once the first message went: the screen becomes that chat.
    private(set) var started: Conversation?

    /// The most cards the empty chat shows; the rest are a tap away in the prompt cards list.
    static let shownCards = 6

    private let client: any AdaAPIClientProtocol
    private let extras: (any ChatListAPI)?
    private let authenticationFailed: () -> Void

    init(
        projectName: String = "Personal",
        client: any AdaAPIClientProtocol,
        extras: (any ChatListAPI)?,
        authenticationFailed: @escaping () -> Void = {}
    ) {
        self.projectName = ChatGrouping.projectName(projectName)
        self.client = client
        self.extras = extras
        self.authenticationFailed = authenticationFailed
    }

    var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSending && started == nil
    }

    var shownCards: [PromptCard] { Array(cards.prefix(Self.shownCards)) }

    /// Loads the digest and prompt cards. Either can fail quietly: the chat works without them.
    func load() async {
        guard let extras else {
            cardsLoaded = true
            return
        }
        async let loadedDigest = try? extras.digest()
        async let loadedCards = try? extras.promptCards()
        if let value = await loadedDigest { digest = value.isEmpty ? nil : value }
        if let value = await loadedCards { cards = value }
        cardsLoaded = true
    }

    /// Puts a starter in the composer without sending it, so the person can finish the sentence.
    func useStarter(_ text: String) {
        draft = text
    }

    /// Creates the chat in its project and sends the first message. If the message doesn't go,
    /// the just-made chat is deleted again so no empty chat is left on the server.
    @discardableResult
    func send() async -> Conversation? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending, started == nil else { return nil }
        isSending = true
        errorMessage = nil
        defer { isSending = false }
        var created: Conversation?
        do {
            let conversation = try await client.createConversation(projectName: projectName)
            created = conversation
            let sent = try await client.sendMessage(draft, conversationID: conversation.id, timeZone: TimeZone.current.identifier)
            started = sent
            return sent
        } catch {
            if let created { try? await extras?.deleteConversation(id: created.id) }
            if let apiError = error as? AdaAPIError, apiError == .invalidCredentials {
                authenticationFailed()
            } else if !(error is CancellationError) {
                errorMessage = error.localizedDescription
            }
            return nil
        }
    }

    // MARK: Digest

    func closeLoop(_ item: ContextDigest.Item) async {
        await changeDigest(item.id) { try await $0.closeDigestLoop(id: item.id) }
    }

    func removeDecision(_ item: ContextDigest.Item) async {
        await changeDigest(item.id) { try await $0.removeDigestItem(id: item.id) }
    }

    private func changeDigest(_ id: UUID, _ change: (any ChatListAPI) async throws -> ContextDigest) async {
        guard let extras, digestBusy == nil else { return }
        digestBusy = id
        defer { digestBusy = nil }
        do {
            let updated = try await change(extras)
            digest = updated.isEmpty ? nil : updated
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Prompt cards

    @discardableResult
    func saveCard(id: UUID?, title: String, text: String) async -> Bool {
        guard let extras else { return false }
        do {
            let card = try await extras.savePromptCard(id: id, title: title, text: text)
            if let index = cards.firstIndex(where: { $0.id == card.id }) {
                cards[index] = card
            } else {
                cards.append(card)
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteCard(_ card: PromptCard) async {
        guard let extras else { return }
        let index = cards.firstIndex { $0.id == card.id }
        cards.removeAll { $0.id == card.id }
        do {
            try await extras.deletePromptCard(id: card.id)
        } catch {
            if let index { cards.insert(card, at: min(index, cards.count)) }
            errorMessage = error.localizedDescription
        }
    }
}

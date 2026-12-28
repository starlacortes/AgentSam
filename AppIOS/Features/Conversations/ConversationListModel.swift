import Foundation
import Observation

@MainActor
@Observable
final class ConversationListModel {
    struct ProjectGroup: Identifiable, Equatable {
        var id: String { projectName }
        let projectName: String
        let conversations: [ConversationSummary]
    }

    private(set) var conversations: [ConversationSummary] = []
    private(set) var isLoading = false
    private(set) var isCreating = false
    var errorMessage: String?

    private let client: any AdaAPIClientProtocol
    private var authenticationFailed: () -> Void
    private var generation = 0

    init(
        client: any AdaAPIClientProtocol,
        authenticationFailed: @escaping () -> Void = {}
    ) {
        self.client = client
        self.authenticationFailed = authenticationFailed
    }

    var groups: [ProjectGroup] { Self.group(conversations) }

    func setAuthenticationFailedHandler(_ handler: @escaping () -> Void) {
        authenticationFailed = handler
    }

    func refresh() async {
        guard !isLoading else { return }
        generation += 1
        let currentGeneration = generation
        isLoading = true
        errorMessage = nil
        defer {
            if currentGeneration == generation { isLoading = false }
        }
        do {
            let result = try await client.conversations()
            guard currentGeneration == generation, !Task.isCancelled else { return }
            conversations = result.filter { $0.archivedAt == nil }
        } catch is CancellationError {
            return
        } catch let error as AdaAPIError {
            guard currentGeneration == generation else { return }
            if error == .invalidCredentials {
                authenticationFailed()
            } else {
                errorMessage = error.localizedDescription
            }
        } catch {
            guard currentGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Puts a chat in the list or updates it there, such as after a rename, a restore or a first message.
    func upsert(_ summary: ConversationSummary) {
        guard summary.archivedAt == nil else {
            remove(id: summary.id)
            return
        }
        if let index = conversations.firstIndex(where: { $0.id == summary.id }) {
            conversations[index] = summary
        } else {
            conversations.append(summary)
        }
        conversations.sort { $0.updatedAt > $1.updatedAt }
    }

    /// Takes a chat out of the list, such as when it is archived or deleted. Returns it, for undo.
    @discardableResult
    func remove(id: UUID) -> ConversationSummary? {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return nil }
        return conversations.remove(at: index)
    }

    func createConversation(projectName: String = "Personal") async -> Conversation? {
        guard !isCreating else { return nil }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            let conversation = try await client.createConversation(projectName: projectName)
            conversations.removeAll { $0.id == conversation.id }
            conversations.insert(conversation.summary, at: 0)
            return conversation
        } catch is CancellationError {
            return nil
        } catch let error as AdaAPIError {
            if error == .invalidCredentials {
                authenticationFailed()
            } else {
                errorMessage = error.localizedDescription
            }
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    static func group(_ conversations: [ConversationSummary]) -> [ProjectGroup] {
        var order: [String] = []
        var grouped: [String: [ConversationSummary]] = [:]
        for conversation in conversations {
            if grouped[conversation.projectName] == nil { order.append(conversation.projectName) }
            grouped[conversation.projectName, default: []].append(conversation)
        }
        return order.map { ProjectGroup(projectName: $0, conversations: grouped[$0] ?? []) }
    }
}

extension Conversation {
    var summary: ConversationSummary {
        ConversationSummary(
            id: id,
            title: title,
            projectName: projectName,
            updatedAt: updatedAt,
            running: running,
            archivedAt: archivedAt
        )
    }
}

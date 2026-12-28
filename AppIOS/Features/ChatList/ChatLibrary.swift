import Foundation
import Observation

/// The chat list's housekeeping: archive with undo, the archived list and how long it is kept,
/// rename, delete, and which chats are unread. The active list itself stays in `ConversationListModel`.
@MainActor
@Observable
final class ChatLibrary {
    /// A short note at the bottom of the list: a chat just archived (with Undo) or something that failed.
    struct Notice: Equatable, Identifiable {
        enum Kind: Equatable {
            case archived(ConversationSummary)
            case restored
            case deleted
            case failed
        }

        let id = UUID()
        let kind: Kind
        let message: String

        var canUndo: Bool {
            if case .archived = kind { return true }
            return false
        }
    }

    private(set) var archived: [ConversationSummary] = []
    private(set) var archivedLoaded = false
    private(set) var isLoadingArchived = false
    private(set) var archivedError: String?
    private(set) var settings: ArchiveSettings?
    private(set) var notice: Notice?
    /// A chat waiting for the person to choose how long archives are kept, the first time they archive.
    var pendingArchive: ConversationSummary?
    /// Bumped when read marks change, so rows redraw their unread dot.
    private(set) var readVersion = 0
    /// Chats with an archive, rename or delete in flight, so their rows can't be acted on twice.
    private(set) var busy: Set<UUID> = []

    let readState: ChatReadState
    private let api: (any ChatListAPI)?
    private let authenticationFailed: () -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private var noticeTask: Task<Void, Never>?

    /// True when the server client can archive, rename and delete. Fakes in older tests may not.
    var canManage: Bool { api != nil }

    init(
        api: (any ChatListAPI)?,
        readState: ChatReadState? = nil,
        authenticationFailed: @escaping () -> Void = {},
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.readState = readState ?? ChatReadState()
        self.authenticationFailed = authenticationFailed
        self.sleep = sleep
    }

    // MARK: Read marks

    func isUnread(_ conversation: ConversationSummary) -> Bool {
        _ = readVersion
        return readState.isUnread(conversation)
    }

    func markSeen(_ id: UUID, at date: Date = Date()) {
        readState.markSeen(id, at: date)
        readVersion += 1
    }

    func markUnread(_ id: UUID) {
        readState.markUnread(id)
        readVersion += 1
    }

    // MARK: Archive

    /// Archives straight away, or first asks how long archives are kept if the person never chose.
    func requestArchive(_ conversation: ConversationSummary, from list: ConversationListModel) async {
        guard let api, !busy.contains(conversation.id) else { return }
        if settings == nil {
            settings = try? await api.archiveSettings()
        }
        if settings?.configured == false {
            pendingArchive = conversation
            return
        }
        await archive(conversation, from: list)
    }

    /// The answer to the first-archive question: saves the choice, then archives the waiting chat.
    func chooseRetention(_ days: Int?, for conversation: ConversationSummary, list: ConversationListModel) async {
        guard let api else { return }
        pendingArchive = nil
        do {
            settings = try await api.saveArchiveSettings(retentionDays: days)
        } catch {
            fail(error)
            return
        }
        await archive(conversation, from: list)
    }

    func archive(_ conversation: ConversationSummary, from list: ConversationListModel) async {
        guard let api, !busy.contains(conversation.id) else { return }
        busy.insert(conversation.id)
        defer { busy.remove(conversation.id) }
        // Leave the list at once; put it back if the server says no.
        list.remove(id: conversation.id)
        do {
            let result = try await api.archiveConversation(id: conversation.id)
            let summary = result.summary
            archived.removeAll { $0.id == summary.id }
            archived.insert(summary, at: 0)
            show(.archived(summary), String(localized: "Chat archived"))
        } catch {
            list.upsert(conversation)
            fail(error)
        }
    }

    /// Undo on the "Chat archived" note.
    func undoArchive(into list: ConversationListModel) async {
        guard case .archived(let summary) = notice?.kind else { return }
        clearNotice()
        await restore(summary, into: list, announce: false)
    }

    func restore(_ conversation: ConversationSummary, into list: ConversationListModel, announce: Bool = true) async {
        guard let api, !busy.contains(conversation.id) else { return }
        busy.insert(conversation.id)
        defer { busy.remove(conversation.id) }
        let index = archived.firstIndex { $0.id == conversation.id }
        archived.removeAll { $0.id == conversation.id }
        do {
            let result = try await api.restoreConversation(id: conversation.id)
            list.upsert(result.summary)
            if announce { show(.restored, String(localized: "Chat restored")) }
        } catch {
            if let index { archived.insert(conversation, at: min(index, archived.count)) }
            fail(error)
        }
    }

    func loadArchived() async {
        guard let api, !isLoadingArchived else { return }
        isLoadingArchived = true
        archivedError = nil
        defer { isLoadingArchived = false }
        do {
            archived = try await api.archivedConversations()
            settings = (try? await api.archiveSettings()) ?? settings
            archivedLoaded = true
        } catch is CancellationError {
            return
        } catch let error as AdaAPIError where error == .invalidCredentials {
            authenticationFailed()
        } catch {
            archivedError = error.localizedDescription
        }
    }

    func setRetention(_ days: Int?) async {
        guard let api else { return }
        do {
            settings = try await api.saveArchiveSettings(retentionDays: days)
            // A shorter time may have deleted some; the server sweeps when the archive is listed.
            if let list = try? await api.archivedConversations() { archived = list }
        } catch {
            fail(error)
        }
    }

    // MARK: Rename and delete

    @discardableResult
    func rename(_ conversation: ConversationSummary, to title: String, in list: ConversationListModel) async -> Bool {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, !clean.isEmpty, clean != conversation.title, !busy.contains(conversation.id) else { return false }
        busy.insert(conversation.id)
        defer { busy.remove(conversation.id) }
        do {
            let result = try await api.renameConversation(id: conversation.id, title: clean)
            var summary = result.summary
            // A rename isn't news: keep the chat where it was in the list.
            summary.updatedAt = conversation.updatedAt
            if summary.archivedAt == nil {
                list.upsert(summary)
            } else if let index = archived.firstIndex(where: { $0.id == summary.id }) {
                archived[index] = summary
            }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    @discardableResult
    func delete(_ conversation: ConversationSummary, from list: ConversationListModel) async -> Bool {
        guard let api, !busy.contains(conversation.id) else { return false }
        busy.insert(conversation.id)
        defer { busy.remove(conversation.id) }
        do {
            try await api.deleteConversation(id: conversation.id)
            list.remove(id: conversation.id)
            archived.removeAll { $0.id == conversation.id }
            readState.forget(conversation.id)
            show(.deleted, String(localized: "Chat deleted"))
            return true
        } catch {
            fail(error)
            return false
        }
    }

    // MARK: Notices

    func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        notice = nil
    }

    private func show(_ kind: Notice.Kind, _ message: String) {
        let notice = Notice(kind: kind, message: message)
        self.notice = notice
        noticeTask?.cancel()
        // Long enough to reach Undo with VoiceOver; errors stay a little longer.
        let seconds = kind == .failed ? 8 : 6
        noticeTask = Task { [weak self, sleep] in
            try? await sleep(.seconds(seconds))
            guard !Task.isCancelled, let self, self.notice?.id == notice.id else { return }
            self.notice = nil
        }
    }

    private func fail(_ error: Error) {
        if let apiError = error as? AdaAPIError, apiError == .invalidCredentials {
            authenticationFailed()
            return
        }
        if error is CancellationError { return }
        show(.failed, error.localizedDescription)
    }
}

import Foundation
import Observation

@MainActor
@Observable
final class ConversationModel {
    private(set) var conversation: Conversation?
    private(set) var isLoading = false
    private(set) var isSending = false
    private(set) var isStopping = false
    private(set) var isRefreshing = false
    var draft = ""
    var errorMessage: String?
    /// True when `errorMessage` is about a message that didn't send, so Try again sends it again.
    private(set) var errorIsFailedSend = false
    /// Files and photos that go with the next message from the composer.
    private(set) var attachments: [PendingAttachment] = []
    /// Set while the composer holds something shared from another app; cleared once it is sent.
    private(set) var shareID: String?
    /// Attachments already uploaded, by attachment id, so a failed send doesn't upload them twice.
    private var uploaded: [String: (isPhoto: Bool, id: String)] = [:]

    let conversationID: UUID
    private let client: any AdaAPIClientProtocol
    private let authenticationFailed: () -> Void
    private let replyCompleted: () async -> Void
    private let shareSent: (String) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void

    private var generation = 0
    private var active = false
    private var pollTask: Task<Void, Never>?
    private var refreshAfterInFlight = false
    private var consecutiveRefreshFailures = 0

    init(
        conversationID: UUID,
        client: any AdaAPIClientProtocol,
        authenticationFailed: @escaping () -> Void = {},
        replyCompleted: @escaping () async -> Void = {},
        share: IncomingShare? = nil,
        shareSent: @escaping (String) -> Void = { _ in },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.conversationID = conversationID
        self.client = client
        self.authenticationFailed = authenticationFailed
        self.replyCompleted = replyCompleted
        self.shareSent = shareSent
        self.sleep = sleep
        if let share {
            draft = share.text
            attachments = share.attachments
            shareID = share.id
        }
    }

    var canSend: Bool {
        (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
            && !isSending
            && conversation != nil
            && conversation?.running == false
    }

    func removeAttachment(id: String) {
        attachments.removeAll { $0.id == id }
        uploaded[id] = nil
    }

    static func pollDelay(for conversation: Conversation) -> Duration? {
        guard let message = conversation.messages.last(where: { $0.status == .running }) else { return nil }
        return message.text.isEmpty ? .milliseconds(900) : .milliseconds(250)
    }

    func start() async {
        active = true
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        await refresh(restartPolling: false)
    }

    func stop() {
        active = false
        generation += 1
        pollTask?.cancel()
        pollTask = nil
    }

    func didEnterBackground() {
        active = false
        generation += 1
        pollTask?.cancel()
        pollTask = nil
    }

    func didBecomeActive() async {
        active = true
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        await refresh(restartPolling: false)
    }

    func refresh() async {
        await refresh(restartPolling: true)
    }

    func send() async {
        await send(text: draft, clearMatchingDraft: true, withAttachments: true)
    }

    func sendQuickReply(_ text: String) async {
        await send(text: text, clearMatchingDraft: false, withAttachments: false)
    }

    /// The banner's Try again: resend the draft after a failed send, otherwise reload the conversation.
    func retryAfterError() async {
        if errorIsFailedSend, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty {
            await send()
        } else {
            errorMessage = nil
            errorIsFailedSend = false
            await refresh()
        }
    }

    func dismissError() {
        errorMessage = nil
        errorIsFailedSend = false
    }

    func stopReply() async {
        guard !isStopping, conversation?.running == true else { return }
        isStopping = true
        errorMessage = nil
        defer { isStopping = false }
        do {
            try await client.stopConversation(id: conversationID)
            guard !Task.isCancelled else { return }
            await refresh()
        } catch is CancellationError {
            return
        } catch {
            handle(error)
        }
    }

    private func send(text: String, clearMatchingDraft: Bool, withAttachments: Bool) async {
        let sending = withAttachments ? attachments : []
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !sending.isEmpty,
              !isSending,
              conversation != nil,
              conversation?.running == false else { return }
        let currentGeneration = generation
        isSending = true
        errorMessage = nil
        errorIsFailedSend = false
        defer { isSending = false }
        do {
            let result: Conversation
            if sending.isEmpty, shareID == nil || !withAttachments {
                result = try await client.sendMessage(text, conversationID: conversationID, timeZone: TimeZone.current.identifier)
            } else {
                var message = MessageAttachments(origin: shareID == nil ? nil : "share")
                for attachment in sending {
                    let done = try await upload(attachment)
                    if done.isPhoto { message.photoIDs.append(done.id) } else { message.fileIDs.append(done.id) }
                }
                result = try await client.sendMessage(
                    text,
                    conversationID: conversationID,
                    timeZone: TimeZone.current.identifier,
                    attachments: message
                )
            }
            guard currentGeneration == generation, result.id == conversationID, !Task.isCancelled else { return }
            if clearMatchingDraft, draft == text { draft = "" }
            if withAttachments {
                let sentIDs = Set(sending.map(\.id))
                attachments.removeAll { sentIDs.contains($0.id) }
                for id in sentIDs { uploaded[id] = nil }
                if let shareID {
                    self.shareID = nil
                    shareSent(shareID)
                }
            }
            replace(with: result)
        } catch let error as AdaAPIError {
            if case .conflict(let message) = error {
                errorMessage = message
                await refresh()
                errorMessage = message
            } else {
                handle(error)
                errorIsFailedSend = clearMatchingDraft && errorMessage != nil
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            errorIsFailedSend = clearMatchingDraft
        }
    }

    /// Uploads one attachment, or returns the id from an earlier try.
    private func upload(_ attachment: PendingAttachment) async throws -> (isPhoto: Bool, id: String) {
        if let done = uploaded[attachment.id] { return done }
        let data: Data
        do {
            data = try Data(contentsOf: attachment.fileURL)
        } catch {
            throw AdaAPIError.badRequest(String(localized: "\(attachment.name) couldn't be read. Remove it and try again."))
        }
        let id = attachment.isPhoto
            ? try await client.uploadPhoto(data, conversationID: conversationID)
            : try await client.uploadProjectFile(data, name: attachment.name, conversationID: conversationID)
        let done = (isPhoto: attachment.isPhoto, id: id)
        uploaded[attachment.id] = done
        return done
    }

    private func refresh(restartPolling: Bool) async {
        guard active else { return }
        guard !isRefreshing else {
            refreshAfterInFlight = true
            return
        }
        if restartPolling {
            pollTask?.cancel()
            pollTask = nil
        }
        let currentGeneration = generation
        if conversation == nil { isLoading = true }
        isRefreshing = true
        defer {
            isRefreshing = false
            isLoading = false
            if refreshAfterInFlight, active {
                refreshAfterInFlight = false
                Task { [weak self] in await self?.refresh() }
            }
        }
        do {
            let result = try await client.conversation(id: conversationID)
            guard active,
                  currentGeneration == generation,
                  result.id == conversationID,
                  !Task.isCancelled else { return }
            let wasRunning = conversation?.running == true
            consecutiveRefreshFailures = 0
            replace(with: result, schedulePoll: false)
            if wasRunning, !result.running { await replyCompleted() }
            schedulePollingIfNeeded()
        } catch is CancellationError {
            return
        } catch {
            guard active, currentGeneration == generation else { return }
            handle(error)
            if active, conversation?.running == true, (error as? AdaAPIError) != .invalidCredentials {
                consecutiveRefreshFailures = min(consecutiveRefreshFailures + 1, 3)
                let seconds = 1 << consecutiveRefreshFailures
                schedulePollingIfNeeded(overrideDelay: .seconds(seconds))
            }
        }
    }

    private func replace(with result: Conversation, schedulePoll: Bool = true) {
        conversation = result
        // A refresh that works doesn't hide a message that failed to send: the draft is still waiting.
        if !errorIsFailedSend { errorMessage = nil }
        if schedulePoll { schedulePollingIfNeeded() }
    }

    private func schedulePollingIfNeeded(overrideDelay: Duration? = nil) {
        guard active,
              pollTask == nil,
              let conversation,
              let delay = overrideDelay ?? Self.pollDelay(for: conversation) else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.sleep(delay)
                guard !Task.isCancelled else { return }
                self.pollTask = nil
                await self.refresh(restartPolling: false)
            } catch {
                self.pollTask = nil
            }
        }
    }

    private func handle(_ error: Error) {
        if let apiError = error as? AdaAPIError, apiError == .invalidCredentials {
            stop()
            authenticationFailed()
        } else {
            errorMessage = error.localizedDescription
        }
    }
}

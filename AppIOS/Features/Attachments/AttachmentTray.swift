import Foundation
import Observation

/// The photos and files waiting in the composer. Each one starts uploading as soon as it is added, so sending is
/// quick; a failed upload stays in the tray with Retry, and sending waits for anything still on its way.
@MainActor
@Observable
final class AttachmentTray {
    enum Phase: Equatable, Sendable {
        /// Not uploaded yet: things shared from another app go up when the message is sent.
        case waiting
        /// On its way; 0...1.
        case uploading(Double)
        /// Uploaded (or already in the project), ready to send.
        case ready
        case failed(String)
    }

    struct Item: Identifiable, Equatable, Sendable {
        var attachment: PendingAttachment
        var bytes: Int
        var phase: Phase
        /// The photo id or `project:<path>` once uploaded.
        var uploadedID: String?
        /// True for a file already in the project, attached again from the Files browser.
        var isExisting = false

        var id: String { attachment.id }
        var isPhoto: Bool { attachment.isPhoto }
    }

    /// Why something wasn't added, shown briefly above the composer.
    enum Refusal: Equatable, Sendable {
        case tooManyPhotos
        case tooManyFiles
        case tooLarge(String)
        case secret(String)
        case unreadable(String)
        case alreadyAttached(String)
        case nothingToPaste

        var message: String {
            switch self {
            case .tooManyPhotos: return String(localized: "Ada takes up to 4 photos with one message.")
            case .tooManyFiles: return String(localized: "Ada takes up to 5 files with one message.")
            case .tooLarge(let name): return String(localized: "\(name) is larger than 5 MB, so it wasn't added.")
            case .secret(let name): return String(localized: "\(name) looks like a key or password file, so it stays on your iPhone.")
            case .unreadable(let name): return String(localized: "\(name) couldn't be read. Remove it and try again.")
            case .alreadyAttached(let name): return String(localized: "\(name) is already attached.")
            case .nothingToPaste: return String(localized: "There's no photo or file to paste. Copy one first.")
            }
        }
    }

    private(set) var items: [Item] = []
    /// The latest thing that couldn't be added. Cleared by `dismissRefusal` or the next successful add.
    private(set) var refusal: Refusal?
    /// Counts additions, so the composer can tap the phone once per new attachment.
    private(set) var addedCount = 0
    /// Counts failed uploads, for the error haptic.
    private(set) var failureCount = 0

    let conversationID: UUID
    private let client: any AdaAPIClientProtocol
    private var tasks: [String: Task<Void, Never>] = [:]

    init(conversationID: UUID, client: any AdaAPIClientProtocol) {
        self.conversationID = conversationID
        self.client = client
        _ = Self.clearedOldStaging
    }

    /// Staged copies from an earlier run are cleared the first time a chat opens.
    private static let clearedOldStaging: Void = AttachmentStaging.clearOld()

    var attachments: [PendingAttachment] { items.map(\.attachment) }
    var isEmpty: Bool { items.isEmpty }
    var photoCount: Int { items.filter(\.isPhoto).count }
    var fileCount: Int { items.count - photoCount }
    var remainingPhotos: Int { max(0, AttachmentRules.maxPhotos - photoCount) }
    var remainingFiles: Int { max(0, AttachmentRules.maxFiles - fileCount) }
    var isUploading: Bool { items.contains { if case .uploading = $0.phase { return true } else { return false } } }

    /// Adds a photo or file. Returns false, and sets `refusal`, when Ada wouldn't take it.
    @discardableResult
    func add(_ attachment: PendingAttachment, uploadNow: Bool = true) -> Bool {
        if attachment.isPhoto ? remainingPhotos == 0 : remainingFiles == 0 {
            refusal = attachment.isPhoto ? .tooManyPhotos : .tooManyFiles
            return false
        }
        if AttachmentRules.isSensitive(attachment.name) {
            refusal = .secret(attachment.name)
            return false
        }
        let size = (try? attachment.fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        guard let size, size > 0 else {
            refusal = .unreadable(attachment.name)
            return false
        }
        guard size <= AttachmentRules.maxBytes else {
            refusal = .tooLarge(attachment.name)
            return false
        }
        var attachment = attachment
        if items.contains(where: { $0.id == attachment.id }) { attachment.id = "\(attachment.id)-\(UUID().uuidString)" }
        items.append(Item(attachment: attachment, bytes: size, phase: .waiting))
        refusal = nil
        addedCount += 1
        if uploadNow { startUpload(id: attachment.id) }
        return true
    }

    /// Attaches a file that is already in the chat's project, such as one picked in the Files browser. Nothing uploads.
    @discardableResult
    func addExisting(projectPath path: String, bytes: Int = 0) -> Bool {
        let fileID = "project:\(path)"
        let name = AttachmentRules.displayName(ofFileID: fileID)
        guard !items.contains(where: { $0.uploadedID == fileID }) else {
            refusal = .alreadyAttached(name)
            return false
        }
        guard remainingFiles > 0 else {
            refusal = .tooManyFiles
            return false
        }
        let placeholder = FileManager.default.temporaryDirectory.appendingPathComponent(AdaShareInbox.safeName(name))
        let attachment = PendingAttachment(id: fileID, name: name, type: AttachmentRules.mimeType(for: name), fileURL: placeholder)
        // A project picture still goes to Ada as a file here: she reads it from the project.
        var item = Item(attachment: attachment, bytes: bytes, phase: .ready, uploadedID: fileID, isExisting: true)
        if item.attachment.isPhoto { item.attachment.type = "application/octet-stream" }
        items.append(item)
        refusal = nil
        addedCount += 1
        return true
    }

    func remove(id: String) {
        tasks[id]?.cancel()
        tasks[id] = nil
        if let item = items.first(where: { $0.id == id }), !item.isExisting, item.attachment.fileURL.path.hasPrefix(AttachmentStaging.folder.path) {
            try? FileManager.default.removeItem(at: item.attachment.fileURL)
        }
        items.removeAll { $0.id == id }
    }

    func retry(id: String) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        switch item.phase {
        case .failed, .waiting: startUpload(id: id)
        default: break
        }
    }

    func dismissRefusal() { refusal = nil }

    func showRefusal(_ reason: Refusal) { refusal = reason }

    /// Uploads whatever isn't up yet, waits for uploads in flight, and returns the ids to send with the message.
    /// Throws the first upload error; anything that did upload stays uploaded for the next try.
    func uploadForSend() async throws -> (photoIDs: [String], fileIDs: [String]) {
        var photoIDs: [String] = []
        var fileIDs: [String] = []
        for id in items.map(\.id) {
            if let task = tasks[id] { await task.value }
            guard let item = items.first(where: { $0.id == id }) else { continue }
            let uploadedID: String
            if item.phase == .ready, let done = item.uploadedID {
                uploadedID = done
            } else {
                uploadedID = try await upload(id: id)
            }
            if item.isPhoto { photoIDs.append(uploadedID) } else { fileIDs.append(uploadedID) }
        }
        return (photoIDs, fileIDs)
    }

    /// Takes sent attachments out of the tray and deletes their staged copies.
    func removeSent(_ ids: Set<String>) {
        for id in ids { remove(id: id) }
    }

    // MARK: Uploading

    private func startUpload(id: String) {
        tasks[id]?.cancel()
        // Shows as uploading right away, before the task gets to run.
        update(id) { $0.phase = .uploading(0) }
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            _ = try? await self.upload(id: id)
            self.tasks[id] = nil
        }
    }

    private func upload(id: String) async throws -> String {
        guard let item = items.first(where: { $0.id == id }) else { throw CancellationError() }
        update(id) { $0.phase = .uploading(0) }
        do {
            let data: Data
            do {
                data = try Data(contentsOf: item.attachment.fileURL)
            } catch {
                throw AdaAPIError.badRequest(String(localized: "\(item.attachment.name) couldn't be read. Remove it and try again."))
            }
            let report: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor in self?.progress(id, value) }
            }
            let uploadedID: String
            if let progressClient = client as? any AttachmentProgressUploading {
                uploadedID = item.isPhoto
                    ? try await progressClient.uploadPhoto(data, conversationID: conversationID, progress: report)
                    : try await progressClient.uploadProjectFile(data, name: item.attachment.name, conversationID: conversationID, progress: report)
            } else {
                uploadedID = item.isPhoto
                    ? try await client.uploadPhoto(data, conversationID: conversationID)
                    : try await client.uploadProjectFile(data, name: item.attachment.name, conversationID: conversationID)
            }
            try Task.checkCancellation()
            update(id) {
                $0.phase = .ready
                $0.uploadedID = uploadedID
            }
            return uploadedID
        } catch is CancellationError {
            update(id) { $0.phase = .waiting }
            throw CancellationError()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            update(id) { $0.phase = .failed(message) }
            failureCount += 1
            throw error
        }
    }

    private func progress(_ id: String, _ value: Double) {
        guard let item = items.first(where: { $0.id == id }), case .uploading(let current) = item.phase, value > current else { return }
        update(id) { $0.phase = .uploading(value) }
    }

    private func update(_ id: String, _ change: (inout Item) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
}

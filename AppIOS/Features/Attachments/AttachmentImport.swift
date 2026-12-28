import Foundation
import UIKit
import UniformTypeIdentifiers

/// Where picked photos and files wait on the iPhone until they are sent. Each gets its own folder so two files
/// with the same name never overwrite each other, and the whole folder is cleared on launch.
enum AttachmentStaging {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AdaAttachments", isDirectory: true)

    static func write(_ data: Data, name: String) throws -> URL {
        let url = try newFolder().appendingPathComponent(AdaShareInbox.safeName(name))
        try data.write(to: url, options: .atomic)
        return url
    }

    static func copy(_ source: URL, name: String) throws -> URL {
        let url = try newFolder().appendingPathComponent(AdaShareInbox.safeName(name))
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    /// Deletes staged copies left from an earlier run.
    static func clearOld(olderThan age: TimeInterval = 24 * 60 * 60) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for entry in entries {
            let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) > age { try? manager.removeItem(at: entry) }
        }
    }

    private static func newFolder() throws -> URL {
        let url = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// One thing picked, pasted or dropped: something to attach, or the reason it can't be.
enum AttachmentImportResult: Sendable {
    case attachment(PendingAttachment)
    case refused(AttachmentTray.Refusal)
}

/// Turns what iOS hands over (photo data, a camera picture, files from Files, pasted or dropped items) into
/// attachments. Photos become small JPEGs, like the web app and the share extension make them.
enum AttachmentImporter {
    static func photo(data: Data, name: String) -> AttachmentImportResult {
        guard let jpeg = AdaPhotoShrinker.jpeg(from: data) else { return .refused(.unreadable(name)) }
        return stagePhoto(jpeg, name: name)
    }

    static func photo(image: UIImage, name: String) -> AttachmentImportResult {
        guard let full = image.jpegData(compressionQuality: 0.95), let jpeg = AdaPhotoShrinker.jpeg(from: full) else {
            return .refused(.unreadable(name))
        }
        return stagePhoto(jpeg, name: name)
    }

    /// A file from the Files picker. Pictures go to Ada as photos she can look at, like on the web.
    static func file(at url: URL) -> AttachmentImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return stageFile(at: url, name: url.lastPathComponent, typeID: nil)
    }

    /// Pasted or dropped items.
    static func load(_ providers: [NSItemProvider]) async -> [AttachmentImportResult] {
        var results: [AttachmentImportResult] = []
        for (index, provider) in providers.enumerated() {
            if let result = await load(provider, index: index) { results.append(result) }
        }
        return results
    }

    /// "Photo 1.jpg", "Photo 2.jpg"… for pictures that come without a name.
    static func photoName(_ number: Int) -> String {
        "\(String(localized: "Photo")) \(number).jpg"
    }

    // MARK: Private

    private static func stagePhoto(_ jpeg: Data, name: String) -> AttachmentImportResult {
        let base = (AdaShareInbox.safeName(name) as NSString).deletingPathExtension
        let jpegName = "\(base.isEmpty ? String(localized: "Photo") : base).jpg"
        guard jpeg.count <= AttachmentRules.maxBytes else { return .refused(.tooLarge(jpegName)) }
        guard let url = try? AttachmentStaging.write(jpeg, name: jpegName) else { return .refused(.unreadable(jpegName)) }
        return .attachment(PendingAttachment(id: UUID().uuidString, name: jpegName, type: "image/jpeg", fileURL: url))
    }

    private static func stageFile(at url: URL, name: String, typeID: String?) -> AttachmentImportResult {
        // Checked before the name is cleaned up, which would turn ".env" into "file".
        if AttachmentRules.isSensitive(name) { return .refused(.secret((name as NSString).lastPathComponent)) }
        let name = AdaShareInbox.safeName(name)
        let type = UTType(filenameExtension: url.pathExtension) ?? typeID.flatMap(UTType.init)
        if type?.conforms(to: .image) == true, let jpeg = AdaPhotoShrinker.jpeg(contentsOf: url) {
            return stagePhoto(jpeg, name: name)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size > 0 else { return .refused(.unreadable(name)) }
        guard size <= AttachmentRules.maxBytes else { return .refused(.tooLarge(name)) }
        guard let staged = try? AttachmentStaging.copy(url, name: name) else { return .refused(.unreadable(name)) }
        let mime = type?.preferredMIMEType ?? AttachmentRules.mimeType(for: name)
        // Only re-encoded JPEGs count as photos; any other picture type stays a file.
        return .attachment(PendingAttachment(id: UUID().uuidString, name: name, type: mime == "image/jpeg" ? "application/octet-stream" : mime, fileURL: staged))
    }

    private static func load(_ provider: NSItemProvider, index: Int) async -> AttachmentImportResult? {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let name = provider.suggestedName.map { "\($0).jpg" } ?? photoName(index + 1)
            let fromFile: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                    continuation.resume(returning: url.flatMap { AdaPhotoShrinker.jpeg(contentsOf: $0) })
                }
            }
            if let fromFile { return stagePhoto(fromFile, name: name) }
            let raw: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let raw { return photo(data: raw, name: name) }
        }
        // Text and web links belong in the message itself, not as attachments.
        let typeID = provider.registeredTypeIdentifiers.first { id in
            guard let type = UTType(id) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .plainText) && !type.conforms(to: .url)
        }
        guard let typeID else { return nil }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, _ in
                // The file only exists until this closure returns, so it is copied here.
                guard let url else { continuation.resume(returning: nil); return }
                var name = suggested ?? url.lastPathComponent
                if (name as NSString).pathExtension.isEmpty, let ext = UTType(typeID)?.preferredFilenameExtension { name += ".\(ext)" }
                continuation.resume(returning: stageFile(at: url, name: name, typeID: typeID))
            }
        }
    }
}

extension AttachmentTray {
    /// Adds what was imported, keeping the first reason anything was refused.
    func accept(_ results: [AttachmentImportResult]) {
        var firstRefusal: Refusal?
        for result in results {
            switch result {
            case .attachment(let attachment):
                if !add(attachment), firstRefusal == nil { firstRefusal = refusal }
            case .refused(let reason):
                if firstRefusal == nil { firstRefusal = reason }
            }
        }
        if let firstRefusal { showRefusal(firstRefusal) }
    }
}

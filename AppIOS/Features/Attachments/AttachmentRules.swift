import Foundation
import UniformTypeIdentifiers

/// What Ada accepts with one message. The same numbers as the web composer and the server.
enum AttachmentRules {
    /// Photos per message (`ConversationPhotoStore.maxPerMessage`).
    static let maxPhotos = 4
    /// Files per message (`ConversationEngine.maxAttachedFiles`, the web's `MAX_FILES`).
    static let maxFiles = AdaShareInbox.maxFiles
    /// Bytes per photo or file (the server's upload limit).
    static let maxBytes = AdaShareInbox.maxFileBytes

    /// Names the server refuses to store, so they never leave the phone (`ScopedFiles.isSensitive`).
    static func isSensitive(_ name: String) -> Bool {
        let lower = (name as NSString).lastPathComponent.lowercased()
        return lower.hasPrefix(".env") || lower.hasSuffix(".pem") || lower.hasSuffix(".key") || lower.hasSuffix(".p12") || lower == "keys.json"
    }

    /// "830 KB", "1.2 MB": a compact size for a chip, like the web's.
    static func sizeLabel(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// A short type label for a file chip, such as "PDF" or "CSV".
    static func badge(for name: String) -> String {
        let ext = (name as NSString).pathExtension
        return !ext.isEmpty && ext.count <= 4 ? ext.uppercased() : String(localized: "FILE", comment: "Badge on a file chip whose type is unknown")
    }

    /// The MIME type for a file name, or "" when unknown.
    static func mimeType(for name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? ""
    }

    /// True for file names that are pictures Ada can look at.
    static func isImageName(_ name: String) -> Bool {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    /// An SF Symbol for a file, by its name.
    static func systemImage(for name: String) -> String {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .spreadsheet) || ["csv", "tsv"].contains(type.preferredFilenameExtension ?? "") { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .html) || type.conforms(to: .sourceCode) || type.conforms(to: .json) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to: .text) { return "doc.text" }
        return "doc"
    }

    /// The name shown for an attached `project:<path>` file: its last path part.
    static func displayName(ofFileID id: String) -> String {
        let path = id.hasPrefix("project:") ? String(id.dropFirst("project:".count)) : id
        return (path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent
    }

    /// The folder part of a project path ("Reports/2026"), or nil at the top.
    static func folder(ofPath path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : folder
    }
}

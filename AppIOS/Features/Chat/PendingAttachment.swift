import Foundation

/// A file or photo waiting in the composer to go with the next message.
struct PendingAttachment: Identifiable, Equatable, Sendable {
    var id: String
    /// The name shown in the composer and given to Ada, such as "Invoice.pdf".
    var name: String
    /// A MIME type, such as "image/jpeg". Empty when unknown.
    var type: String
    /// Where the bytes are on this device.
    var fileURL: URL

    /// Photos go to Ada as pictures she can look at; everything else becomes a project file she can read.
    var isPhoto: Bool {
        ["image/jpeg", "image/png", "image/webp", "image/gif"].contains(type.lowercased())
    }

    var systemImage: String {
        if isPhoto { return "photo" }
        if type.hasPrefix("text/") { return "doc.text" }
        if type == "application/pdf" { return "doc.richtext" }
        return "doc"
    }
}

/// A share from another app's share sheet, opened as the first message of a new chat.
struct IncomingShare: Identifiable, Equatable, Sendable {
    var id: String
    var text: String
    var attachments: [PendingAttachment]

    init(id: String, text: String, attachments: [PendingAttachment]) {
        self.id = id
        self.text = text
        self.attachments = attachments
    }

    /// The share as the app sees it, or nil when none of it can be used.
    init?(_ share: AdaShareInbox.Share, inbox: AdaShareInbox) {
        var attachments: [PendingAttachment] = []
        for (index, file) in share.files.enumerated() {
            guard let url = inbox.url(of: file, in: share),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            attachments.append(PendingAttachment(id: "\(share.id)-\(index)", name: file.name, type: file.type, fileURL: url))
        }
        let text = share.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return nil }
        self.init(id: share.id, text: text, attachments: Array(attachments.prefix(AdaShareInbox.maxFiles)))
    }
}

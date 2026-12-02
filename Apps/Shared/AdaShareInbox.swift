import Foundation

/// Things shared to Ada from another app's share sheet, waiting for the app to hand them to Ada's page.
///
/// The share extension and the app are separate programs, so they meet in the App Group's shared folder:
/// the extension writes one folder per share (the files plus `share.json`), the app reads it, passes it to the
/// web page as composer attachments, and deletes the folder once the page says it has them.
/// Kept free of UI so the extension, the app and the tests can all use it.
struct AdaShareInbox {
    /// What one share holds. Files are named inside the share's own folder.
    struct Share: Codable, Equatable {
        struct File: Codable, Equatable {
            /// The name shown in Ada, such as "Invoice.pdf".
            var name: String
            /// A MIME type, such as "application/pdf". Empty when unknown.
            var type: String
            /// The file's name inside the share folder.
            var stored: String
        }

        var id: String
        var created: Date
        /// Shared text and web links, joined by blank lines. Empty when only files were shared.
        var text: String
        var files: [File]
    }

    /// Ada's upload limit per file (the web app and server allow the same).
    static let maxFileBytes = 5_000_000
    /// Ada attaches at most five files to one message.
    static let maxFiles = 5
    /// Shares nobody picked up are dropped after this long.
    static let maxAge: TimeInterval = 3 * 24 * 60 * 60

    let folder: URL

    init(folder: URL) { self.folder = folder }

    /// The inbox inside the App Group named in Info.plist (`AdaAppGroup`), or nil when the app has no App Group
    /// (the Mac app, or a build without the entitlement).
    static func shared(bundle: Bundle = .main) -> AdaShareInbox? {
        guard let group = bundle.object(forInfoDictionaryKey: "AdaAppGroup") as? String,
              !group.isEmpty, !group.contains("$("),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return AdaShareInbox(folder: container.appendingPathComponent("ShareInbox", isDirectory: true))
    }

    /// Share IDs are UUIDs we made; anything else is refused so an ID can never point outside the inbox.
    static func isValidID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && id.count == 36
    }

    // MARK: Writing (the share extension)

    /// Starts a share: makes its folder. Files are added with `add`, and `finish` makes it visible to the app.
    func begin(id: String = UUID().uuidString) throws -> URL {
        let shareFolder = folder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: shareFolder, withIntermediateDirectories: true)
        return shareFolder
    }

    /// Copies (or moves) a file into a share folder under a unique stored name, and returns its entry.
    func add(fileAt source: URL, name: String, type: String, to shareFolder: URL, index: Int, move: Bool = false) throws -> Share.File {
        let stored = "\(index)-\(AdaShareInbox.safeName(name))"
        let destination = shareFolder.appendingPathComponent(stored)
        try? FileManager.default.removeItem(at: destination)
        if move { try FileManager.default.moveItem(at: source, to: destination) } else { try FileManager.default.copyItem(at: source, to: destination) }
        return Share.File(name: AdaShareInbox.safeName(name), type: type, stored: stored)
    }

    /// Writes data into a share folder under a unique stored name, and returns its entry.
    func add(data: Data, name: String, type: String, to shareFolder: URL, index: Int) throws -> Share.File {
        let stored = "\(index)-\(AdaShareInbox.safeName(name))"
        try data.write(to: shareFolder.appendingPathComponent(stored), options: .atomic)
        return Share.File(name: AdaShareInbox.safeName(name), type: type, stored: stored)
    }

    /// Writes `share.json` last, so the app never sees a half-written share.
    func finish(_ share: Share, in shareFolder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(share).write(to: shareFolder.appendingPathComponent("share.json"), options: .atomic)
    }

    // MARK: Reading (the app)

    /// Finished shares, oldest first. Shares older than `maxAge`, and folders that never finished within an hour,
    /// are deleted on the way.
    func pending(now: Date = Date()) -> [Share] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var shares: [Share] = []
        for entry in entries where AdaShareInbox.isValidID(entry.lastPathComponent) {
            let manifest = entry.appendingPathComponent("share.json")
            guard let data = try? Data(contentsOf: manifest),
                  let share = try? decoder.decode(Share.self, from: data),
                  share.id == entry.lastPathComponent else {
                let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if now.timeIntervalSince(created) > 60 * 60 { try? manager.removeItem(at: entry) }
                continue
            }
            if now.timeIntervalSince(share.created) > AdaShareInbox.maxAge {
                try? manager.removeItem(at: entry)
                continue
            }
            shares.append(share)
        }
        return shares.sorted { $0.created < $1.created }
    }

    /// Where a share's file is on disk, or nil when the stored name could leave the share's folder.
    func url(of file: Share.File, in share: Share) -> URL? {
        guard AdaShareInbox.isValidID(share.id), file.stored == (file.stored as NSString).lastPathComponent,
              file.stored != "share.json", !file.stored.hasPrefix(".") else { return nil }
        return folder.appendingPathComponent(share.id, isDirectory: true).appendingPathComponent(file.stored)
    }

    /// Deletes a share once Ada's page has it.
    func remove(id: String) {
        guard AdaShareInbox.isValidID(id) else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id, isDirectory: true))
    }

    // MARK: Helpers

    /// A file name that is safe inside our folder and readable in Ada.
    static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        let cleaned = last
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != "..", !cleaned.hasPrefix(".") else { return "file" }
        return String(cleaned.prefix(120))
    }

    /// Joins shared text and links into one message draft, skipping blanks and repeats (Safari often shares a
    /// page's link and the same link again as text).
    static func joinText(_ parts: [String]) -> String {
        var seen = Set<String>()
        var kept: [String] = []
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            kept.append(trimmed)
        }
        return String(kept.joined(separator: "\n\n").prefix(20_000))
    }
}

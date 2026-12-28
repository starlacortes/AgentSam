import Foundation
import ImageIO
import QuickLook
import Observation
import SwiftUI
import UIKit

/// Fetches and caches what a chat's messages point at (photos, files Ada wrote, project files) and opens them in
/// Quick Look. One per open chat, handed to the views below it through the environment.
@MainActor
@Observable
final class AttachmentLibrary {
    let conversationID: UUID
    /// The chat's project, for the Files browser's heading.
    var projectName: String?
    private let api: (any AttachmentFilesAPI)?

    /// The file Quick Look shows, and the others it can swipe between.
    var previewURL: URL?
    private(set) var previewItems: [URL] = []
    /// What is downloading to be opened, so its chip can show a spinner.
    private(set) var opening: String?
    /// Set when something couldn't be opened.
    var openError: String?

    private let thumbnails = NSCache<NSString, UIImage>()
    private var downloads: [String: Task<URL, Error>] = [:]

    init(conversationID: UUID, api: (any AttachmentFilesAPI)?) {
        self.conversationID = conversationID
        self.api = api
        thumbnails.countLimit = 120
    }

    var canBrowse: Bool { api != nil }

    // MARK: Reading

    func chatFileNames() async throws -> [String] {
        guard let api else { return [] }
        return try await api.chatFileNames(conversationID: conversationID)
    }

    func projectFileNames() async throws -> [String] {
        guard let api else { return [] }
        return try await api.projectFileNames(conversationID: conversationID)
    }

    /// A small picture for a message's photo, decoded at about the size it is shown.
    func thumbnail(photoID: String, maxPixel: Int = 600) async -> UIImage? {
        let key = "photo:\(photoID):\(maxPixel)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let url = try? await localURL(forPhoto: photoID) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { Self.decode(url, maxPixel: maxPixel) }.value
        if let image { thumbnails.setObject(image, forKey: key) }
        return image
    }

    /// A small picture of a photo still on the phone, for its composer chip.
    func thumbnail(local url: URL, maxPixel: Int = 160) async -> UIImage? {
        let key = "local:\(url.path):\(maxPixel)" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .userInitiated) { Self.decode(url, maxPixel: maxPixel) }.value
        if let image { thumbnails.setObject(image, forKey: key) }
        return image
    }

    // MARK: Opening

    /// Opens a message's photos in Quick Look, starting at `index`, so you can swipe through them.
    func openPhotos(_ ids: [String], at index: Int) async {
        await open(key: ids.indices.contains(index) ? "photo:\(ids[index])" : "photos") {
            var urls: [URL] = []
            for id in ids { urls.append(try await self.localURL(forPhoto: id)) }
            return (urls, index)
        }
    }

    /// Opens an attached or written file: `project:<path>` from the project, anything else from the chat's own files.
    func openFile(_ fileID: String) async {
        await open(key: fileID) {
            ([try await self.localURL(forFileID: fileID)], 0)
        }
    }

    /// Downloads a file for a view that shows its own Quick Look (the Files browser sheet). Nil when it failed,
    /// with `openError` set.
    func download(_ fileID: String) async -> URL? {
        guard opening == nil else { return nil }
        opening = fileID
        defer { opening = nil }
        do {
            return try await localURL(forFileID: fileID)
        } catch is CancellationError {
            return nil
        } catch {
            openError = (error as? LocalizedError)?.errorDescription ?? String(localized: "Ada couldn't open this file. Try again.")
            return nil
        }
    }

    /// Opens something that is still on this iPhone, such as a composer chip.
    func openLocal(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        previewItems = [url]
        previewURL = url
    }

    /// Downloads a file to share or save it elsewhere.
    func localURL(forFileID fileID: String) async throws -> URL {
        if fileID.hasPrefix("project:") {
            return try await localURL(forProjectPath: String(fileID.dropFirst("project:".count)))
        }
        return try await localURL(forChatFile: fileID)
    }

    private func open(key: String, load: @escaping () async throws -> ([URL], Int)) async {
        guard opening == nil else { return }
        opening = key
        defer { opening = nil }
        do {
            let (urls, index) = try await load()
            guard !urls.isEmpty else { return }
            previewItems = urls
            previewURL = urls[min(max(index, 0), urls.count - 1)]
        } catch is CancellationError {
            return
        } catch {
            openError = (error as? LocalizedError)?.errorDescription ?? String(localized: "Ada couldn't open this file. Try again.")
        }
    }

    // MARK: Downloads

    private func localURL(forPhoto id: String) async throws -> URL {
        try await cached("photo:\(id)") { api in
            let data = try await api.photoData(id: id, conversationID: self.conversationID)
            return try self.store(data, name: "\(AdaShareInbox.safeName(id)).\(Self.imageExtension(data))", in: "photos")
        }
    }

    private func localURL(forProjectPath path: String) async throws -> URL {
        try await cached("project:\(path)") { api in
            let data = try await api.projectFileData(path: path, conversationID: self.conversationID)
            return try self.store(data, name: AttachmentRules.displayName(ofFileID: path), in: "project/\(Self.folderKey(path))")
        }
    }

    private func localURL(forChatFile name: String) async throws -> URL {
        // Ada can rewrite her files during a reply, so these are fetched fresh each time.
        downloads["chat:\(name)"] = nil
        return try await cached("chat:\(name)") { api in
            let text = try await api.chatFileText(name: name, conversationID: self.conversationID)
            return try self.store(Data(text.utf8), name: AttachmentRules.displayName(ofFileID: name), in: "chat/\(Self.folderKey(name))")
        }
    }

    private func cached(_ key: String, fetch: @escaping (any AttachmentFilesAPI) async throws -> URL) async throws -> URL {
        if let task = downloads[key] {
            if let url = try? await task.value, FileManager.default.fileExists(atPath: url.path) { return url }
            downloads[key] = nil
        }
        guard let api else { throw AdaAPIError.notFound(String(localized: "Ada couldn't open this file. Try again.")) }
        let task = Task { try await fetch(api) }
        downloads[key] = task
        do {
            return try await task.value
        } catch {
            downloads[key] = nil
            throw error
        }
    }

    private func store(_ data: Data, name: String, in subfolder: String) throws -> URL {
        let folder = Self.cacheRoot
            .appendingPathComponent(conversationID.uuidString, isDirectory: true)
            .appendingPathComponent(subfolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(AdaShareInbox.safeName(name))
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    static let cacheRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AdaFiles", isDirectory: true)

    /// A short folder name per path, so "a/Notes.md" and "b/Notes.md" don't share a cached copy.
    private static func folderKey(_ path: String) -> String {
        var hash: UInt64 = 5381
        for byte in path.utf8 { hash = (hash &* 33) ^ UInt64(byte) }
        return String(hash, radix: 36)
    }

    nonisolated static func imageExtension(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if bytes.count >= 12, bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        return "jpg"
    }

    nonisolated private static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct AttachmentLibraryKey: EnvironmentKey {
    static let defaultValue: AttachmentLibrary? = nil
}

extension EnvironmentValues {
    /// The open chat's attachments, for message photos and file chips. Nil outside a chat.
    var attachmentLibrary: AttachmentLibrary? {
        get { self[AttachmentLibraryKey.self] }
        set { self[AttachmentLibraryKey.self] = newValue }
    }
}

extension View {
    /// Gives the chat its attachment library and shows Quick Look when something is opened.
    func attachmentSupport(_ library: AttachmentLibrary) -> some View {
        modifier(AttachmentSupport(library: library))
    }
}

private struct AttachmentSupport: ViewModifier {
    @Bindable var library: AttachmentLibrary

    func body(content: Content) -> some View {
        content
            .environment(\.attachmentLibrary, library)
            .quickLookPreview($library.previewURL, in: library.previewItems)
            .alert(
                String(localized: "Couldn't open the file"),
                isPresented: Binding(get: { library.openError != nil }, set: { if !$0 { library.openError = nil } }),
                presenting: library.openError
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
    }
}

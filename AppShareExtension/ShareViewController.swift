import UIKit
import UniformTypeIdentifiers
import ImageIO

/// "Ada" in the iPhone share sheet. Saves what was shared (files, photos, text, links) to the App Group inbox,
/// then opens Ada, which starts a new chat with it attached. The upload itself happens in Ada's page with the
/// person's own sign-in, exactly like attaching a file there, so this extension never holds a password or token.
final class ShareViewController: UIViewController {
    private enum Loaded {
        case file(AdaShareInbox.Share.File)
        case text(String)
        case tooLarge(String)
        case nothing
    }

    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let button = UIButton(type: .system)
    private var buttonAction: (() -> Void)?
    private var work: Task<Void, Never>?

    /// Photos are made JPEGs no larger than this on the long edge, small enough to upload quickly
    /// (Ada scales them down further before sending).
    nonisolated private static let photoEdge = 2048

    override func viewDidLoad() {
        super.viewDidLoad()
        buildView()
        show(title: text("Sending to Ada…"), detail: nil, busy: true, button: text("Cancel")) { [weak self] in self?.cancel() }
        work = Task { [weak self] in await self?.collect() }
    }

    // MARK: Collecting

    private func collect() async {
        guard let inbox = AdaShareInbox.shared(bundle: .main) else {
            fail(text("Ada couldn't save this. Open Ada once, then try again."))
            return
        }
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        // Some apps send a caption alongside the item (Safari: the page title is not included, only the link).
        var texts = items.compactMap { $0.attributedContentText?.string }

        let id = UUID().uuidString
        let folder: URL
        do { folder = try inbox.begin(id: id) } catch {
            fail(text("Ada couldn't save this. Open Ada once, then try again."))
            return
        }

        var files: [AdaShareInbox.Share.File] = []
        var tooLarge: [String] = []
        var overLimit = false
        for provider in providers {
            if Task.isCancelled { inbox.remove(id: id); return }
            if files.count >= AdaShareInbox.maxFiles, ShareViewController.isFileLike(provider) { overLimit = true; continue }
            switch await load(provider, inbox: inbox, folder: folder, index: files.count) {
            case .file(let file): files.append(file)
            case .text(let value): texts.append(value)
            case .tooLarge(let name): tooLarge.append(name)
            case .nothing: break
            }
        }

        let joined = AdaShareInbox.joinText(texts)
        guard !files.isEmpty || !joined.isEmpty else {
            inbox.remove(id: id)
            fail(tooLarge.isEmpty ? text("There's nothing here Ada can use.") : ShareViewController.tooLargeNote(tooLarge))
            return
        }
        do {
            try inbox.finish(AdaShareInbox.Share(id: id, created: Date(), text: joined, files: files), in: folder)
        } catch {
            inbox.remove(id: id)
            fail(text("Ada couldn't save this. Open Ada once, then try again."))
            return
        }

        var notes: [String] = []
        if !tooLarge.isEmpty { notes.append(ShareViewController.tooLargeNote(tooLarge)) }
        if overLimit { notes.append(text("Ada takes up to 5 files at a time, so the rest weren't added.")) }
        if notes.isEmpty {
            openAdaAndClose()
        } else {
            show(title: text("Saved for Ada"), detail: notes.joined(separator: "\n\n"), busy: false, button: text("Continue")) { [weak self] in
                self?.openAdaAndClose()
            }
        }
    }

    private func load(_ provider: NSItemProvider, inbox: AdaShareInbox, folder: URL, index: Int) async -> Loaded {
        // A web link (Safari, a news app) goes into the message. A link to a file is the file itself.
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) as? URL,
           !url.isFileURL {
            return .text(url.absoluteString)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let loaded = await loadPhoto(provider, inbox: inbox, folder: folder, index: index)
            if case .nothing = loaded {} else { return loaded }
        }
        // Text typed or selected in another app (Notes, Mail). A text file from Files arrives as a file instead.
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) {
            if let value = item as? String { return .text(value) }
            if let data = item as? Data, let value = String(data: data, encoding: .utf8) { return .text(value) }
        }
        return await loadFile(provider, inbox: inbox, folder: folder, index: index)
    }

    /// Any other document: copied as it is, if it fits Ada's 5 MB limit.
    private func loadFile(_ provider: NSItemProvider, inbox: AdaShareInbox, folder: URL, index: Int) async -> Loaded {
        let typeID = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .data) == true }
            ?? provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .item) == true }
        guard let typeID else { return .nothing }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeID) { url, _ in
                // The file only exists until this closure returns, so it is copied here.
                guard let url else { continuation.resume(returning: .nothing); return }
                let name = ShareViewController.fileName(suggested: suggested, url: url, typeID: typeID)
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size > 0 else { continuation.resume(returning: .nothing); return }
                guard size <= AdaShareInbox.maxFileBytes else { continuation.resume(returning: .tooLarge(name)); return }
                let type = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType
                    ?? UTType(typeID)?.preferredMIMEType ?? ""
                if let file = try? inbox.add(fileAt: url, name: name, type: type, to: folder, index: index) {
                    continuation.resume(returning: .file(file))
                } else {
                    continuation.resume(returning: .nothing)
                }
            }
        }
    }

    /// Photos become JPEGs of at most `photoEdge` pixels, read without decoding the full-size picture
    /// (a 48-megapixel photo would not fit in a share extension's memory).
    private func loadPhoto(_ provider: NSItemProvider, inbox: AdaShareInbox, folder: URL, index: Int) async -> Loaded {
        let base = ShareViewController.baseName(provider.suggestedName) ?? text("Photo")
        let name = "\(base).jpg"
        let fromFile: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continuation.resume(returning: nil); return }
                continuation.resume(returning: ShareViewController.jpeg(from: source))
            }
        }
        var data = fromFile
        if data == nil, let item = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) {
            // Screenshots and edited pictures sometimes arrive as an image object or raw data instead of a file.
            if let image = item as? UIImage, let png = image.pngData(), let source = CGImageSourceCreateWithData(png as CFData, nil) {
                data = ShareViewController.jpeg(from: source)
            } else if let raw = item as? Data, let source = CGImageSourceCreateWithData(raw as CFData, nil) {
                data = ShareViewController.jpeg(from: source)
            }
        }
        guard let data else { return .nothing }
        guard data.count <= AdaShareInbox.maxFileBytes else { return .tooLarge(name) }
        guard let file = try? inbox.add(data: data, name: name, type: "image/jpeg", to: folder, index: index) else { return .nothing }
        return .file(file)
    }

    nonisolated private static func jpeg(from source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: photoEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private static func isFileLike(_ provider: NSItemProvider) -> Bool {
        let isWebLink = provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let isPlainText = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        return !isWebLink && !isPlainText
    }

    nonisolated private static func baseName(_ suggested: String?) -> String? {
        guard let suggested, !suggested.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return ((AdaShareInbox.safeName(suggested)) as NSString).deletingPathExtension
    }

    /// The provider's name (often without an extension) plus the file's own extension.
    nonisolated private static func fileName(suggested: String?, url: URL, typeID: String) -> String {
        let fromURL = url.lastPathComponent
        guard let suggested, !suggested.isEmpty else { return AdaShareInbox.safeName(fromURL) }
        if !(suggested as NSString).pathExtension.isEmpty { return AdaShareInbox.safeName(suggested) }
        let ext = url.pathExtension.isEmpty ? (UTType(typeID)?.preferredFilenameExtension ?? "") : url.pathExtension
        return AdaShareInbox.safeName(ext.isEmpty ? suggested : "\(suggested).\(ext)")
    }

    private static func tooLargeNote(_ names: [String]) -> String {
        String(format: NSLocalizedString("%@ is larger than 5 MB, so it wasn't added.", comment: ""), ListFormatter.localizedString(byJoining: names))
    }

    // MARK: Finishing

    private func openAdaAndClose() {
        if openAda() {
            show(title: text("Opening Ada…"), detail: nil, busy: true, button: nil, action: nil)
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            show(title: text("Saved for Ada"), detail: text("Open Ada to finish. She starts a new chat with this attached."), busy: false, button: text("Done")) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            }
        }
    }

    /// Share extensions have no supported way to open their app, so this finds the running UIApplication through
    /// the responder chain and calls its open method by name. If iOS stops allowing it, the share is still saved
    /// and Ada picks it up the next time she is opened.
    private func openAda() -> Bool {
        guard let scheme = Bundle.main.object(forInfoDictionaryKey: "AdaURLScheme") as? String, !scheme.isEmpty,
              let url = URL(string: "\(scheme)://share") else { return false }
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.isKind(of: UIApplication.self), current.responds(to: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(current.method(for: selector), to: Open.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private func cancel() {
        work?.cancel()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func fail(_ message: String) {
        show(title: text("Couldn't send to Ada"), detail: message, busy: false, button: text("Done")) { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
    }

    // MARK: View

    private func text(_ key: String) -> String { NSLocalizedString(key, comment: "") }

    private func show(title: String, detail: String?, busy: Bool, button label: String?, action: (() -> Void)?) {
        titleLabel.text = title
        detailLabel.text = detail
        detailLabel.isHidden = detail == nil
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        button.setTitle(label, for: .normal)
        button.isHidden = label == nil
        buttonAction = action
    }

    @objc private func buttonTapped() { buttonAction?() }

    private func buildView() {
        let background = UIColor(red: 10 / 255, green: 16 / 255, blue: 13 / 255, alpha: 1)
        let gold = UIColor(red: 212 / 255, green: 184 / 255, blue: 120 / 255, alpha: 1) // web --gold2 #D4B878
        view.backgroundColor = background
        overrideUserInterfaceStyle = .dark

        let mark = UILabel()
        mark.text = "A"
        mark.font = UIFont(name: "AvenirNext-Bold", size: 44) ?? .systemFont(ofSize: 44, weight: .bold)
        mark.textColor = gold
        mark.textAlignment = .center

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.adjustsFontForContentSizeCategory = true

        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textColor = UIColor(white: 1, alpha: 0.7)
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0
        detailLabel.adjustsFontForContentSizeCategory = true

        spinner.color = gold
        spinner.hidesWhenStopped = true

        button.tintColor = gold
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.addTarget(self, action: #selector(buttonTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [mark, titleLabel, spinner, detailLabel, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -8),
        ])
    }
}

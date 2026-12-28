import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The composer's + button: photos, the camera, Files, paste, and the chat's own files.
struct AttachButton: View {
    let tray: AttachmentTray
    var disabled = false

    @Environment(\.attachmentLibrary) private var library
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var showBrowser = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importing = false
    @ScaledMetric private var side: CGFloat = 34

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        Menu {
            Section {
                Button { showPhotos = true } label: {
                    Label("Photo Library", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(tray.remainingPhotos == 0)
                if cameraAvailable {
                    Button { showCamera = true } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                    .disabled(tray.remainingPhotos == 0)
                }
                Button { showFiles = true } label: {
                    Label("Choose File", systemImage: "folder")
                }
                Button { paste() } label: {
                    Label("Paste Photo or File", systemImage: "doc.on.clipboard")
                }
            } header: {
                Text("Up to 4 photos and 5 files, 5 MB each")
            }
            if library?.canBrowse == true {
                Section {
                    Button { showBrowser = true } label: {
                        Label("Chat and Project Files", systemImage: "tray.full")
                    }
                }
            }
        } label: {
            ZStack {
                if importing {
                    ProgressView().tint(AdaTheme.accent2)
                } else {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
            }
            .frame(width: side, height: side)
            .foregroundStyle(disabled ? AdaTheme.dim : AdaTheme.accent2)
            .background(AdaTheme.panel2, in: Circle())
            .overlay(Circle().strokeBorder(AdaTheme.line2, lineWidth: 1))
            .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .disabled(disabled || importing)
        .accessibilityLabel("Add photos or files")
        .accessibilityHint("Attach photos, a picture from the camera, or files to your next message.")
        .accessibilityIdentifier("chat.attach")
        .photosPicker(
            isPresented: $showPhotos,
            selection: $photoItems,
            maxSelectionCount: max(1, tray.remainingPhotos),
            selectionBehavior: .ordered,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await addPhotos(items) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            tray.accept(urls.map(AttachmentImporter.file(at:)))
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                let number = tray.photoCount + 1
                tray.accept([AttachmentImporter.photo(image: image, name: AttachmentImporter.photoName(number))])
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showBrowser) {
            if let library {
                FilesBrowserView(library: library, tray: tray)
            }
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        importing = true
        defer { importing = false }
        var results: [AttachmentImportResult] = []
        for (offset, item) in items.enumerated() {
            let name = AttachmentImporter.photoName(tray.photoCount + offset + 1)
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                results.append(.refused(.unreadable(name)))
                continue
            }
            let result = await Task.detached(priority: .userInitiated) { AttachmentImporter.photo(data: data, name: name) }.value
            results.append(result)
        }
        tray.accept(results)
    }

    private func paste() {
        let providers = UIPasteboard.general.itemProviders
        guard !providers.isEmpty else {
            tray.showRefusal(.nothingToPaste)
            return
        }
        importing = true
        Task {
            let results = await AttachmentImporter.load(providers)
            importing = false
            if results.isEmpty { tray.showRefusal(.nothingToPaste) } else { tray.accept(results) }
        }
    }
}

/// The camera, for a photo taken right now.
struct CameraPicker: UIViewControllerRepresentable {
    let picked: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.picked(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

extension View {
    /// Lets photos and files be dropped onto the chat (from another app on iPad, or by drag and drop on iPhone).
    func attachmentDrop(_ tray: AttachmentTray, isTargeted: Binding<Bool>) -> some View {
        onDrop(of: [.image, .item], isTargeted: isTargeted) { providers in
            let usable = providers.filter { provider in
                provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                    || provider.registeredTypeIdentifiers.contains { UTType($0).map { $0.conforms(to: .data) && !$0.conforms(to: .plainText) } ?? false }
            }
            guard !usable.isEmpty else { return false }
            Task { @MainActor in tray.accept(await AttachmentImporter.load(usable)) }
            return true
        }
    }
}

/// Shown over the chat while something is dragged over it.
struct AttachmentDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(AdaTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(AdaTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                Label("Drop to attach", systemImage: "paperclip")
                    .font(AdaFont.headline)
                    .foregroundStyle(AdaTheme.accent2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(AdaTheme.panel2, in: Capsule())
            }
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

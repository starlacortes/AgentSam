import SwiftUI

/// A photo attached to a sent message. The picture is fetched from `/api/conversations/:id/photos/:photoID`.
struct MessagePhoto: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var mediaType: String
    var bytes: Int
}

extension ConversationMessage {
    /// Read beside the main keys, so the attachment fields stay in this folder.
    enum AttachmentCodingKeys: String, CodingKey {
        case photos, fileIDs
    }

    mutating func decodeAttachments(from decoder: Decoder) {
        guard let container = try? decoder.container(keyedBy: AttachmentCodingKeys.self) else { return }
        photos = (try? container.decodeIfPresent([MessagePhoto].self, forKey: .photos)) ?? []
        fileIDs = (try? container.decodeIfPresent([String].self, forKey: .fileIDs)) ?? []
    }

    /// Files you attached: only project files count (Ada's own written files are listed under her reply).
    var attachedFileIDs: [String] { fileIDs.filter { $0.hasPrefix("project:") } }
    var hasAttachments: Bool { !photos.isEmpty || !attachedFileIDs.isEmpty }
}

/// The photos and files on one of your messages, above its text bubble.
struct SentAttachmentsView: View {
    let message: ConversationMessage

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !message.photos.isEmpty {
                MessagePhotoGrid(photos: message.photos)
            }
            if !message.attachedFileIDs.isEmpty {
                // One per line, against the right edge like the bubble.
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(message.attachedFileIDs, id: \.self) { id in
                        MessageFileChip(fileID: id)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Attached files")
            }
        }
    }
}

/// Files Ada wrote during a reply, as chips under it.
struct AdaFilesRow: View {
    let fileIDs: [String]

    var body: some View {
        if !fileIDs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                AdaSectionLabel(text: String(localized: "Files from Ada"))
                FlowLayout(spacing: 6) {
                    ForEach(fileIDs, id: \.self) { id in
                        MessageFileChip(fileID: id)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("message.adaFiles")
        }
    }
}

/// One to four photos: one shows large, two side by side, three or four in a grid. Tap to open them full screen.
private struct MessagePhotoGrid: View {
    let photos: [MessagePhoto]
    @Environment(\.attachmentLibrary) private var library
    @ScaledMetric private var single: CGFloat = 220
    @ScaledMetric private var tile: CGFloat = 112

    var body: some View {
        let shown = Array(photos.prefix(AttachmentRules.maxPhotos))
        Group {
            if shown.count == 1 {
                tileView(shown[0], index: 0, count: 1, width: single, height: single * 0.78)
            } else {
                LazyVGrid(columns: [GridItem(.fixed(tile), spacing: 4), GridItem(.fixed(tile), spacing: 4)], alignment: .trailing, spacing: 4) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, photo in
                        tileView(photo, index: index, count: shown.count, width: tile, height: tile)
                    }
                }
                .frame(width: tile * 2 + 4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(AdaTheme.line2.opacity(0.7), lineWidth: 1))
    }

    private func tileView(_ photo: MessagePhoto, index: Int, count: Int, width: CGFloat, height: CGFloat) -> some View {
        Button {
            Task { await library?.openPhotos(shown.map(\.id), at: index) }
        } label: {
            PhotoTile(photo: photo, opening: library?.opening == "photo:\(photo.id)")
                .frame(width: width, height: height)
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count == 1 ? String(localized: "Attached photo") : String(localized: "Photo \(index + 1) of \(count)"))
        .accessibilityHint("Opens the photo full screen.")
        .accessibilityIdentifier("message.photo")
    }

    private var shown: [MessagePhoto] { Array(photos.prefix(AttachmentRules.maxPhotos)) }
}

private struct PhotoTile: View {
    let photo: MessagePhoto
    let opening: Bool
    @Environment(\.attachmentLibrary) private var library
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            AdaTheme.panel2
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else if failed {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(AdaTheme.dim)
            } else {
                ProgressView().tint(AdaTheme.secondaryText)
            }
            if opening {
                Color.black.opacity(0.35)
                ProgressView().tint(.white)
            }
        }
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .task(id: photo.id) {
            guard image == nil, let library else { return }
            image = await library.thumbnail(photoID: photo.id)
            failed = image == nil
        }
    }
}

/// A file on a message: its type badge and name. Tap to open it in Quick Look.
struct MessageFileChip: View {
    let fileID: String
    @Environment(\.attachmentLibrary) private var library
    @ScaledMetric private var maxNameWidth: CGFloat = 200

    private var name: String { AttachmentRules.displayName(ofFileID: fileID) }

    var body: some View {
        Button {
            Task { await library?.openFile(fileID) }
        } label: {
            HStack(spacing: 7) {
                if library?.opening == fileID {
                    ProgressView().controlSize(.mini).tint(AdaTheme.accent2)
                } else {
                    Image(systemName: AttachmentRules.systemImage(for: name))
                        .font(.footnote)
                        .foregroundStyle(AdaTheme.accent2)
                        .accessibilityHidden(true)
                }
                Text(name)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AdaTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxNameWidth, alignment: .leading)
                    // As wide as the name needs, up to the limit.
                    .fixedSize(horizontal: true, vertical: false)
                FileBadge(name: name)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 36)
            .background(AdaTheme.panel2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AdaTheme.line2, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(library == nil)
        .accessibilityLabel(String(localized: "File \(name)"))
        .accessibilityHint("Opens the file.")
        .accessibilityIdentifier("message.file")
    }
}

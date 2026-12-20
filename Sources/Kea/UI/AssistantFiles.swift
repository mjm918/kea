import AppKit
import ImageIO
import KeaCore
import SwiftUI
import UniformTypeIdentifiers

/// Files dropped on the Assistant: pictures (made small enough for Claude), PDFs, and text or code files.
enum AssistantFiles {
    /// The most files one message carries.
    static let limit = 10
    /// Claude takes up to 32 MB a request; this leaves room for the page and the chat.
    static let maxBytes = 24 * 1024 * 1024
    /// The longest side of a picture, in pixels. Bigger ones are made smaller before they go.
    static let maxSide = 1568

    struct Skip: Error { let reason: String }

    /// Reads one dropped file, or says why it cannot go.
    static func attachment(for url: URL) throws -> AgentRun.Attachment {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isDirectoryKey])
        if values?.isDirectory == true { throw Skip(reason: "\(name) is a folder") }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        let size = values?.fileSize ?? 0
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let picture = picture(source) else {
                throw Skip(reason: "Kea could not open \(name)")
            }
            return AgentRun.Attachment(data: picture.data, mediaType: picture.type, name: name)
        }
        if type.conforms(to: .pdf) {
            guard size <= 30 * 1024 * 1024 else { throw Skip(reason: "\(name) is over 30 MB") }
            return AgentRun.Attachment(data: try Data(contentsOf: url), mediaType: "application/pdf", name: name)
        }
        // Text, code and data files: anything that reads as text.
        guard size <= 2 * 1024 * 1024 else { throw Skip(reason: "\(name) is too big to read") }
        let data = try Data(contentsOf: url)
        guard !data.prefix(8000).contains(0), var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw Skip(reason: "Kea cannot read \(name). It takes pictures, PDFs and text files")
        }
        if text.count > 400_000 { text = String(text.prefix(400_000)) + "\n\n[The rest of the file was left out.]" }
        return AgentRun.Attachment(data: Data(text.utf8), mediaType: "text/plain", name: name)
    }

    /// A picture Claude can take: no side over 1568 pixels, JPEG unless it has see-through parts.
    static func picture(_ source: CGImageSource) -> (data: Data, type: String)? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let clear = [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
        let type = clear ? UTType.png : UTType.jpeg
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return (out as Data, clear ? "image/png" : "image/jpeg")
    }

    /// Takes what was dropped and adds it to the message being written.
    @MainActor
    static func take(_ providers: [NSItemProvider]) {
        Task {
            var made: [AgentRun.Attachment] = []
            var skipped: [String] = []
            for provider in providers {
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    guard let url = await fileURL(provider) else { continue }
                    do { made.append(try await Task.detached { try attachment(for: url) }.value) }
                    catch let skip as Skip { skipped.append(skip.reason) }
                    catch { skipped.append("Kea could not open \(url.lastPathComponent)") }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    // A picture dragged out of a page has no file behind it.
                    guard let data = await imageData(provider),
                          let picture = await Task.detached(operation: { () -> (data: Data, type: String)? in
                              guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                              return Self.picture(source)
                          }).value else { continue }
                    made.append(AgentRun.Attachment(data: picture.data, mediaType: picture.type, name: "Picture.\(picture.type == "image/png" ? "png" : "jpg")"))
                }
            }
            add(made, skipped: skipped)
        }
    }

    @MainActor
    static func add(_ made: [AgentRun.Attachment], skipped: [String]) {
        guard let model = AppModel.shared.assistant else { return }
        var skipped = skipped
        for attachment in made {
            let files = model.attachments.filter { !$0.name.isEmpty }
            let bytes = model.attachments.reduce(0) { $0 + $1.data.count }
            if files.count >= limit { skipped.append("\(attachment.name): one message takes up to \(limit) files"); continue }
            if bytes + attachment.data.count > maxBytes { skipped.append("\(attachment.name): the message is full"); continue }
            withAnimation(.snappy) { model.attachments.append(attachment) }
        }
        if let first = skipped.first {
            AppModel.shared.toast(skipped.count == 1 ? first : "\(first), and \(skipped.count - 1) more left out")
        }
    }

    private static func fileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        }
    }

    private static func imageData(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { done in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in done.resume(returning: data) }
        }
    }
}

/// A PDF or text file waiting to be sent, or sent: its kind, name and size.
struct FileChip: View {
    let attachment: AgentRun.Attachment
    var remove: (() -> Void)?
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: attachment.mediaType == "application/pdf" ? "doc.richtext.fill" : "doc.text.fill")
                .font(.system(size: 16)).foregroundStyle(theme.ink2)
            VStack(alignment: .leading, spacing: 1) {
                Text(attachment.name).font(theme.font(-1, weight: .medium)).foregroundStyle(theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(kind).font(theme.font(-2)).foregroundStyle(theme.ink2)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 40)
        .frame(maxWidth: 190, alignment: .leading)
        .background(theme.ink.opacity(0.05), in: shape)
        .overlay(shape.strokeBorder(theme.line))
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain).offset(x: 5, y: -5).help("Remove")
                .accessibilityLabel("Remove \(attachment.name)")
            }
        }
        .help(attachment.name)
    }

    private var kind: String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file)
        return (attachment.mediaType == "application/pdf" ? "PDF" : "Text") + " · " + size
    }
}

/// Shown over the Assistant while files are dragged onto it.
struct FileDropMark: View {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc.fill").font(.system(size: 28)).foregroundStyle(chrome.accent)
            Text("Drop to Add to Your Message").font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink)
            Text("Pictures, PDFs and text files").font(theme.font(-1)).foregroundStyle(theme.ink2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.panel.opacity(0.92), in: shape)
        .overlay(shape.strokeBorder(chrome.accent, lineWidth: 2))
        .padding(8)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

import AppKit
import PasteClipCore
import SwiftUI
import UniformTypeIdentifiers

/// Something sent along with a question: a picture, or a text too long for the field.
struct AnswerAttachment: Identifiable, Codable {
    enum Content: Codable { case picture(Data), text(String), page(Page) }
    /// A link, and what was read behind it. With neither words nor a reason yet, it's being read.
    struct Page: Codable {
        let link: URL
        var text: String?
        var words = 0
        var problem: String?
    }
    var id = UUID()
    var name: String
    var content: Content

    var jpeg: Data? { if case .picture(let data) = content { data } else { nil } }
    var page: Page? { if case .page(let page) = content { page } else { nil } }
    /// As it goes to a model. Of a page that couldn't be read it's told so, or it makes one up from the address.
    var text: String? {
        switch content {
        case .picture: nil
        case .text(let text): text
        case .page(let page):
            page.text.map { [name, $0].joined(separator: "\n\n") }
                ?? "(The page \(page.link.absoluteString) could not be read. Say so where it matters, and never guess what is on it.)"
        }
    }
    var isReading: Bool { page.map { $0.text == nil && $0.problem == nil } ?? false }
    /// Something to ask about, rather than a page that couldn't be read.
    var isReadable: Bool { page.map { $0.text != nil } ?? true }

    // MARK: - The text in a picture

    /// Read from the picture as it came: in the smaller one that is sent, fine print is lost.
    @MainActor private static var reading: [UUID: Task<String?, Never>] = [:]

    @MainActor static func read(_ id: UUID, _ work: @escaping @Sendable () async -> String?) {
        reading[id] = Task.detached(priority: .utility) { await work() }
    }

    @MainActor func readText(languages: [String]) async -> String? {
        if let task = Self.reading[id], let text = await task.value { return text }
        guard let jpeg else { return nil }
        return await Task.detached { await AIPicture.text(in: jpeg, languages: languages) }.value
    }

    /// A link before its page is read.
    static func link(_ link: URL) -> AnswerAttachment {
        let address = PageText.site(link) + (link.path().count > 1 ? link.path(percentEncoded: false) : "")
        return AnswerAttachment(name: address, content: .page(Page(link: link)))
    }

    /// Text longer than this goes along as an attachment, or it would fill the field.
    static let longText = 1500

    static func text(_ text: String, name: String? = nil) -> AnswerAttachment {
        let line = text.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return AnswerAttachment(name: name ?? line, content: .text(text))
    }

    static func picture(_ data: Data, name: String = "Picture") -> AnswerAttachment? {
        guard let made = AIPicture.jpeg(from: data).map({ AnswerAttachment(name: name, content: .picture($0)) }) else { return nil }
        readLater(made) { await AIPicture.text(in: data, languages: TextRecognizer.defaultLanguages) }
        return made
    }

    private static func readLater(_ made: AnswerAttachment, _ work: @escaping @Sendable () async -> String?) {
        let id = made.id
        Task { @MainActor in read(id, work) }
    }

    /// Why something can't go along.
    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
        static let kind = Refusal("Only pictures, text, PDF, Word, Excel and PowerPoint files can be added.")
        static let picture = Refusal("This picture couldn't be read.")
    }

    typealias Made = Result<AnswerAttachment, Refusal>

    private static func made(_ attachment: AnswerAttachment?) -> Made { attachment.map { .success($0) } ?? .failure(.picture) }

    static func file(_ url: URL) async -> Made {
        if DocumentText.handles(url) {
            do {
                let text = try await DocumentText.read(url, languages: TextRecognizer.defaultLanguages)
                return .success(.text(text, name: url.lastPathComponent))
            } catch { return .failure(Refusal(error.localizedDescription)) }
        }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return .failure(.kind) }
        if type.conforms(to: .image) {
            return made((try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { picture($0, name: url.lastPathComponent) })
        }
        guard type.conforms(to: .text) else { return .failure(.kind) }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= AIPromptText.maxLength * 8,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .failure(Refusal("\(url.lastPathComponent) couldn't be read, or is too large.")) }
        return .success(.text(text, name: url.lastPathComponent))
    }

    static func clip(_ item: ClipItem, in store: ClipStore) async -> Made {
        if item.kind == .file, !item.isImage, let path = item.filePaths?.first { return await file(URL(fileURLWithPath: path)) }
        if item.isImage {
            guard let made = store.pictureURL(for: item).flatMap(AIPicture.jpeg(at:)).map({ AnswerAttachment(name: item.title ?? "Picture", content: .picture($0)) }) else { return .failure(.picture) }
            if let url = store.pictureURL(for: item), let data = try? Data(contentsOf: url) {
                readLater(made) { await AIPicture.text(in: data, languages: TextRecognizer.defaultLanguages) }
            }
            return .success(made)
        }
        return item.text.map { .success(.text($0, name: item.title)) } ?? .failure(.kind)
    }

    /// What ⌘V should attach, made ready by the closure away from the main thread; nil in it for what
    /// can't be. Nil when it's ordinary text, which goes into the field. Each thing on the clipboard
    /// counts: several clips from the shelf can be texts and pictures. A link is told apart, as its page is read.
    static func pasted(_ pasteboard: NSPasteboard, longText: Int = longText) -> (links: [URL], load: (@Sendable () async -> [Made])?)? {
        enum Found { case file(URL), text(String), picture(Data) }
        var links: [URL] = []
        let all = (pasteboard.pasteboardItems ?? []).compactMap { item -> Found? in
            // Finder names a file by its number on the disk, which tells nothing of its kind.
            if let url = item.string(forType: .fileURL).flatMap(NSURL.init(string:)) { return .file(url.filePathURL ?? url as URL) }
            if let text = item.string(forType: .string), !text.isEmpty { return .text(text) }
            return [NSPasteboard.PasteboardType.png, .tiff].lazy.compactMap { item.data(forType: $0) }.first.map { .picture($0) }
        }
        let found = all.filter {
            guard case .text(let text) = $0, let link = PageText.link(in: text) else { return true }
            links.append(link)
            return false
        }
        if found.isEmpty, !links.isEmpty { return (links, nil) }
        let texts = found.compactMap { if case .text(let text) = $0 { text } else { nil } }
        if links.isEmpty, texts.count == found.count, texts.reduce(0, { $0 + $1.count }) <= longText { return nil }
        return (links, {
            var all: [Made] = []
            for one in found {
                switch one {
                case .file(let url): all.append(await file(url))
                case .text(let content): all.append(.success(text(content)))
                case .picture(let data): all.append(made(picture(data)))
                }
            }
            // Something copied that is neither, such as a colour or a sound.
            return all.isEmpty ? [.failure(.kind)] : all
        })
    }

    // MARK: - Small pictures of them

    private static let thumbnails = NSCache<NSUUID, NSImage>()

    var thumbnail: NSImage? {
        guard let jpeg else { return nil }
        if let known = Self.thumbnails.object(forKey: id as NSUUID) { return known }
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                        kCGImageSourceThumbnailMaxPixelSize: 360] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: small, size: .zero)
        Self.thumbnails.setObject(image, forKey: id as NSUUID)
        return image
    }
}

/// An attachment as it's shown, over the field or over the question it went with.
struct AttachmentTile: View {
    let attachment: AnswerAttachment
    var height: CGFloat = 48
    /// Nil once it's been sent.
    var remove: (() -> Void)?

    var body: some View {
        Group {
            if let image = attachment.thumbnail {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: min(max(height * image.size.width / max(image.size.height, 1), height * 0.7), height * 2.2), height: height)
            } else if let page = attachment.page {
                PageTile(name: attachment.name, page: page, isReading: attachment.isReading, removable: remove != nil)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "doc.text").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                    Text(attachment.name).font(.system(size: 12)).lineLimit(2).multilineTextAlignment(.leading)
                }
                .padding(.horizontal, 10).frame(maxWidth: 190, alignment: .leading).frame(height: min(height, 48))
                .background(Color.primary.opacity(0.07))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .overlay(alignment: .topTrailing) {
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white)
                        .frame(width: 16, height: 16).background(Circle().fill(Color.black.opacity(0.6)))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).help("Remove").accessibilityLabel("Remove \(attachment.name)")
                .offset(x: 4, y: -4)
            }
        }
        .help(attachment.page.map { "\(attachment.name)\n\($0.link.absoluteString)" } ?? attachment.name)
        .accessibilityLabel(attachment.name)
    }
}

/// The site's own icon, once it's known; until then, or with previews of links turned off, a globe.
struct SiteIcon: View {
    let link: URL
    let size: CGFloat
    @ObservedObject private var slot: LinkPreviews.Slot

    init(link: URL, size: CGFloat) {
        (self.link, self.size) = (link, size)
        slot = LinkPreviews.shared.slot(for: link.absoluteString)
    }

    var body: some View {
        if let icon = slot.preview?.icon {
            Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            Image(systemName: "globe").font(.system(size: size * 0.7, weight: .medium)).foregroundStyle(.secondary).frame(width: size, height: size)
        }
    }
}

/// A link beside the question: whose page it is, and whether it was read.
private struct PageTile: View {
    let name: String
    let page: AnswerAttachment.Page
    let isReading: Bool
    let removable: Bool

    private var detail: String {
        if let problem = page.problem { return problem }
        return isReading ? "Reading the page…" : page.words == 0 ? PageText.site(page.link) : "\(PageText.site(page.link)) · \(page.words.formatted()) words"
    }

    var body: some View {
        HStack(spacing: 9) {
            // One place for both, so the words don't move once it's read.
            ZStack {
                if isReading { ProgressView().controlSize(.small) } else if page.problem != nil {
                    Image(systemName: "exclamationmark.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                } else { SiteIcon(link: page.link, size: 24) }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(page.problem == nil ? 1 : 2)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 10).padding(.trailing, removable ? 20 : 12)
        .frame(width: page.problem == nil ? nil : 285, alignment: .leading).frame(minWidth: 170, maxWidth: 285, alignment: .leading).frame(height: 48)
        .background(Color.primary.opacity(0.07))
    }
}

/// + beside the field: a clip copied lately, or a file.
struct AttachMenu: View {
    @ObservedObject var model: AnswerModel
    let store: ClipStore
    let prompts: [AIPrompt]
    /// Gives the keys back to the window once a file is chosen.
    let returned: () -> Void

    var body: some View {
        Menu {
            let clips = Self.recent(in: store, count: 10)
            if !clips.isEmpty {
                Section("Recent clips") {
                    ForEach(clips) { item in
                        Button { model.attach(item) } label: {
                            Label { Text(Self.name(item, length: 48)) } icon: { Image(systemName: Self.symbol(item)) }
                        }
                    }
                }
                Divider()
            }
            Button("Choose File…") { choose() }
            if !prompts.isEmpty {
                Section("My prompts (or type /)") {
                    ForEach(prompts) { prompt in Button(prompt.name) { model.insert(prompt); returned() } }
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false)
        .help("Add a clip, a picture or a document (or paste with ⌘V)").accessibilityLabel("Add a clip or file")
    }

    static func canAttach(_ item: ClipItem) -> Bool {
        AIAccess.canAsk(about: [item]) || item.kind == .file && item.filePaths?.count == 1 && DocumentText.handles(URL(fileURLWithPath: item.filePaths![0]))
    }

    static func recent(in store: ClipStore, count: Int) -> [ClipItem] { Array(store.items.lazy.filter(canAttach).prefix(count)) }

    static func symbol(_ item: ClipItem) -> String { item.isImage ? "photo" : item.kind == .file ? "doc.text" : item.kind == .link ? "link" : "text.alignleft" }

    static func name(_ item: ClipItem, length: Int) -> String {
        if let title = item.title { return title }
        guard !item.isImage else { return "Picture · " + item.date.formatted(date: .omitted, time: .shortened) }
        if let path = item.filePaths?.first { return (path as NSString).lastPathComponent }
        return (item.text ?? "").prefix(length * 3).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(length).description
    }

    private func choose() {
        let panel = NSOpenPanel()
        // Any file can be picked: one that can't be read says what to do instead, greyed out it wouldn't.
        panel.allowsMultipleSelection = true
        // The app in front gets its place back afterwards, or ⌘Return would paste into PasteClip.
        let front = NSWorkspace.shared.frontmostApplication
        NSApp.activate()
        panel.begin {
            if $0 == .OK { model.attach(files: panel.urls) }
            if let front, front != .current { front.activate() }
            returned()
        }
        // Over the AI window, which floats over ordinary ones.
        panel.level = .modalPanel
    }
}

/// A chat before its first question: what it can take, and the latest clips one click away.
struct AnswerStart: View {
    @ObservedObject var model: AnswerModel
    @ObservedObject var access: AIAccess
    let openSettings: () -> Void

    var body: some View {
        // In a low window, or with much waiting over the field, there's room for less.
        ViewThatFits(in: .vertical) {
            content(full: true)
            content(full: false)
            Color.clear.frame(height: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowDragArea())
    }

    private func content(full: Bool) -> some View {
        VStack(spacing: 14) {
            if full { AISymbol(size: 22) }
            if access.canAsk {
                VStack(spacing: 4) {
                    Text("Ask anything").font(.system(size: 16, weight: .semibold))
                    Text("Paste a link, a picture or text with ⌘V, or start from a recent clip.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if full {
                    HStack(spacing: 8) {
                        ForEach(AttachMenu.recent(in: access.store, count: 3)) { StartClip(item: $0, store: access.store, model: model) }
                    }
                }
            } else {
                Text("Set up AI to start").font(.system(size: 16, weight: .semibold))
                Button("Open Settings…", action: openSettings).buttonStyle(SettingsButtonStyle())
            }
        }
    }
}

private struct StartClip: View {
    let item: ClipItem
    let store: ClipStore
    let model: AnswerModel
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button { model.attach(item) } label: {
            HStack(spacing: 7) {
                if item.isImage, let url = store.pictureURL(for: item), let picture = FileThumbnails.image(at: url.path, maxPixels: 120) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: 30, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    Image(systemName: AttachMenu.symbol(item)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
                Text(AttachMenu.name(item, length: 40)).font(.system(size: 12)).lineLimit(1)
            }
            .padding(.horizontal, 10).frame(maxWidth: 170).frame(height: 36)
            .background(RaisedFill(shape: RoundedRectangle(cornerRadius: 11, style: .continuous), hovering: hovering.value, dark: 0.055))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false).help("Ask about this clip")
        .onHover { hovering.value = $0 }
    }
}

/// The saved prompts over the field, after "/".
struct PromptList: View {
    @ObservedObject var model: AnswerModel
    let prompts: [AIPrompt]
    let openSettings: () -> Void
    static let most = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            // Those around the picked one, when there are more.
            let first = max(0, min(model.promptIndex - Self.most + 1, prompts.count - Self.most))
            ForEach(Array(prompts.enumerated().dropFirst(first).prefix(Self.most)), id: \.element.id) { i, prompt in
                Button { model.insert(prompt) } label: {
                    HStack(spacing: 8) {
                        Text(prompt.name).font(.system(size: 12.5, weight: .medium)).fixedSize()
                        Text(prompt.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(i == model.promptIndex ? 0.1 : 0)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .onHover { if $0 { model.promptIndex = i } }
            }
            Button(action: openSettings) {
                Text(prompts.isEmpty ? "No saved prompts yet. Add one in Settings…" : "Edit prompts…").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading).frame(height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
    }
}

import PasteClipCore
import SwiftUI

/// What the first question was asked about, over it as anything sent along with a question is.
struct AskedMaterial: View {
    @ObservedObject var model: AnswerModel
    let scale: Double

    private var request: AnswerRequest { model.request }

    var body: some View {
        if let link = request.link {
            Button { NSWorkspace.shared.open(link) } label: { AttachmentTile(attachment: page(link)) }
                .buttonStyle(.plain).focusable(false).help("Open in the browser").accessibilityHint("Opens in the browser")
        } else if let text = request.text ?? (request.items.count == 1 && !request.items[0].isImage ? request.items[0].text : nil) {
            AskedText(text: text, item: request.items.first, scale: scale)
        } else if !request.items.isEmpty, request.items.allSatisfy(\.isImage) {
            HStack(spacing: 6) {
                ForEach(Array(request.items.prefix(4).enumerated()), id: \.element.id) { i, item in picture(item, i) }
                more(request.items.count - 4)
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(request.items.prefix(5)) { item in
                    HStack(spacing: 7) {
                        Image(systemName: AttachMenu.symbol(item)).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).frame(width: 16)
                        Text(AttachMenu.name(item, length: 120)).font(.system(size: 12 * scale)).lineLimit(1)
                    }
                }
                more(request.items.count - 5).padding(.leading, 23)
            }
            .askedCard(scale)
        }
    }

    @ViewBuilder private func more(_ count: Int) -> some View {
        if count > 0 { Text("+\(count) more").font(.system(size: 11.5)).foregroundStyle(.secondary) }
    }

    private func page(_ link: URL) -> AnswerAttachment {
        let read = request.pages?.first
        let title = request.items[0].title ?? read?.title ?? LinkPreviews.shared.preview(for: link.absoluteString)?.title
        var made = AnswerAttachment.link(link)
        if let title { made.name = title }
        // Why it wasn't read is told under it, where the answer would be.
        made.content = .page(.init(link: link, text: read != nil || !model.working ? "" : nil))
        return made
    }

    @ViewBuilder private func picture(_ item: ClipItem, _ i: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        // The clip may be gone by now; the picture that was sent is kept.
        if let image = model.access.store.pictureURL(for: item).flatMap({ FileThumbnails.image(at: $0.path, maxPixels: 360) })
            ?? (request.pictures.indices.contains(i) ? NSImage(data: request.pictures[i]) : nil) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: min(max(84 * image.size.width / max(image.size.height, 1), 60), 185), height: 84)
                .clipShape(shape).overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .accessibilityLabel(item.title ?? "Picture")
        } else {
            Image(systemName: "photo").foregroundStyle(.secondary).frame(width: 84, height: 84).background(shape.fill(Color.primary.opacity(0.07)))
        }
    }
}

/// A text sent along with a question: its first lines, and all of it when asked for.
struct AskedText: View {
    let text: String
    /// The clip it was, for where it came from.
    var item: ClipItem?
    let scale: Double
    @StateObject private var open = ViewState(false)

    static let lines = 3
    /// Longer ones are shown up to here: all of it is in the clip, and in the field it's edited in.
    private static let most = 20_000

    /// How high it is at this width; of a very long one only the start is measured.
    static func height(_ text: String, size: CGFloat, width: CGFloat) -> CGFloat {
        (String(text.prefix(3000)) as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                            attributes: [.font: NSFont.systemFont(ofSize: size)]).height
    }

    var body: some View {
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines), size = 12 * scale
        let isLong = Self.height(shown, size: size, width: 340 * scale - 24) > size * 1.35 * Double(Self.lines)
        VStack(alignment: .leading, spacing: 5) {
            Group {
                if open.value {
                    Text(shown.count > Self.most ? shown.prefix(Self.most) + "…" : shown).textSelection(.enabled)
                } else {
                    Text(shown.prefix(1000)).lineLimit(Self.lines).truncationMode(.tail)
                }
            }
            .font(.system(size: size)).lineSpacing(1.5).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                if let item, let icon = AppTint.icon(for: item) { Image(nsImage: icon).resizable().frame(width: 13, height: 13) }
                Text([item?.sourceName, "\(text.count.formatted()) characters"].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                if isLong {
                    Button { open.value.toggle() } label: {
                        Text(open.value ? "Show less" : "Show more").fontWeight(.medium).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false)
                }
            }
            .font(.system(size: 11))
        }
        .askedCard(scale)
        .contentShape(Rectangle())
        // Anywhere on it opens it; once open, a click there is for selecting.
        .onTapGesture { if isLong, !open.value { open.value = true } }
    }
}

private extension View {
    func askedCard(_ scale: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 340 * scale, alignment: .leading)
            .background(shape.fill(Color.primary.opacity(0.05)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}

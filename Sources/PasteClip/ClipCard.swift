import AppKit
import Combine
import PasteClipCore
import SwiftUI
import UniformTypeIdentifiers

/// One clip as a card, small: whose it is, when, and the start of it. The frame beside the cards shows it whole. Painted by
/// `CardLook`, as those in the shelf's grid.
struct ClipCard: View {
    let item: ClipItem
    let store: ClipStore
    let showLinkPreview: Bool
    static let height: CGFloat = 148, leastWidth: CGFloat = 206, cornerRadius: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale
    /// Bumped when something it waited for (a thumbnail, a page's title) is there.
    @StateObject private var arrivals = ViewState(0)

    var body: some View {
        GeometryReader { place in
            let _ = arrivals.value
            if place.size.width > 1, let image = CardLook.of(item, store: store, board: item.pinboardID.flatMap(store.pinboard(withID:)), inStack: false, previews: showLinkPreview, isMarked: false, searched: "", size: place.size, scale: scale, dark: colorScheme == .dark).painted() {
                Image(decorative: image, scale: scale).padding(-CardLook.room)
            }
        }
        .frame(height: Self.height)
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .onReceive(Publishers.MergeMany(CardLook.awaited(item, store: store, previews: showLinkPreview)).receive(on: DispatchQueue.main)) { _ in arrivals.value += 1 }
        .accessibilityLabel(item.title ?? item.shownText ?? item.kind.label)
    }
}

/// Header colours for clips not on a pinboard: a dark tone of the source app's icon colour, so clips
/// from one app look alike and the bright pinboard colours stand out.
enum AppTint {
    private static var colors: [String: Color] = [:]
    private static var icons: [String: NSImage] = [:]
    /// The hue of an app's icon; nil for a mostly grey one.
    private static var hues: [String: Double?] = [:]

    /// The app's colour, bright enough to show as a faint wash.
    static func wash(for item: ClipItem) -> Color? {
        hue(for: item).map { Color(hue: $0, saturation: 0.75, brightness: 0.9) }
    }

    private static func hue(for item: ClipItem) -> Double? {
        guard let id = item.sourceBundleID else { return nil }
        if let hue = hues[id] { return hue }
        let hue = icon(for: item).flatMap(dominantHue)
        hues[id] = .some(hue)
        return hue
    }

    static func icon(for item: ClipItem) -> NSImage? {
        guard let id = item.sourceBundleID else { return nil }
        if let icon = icons[id] { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[id] = icon
        return icon
    }

    static func color(for item: ClipItem) -> Color {
        let key = item.sourceBundleID ?? item.kind.rawValue
        if let color = colors[key] { return color }
        let color = hue(for: item).map { Color(hue: $0, saturation: 0.5, brightness: 0.36) } ?? fallback(key)
        colors[key] = color
        return color
    }

    /// The icon's dominant hue: saturated pixels vote into hue buckets and the biggest bucket wins.
    /// Averaging instead would turn multicoloured icons into mud. Mostly grey icons get nil.
    private static func dominantHue(_ image: NSImage) -> Double? {
        let side = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        let buckets = 24
        var votes = [Double](repeating: 0, count: buckets)
        var hueSum = [Double](repeating: 0, count: buckets)
        var total = 0.0
        for x in 0..<side {
            for y in 0..<side {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
                total += 1
                let s = c.saturationComponent, b = c.brightnessComponent
                guard s > 0.3, b > 0.25 else { continue }
                let i = min(Int(c.hueComponent * Double(buckets)), buckets - 1)
                votes[i] += s * b
                hueSum[i] += c.hueComponent * s * b
            }
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              // Slack's four colours each cover little of its white icon.
              votes[best] > total * 0.02 else { return nil }
        return hueSum[best] / votes[best]
    }

    /// A stable dark hue per app (or kind) for grey icons and clips without an app.
    private static func fallback(_ key: String) -> Color {
        let hash = key.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.45, brightness: 0.36)
    }
}

extension Pinboard {
    /// Bright colours that keep white header text readable.
    static let palette: [Color] = [
        Color(hue: 0.0, saturation: 0.72, brightness: 0.92),    // red
        Color(hue: 0.07, saturation: 0.8, brightness: 0.95),    // orange
        Color(hue: 0.12, saturation: 0.85, brightness: 0.88),   // amber
        Color(hue: 0.38, saturation: 0.7, brightness: 0.75),    // green
        Color(hue: 0.5, saturation: 0.75, brightness: 0.78),    // teal
        Color(hue: 0.6, saturation: 0.75, brightness: 0.92),    // blue
        Color(hue: 0.76, saturation: 0.62, brightness: 0.88),   // purple
        Color(hue: 0.9, saturation: 0.6, brightness: 0.92),     // pink
    ]

    var color: Color { Self.palette[((colorIndex % Self.palette.count) + Self.palette.count) % Self.palette.count] }
}

/// Name and colour form used to create or edit a pinboard.
struct PinboardEditor: View {
    let board: Pinboard?
    let onSave: (String, Int) -> Void
    @StateObject private var name = ViewState("")
    @StateObject private var colorIndex = ViewState(0)
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(board == nil ? "New Pinboard" : "Edit Pinboard").font(.system(size: 13, weight: .semibold))
            TextField("Name", text: $name.value)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(width: 236, height: 30)
                .background(Capsule().fill(Color(nsColor: .textBackgroundColor).opacity(0.7)))
                .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.05))
                .focused($nameFocused)
                .onSubmit(save)
            HStack(spacing: 8) {
                ForEach(Pinboard.palette.indices, id: \.self) { i in
                    Circle()
                        .fill(Pinboard.palette[i])
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.primary, lineWidth: colorIndex.value == i ? 2 : 0).padding(-3))
                        .onTapGesture { colorIndex.value = i }
                }
            }
            HStack(spacing: 6) {
                Spacer()
                CapsuleButton(title: board == nil ? "Create" : "Save", key: "↩", prominent: true, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .onAppear {
            name.value = board?.name ?? ""
            colorIndex.value = board?.colorIndex ?? Int.random(in: 0..<Pinboard.palette.count)
            // Ready to type the name at once.
            DispatchQueue.main.async { nameFocused = true }
        }
    }

    private func save() {
        let trimmed = name.value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed, colorIndex.value)
    }
}

extension Color {
    /// The same hue, a little darker and richer, for the far end of a gradient.
    var deeper: Color {
        let c = NSColor(self).usingColorSpace(.deviceRGB) ?? .systemBlue
        return Color(hue: c.hueComponent, saturation: min(c.saturationComponent * 1.05, 1),
                     brightness: c.brightnessComponent * 0.85)
    }
}

/// Dragging a card (see CardDragMonitor): other apps get the clip's content, PasteClip's pinboard
/// tabs and cards get its id, as this type.
enum ClipDrag {
    static let type = UTType(exportedAs: "io.github.cmdn-vinhdang.pasteclip.clip")

    /// Reads the dragged clip's id and hands it over on the main thread.
    static func receive(_ providers: [NSItemProvider], _ handle: @escaping (UUID) -> Void) -> Bool {
        receiveID(providers, of: type, handle)
    }

    /// Reads an id dragged as `type` and hands it over on the main thread. False if there is none.
    static func receiveID(_ providers: [NSItemProvider], of type: UTType, _ handle: @escaping (UUID) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type.identifier) })
        else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            DispatchQueue.main.async { handle(id) }
        }
        return true
    }
}

/// Dragging a pinboard tab onto another tab, to reorder the pinboards. Only PasteClip accepts it.
enum PinboardDrag {
    static let type = UTType(exportedAs: "io.github.cmdn-vinhdang.pasteclip.pinboard")

    static func provider(for board: Pinboard) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(board.id.uuidString.utf8), nil)
            return nil
        }
        return provider
    }

    /// Reads the dragged pinboard's id and hands it over on the main thread. False if it isn't one.
    static func receive(_ providers: [NSItemProvider], _ handle: @escaping (UUID) -> Void) -> Bool {
        ClipDrag.receiveID(providers, of: type, handle)
    }
}

/// Redraws its content when `object` changes, and nothing around it.
struct Watching<Object: ObservableObject, Content: View>: View {
    @ObservedObject var object: Object
    @ViewBuilder let content: (Object) -> Content

    init(_ object: Object, @ViewBuilder content: @escaping (Object) -> Content) {
        self.object = object
        self.content = content
    }

    var body: some View { content(object) }
}

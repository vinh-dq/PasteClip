import PasteClipCore
import SwiftUI

// The looping pictures at the top of Settings pages. Each shows the app as it looks now (washed
// cards, the charcoal tab, numbered rings) and changes with the settings below it.

/// A small screen that plays `content` on a loop, with a one-line caption under it.
/// `content` gets the loop position (0...1) and draws everything as a pure function of it, on a
/// canvas of `SettingsMetrics.content` × `demoHeight`.
private struct SettingDemo<Content: View>: View {
    let caption: String
    /// The moment it rests on, which tells the most by itself; also all that people see who want nothing moving.
    var still = 0.8
    @ViewBuilder let content: (Double) -> Content
    @StateObject private var start = ViewState(Date())
    /// After a few loops it rests on its result, so a Settings window left open costs nothing. Another
    /// choice, another page or coming back to the window plays it again.
    @StateObject private var rested = ViewState(false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    private let period = 6.5
    private let loops = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || rested.value || activeState == .inactive)) { timeline in
                let t = reduceMotion || rested.value ? still
                    : max(0, timeline.date.timeIntervalSince(start.value)).truncatingRemainder(dividingBy: period) / period
                ZStack(alignment: .topLeading) { content(t) }
                    .frame(width: SettingsMetrics.content, height: demoHeight, alignment: .topLeading)
            }
            .background(Wallpaper())
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: start.value) {
                rested.value = false
                try? await Task.sleep(for: .seconds(period * Double(loops)))
                if !Task.isCancelled { rested.value = true }
            }
            .onChange(of: activeState == .inactive) { _, away in if !away { start.value = Date() } }
            Text(caption).font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
    }
}

private let demoHeight: CGFloat = 216

private func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double {
    let x = min(max((t - from) / (to - from), 0), 1)
    return x * x * (3 - 2 * x)
}

/// Shown between two moments, fading at both.
private func shown(_ t: Double, _ from: Double, _ to: Double) -> Double {
    ramp(t, from, from + 0.04) * (1 - ramp(t, to, to + 0.05))
}

private func mix(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }

// MARK: - Parts

/// A picture drawn once: as SwiftUI gradients it was worked out again for every frame of the loop,
/// most of what the loop cost.
private struct Wallpaper: View {
    @Environment(\.colorScheme) private var colorScheme
    private static let light = picture(base: (0.66, 0.61, 0.93), left: (0.79, 0.74, 0.96), right: (0.95, 0.76, 0.86))
    private static let dark = picture(base: (0.14, 0.11, 0.32), left: (0.24, 0.19, 0.47), right: (0.42, 0.21, 0.38))

    var body: some View { Image(nsImage: colorScheme == .dark ? Self.dark : Self.light).resizable() }

    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)

    private static func picture(base: RGB, left: RGB, right: RGB) -> NSImage {
        let size = CGSize(width: SettingsMetrics.content, height: demoHeight)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage(size: size) }
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(srgbRed: base.r, green: base.g, blue: base.b, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        for (color, x, y, radius) in [(left, 0.12, 0.9, 330.0), (right, 0.92, 0.78, 260.0)] {
            let colors = [1, 0].map { CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: $0) }
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { continue }
            let center = CGPoint(x: size.width * x, y: size.height * y)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
        return context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
    }
}

/// Glass drawn, not real: a see-through fill lit from the top. Real glass is worked out again for
/// every frame of the loop.
private struct DemoGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content.background(
            shape.fill(dark ? Color(red: 0.24, green: 0.21, blue: 0.32).opacity(0.82) : Color(red: 0.95, green: 0.93, blue: 0.99).opacity(0.84))
                .shadow(color: Color(red: 0.2, green: 0.14, blue: 0.43).opacity(dark ? 0.5 : 0.22), radius: 9, y: 6)
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.3 : 0.95), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
        )
    }
}

private extension View {
    /// The panels for reading: nearly solid.
    func demoPaper(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(PanelBacking().clipShape(shape)
            .shadow(color: Color(red: 0.2, green: 0.14, blue: 0.43).opacity(0.28), radius: 10, y: 6)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.6), .clear], startPoint: .top, endPoint: .center), lineWidth: 1)))
    }

    func demoGlass<S: InsettableShape>(_ shape: S) -> some View { modifier(DemoGlass(shape: shape)) }
    func demoGlass(radius: CGFloat) -> some View { demoGlass(RoundedRectangle(cornerRadius: radius, style: .continuous)) }
}

/// A plain window of some app.
private struct MiniWindow<Content: View>: View {
    let app: String
    var size = CGSize(width: 270, height: 120)
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.primary.opacity(0.15)).frame(width: 6, height: 6) }
                Text(app).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            }
            .padding(.horizontal, 8).frame(height: 18)
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) { content }.font(.system(size: 9.5)).padding(11)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color(nsColor: .textBackgroundColor))
            .shadow(color: .black.opacity(0.18), radius: 9, y: 6))
    }
}

private struct DemoPointer: View {
    var body: some View {
        Image(nsImage: NSCursor.arrow.image).resizable().aspectRatio(contentMode: .fit).frame(height: 22)
    }
}

/// Keys pressed at `at`: they come in shortly before, dip, and go.
private struct DemoKeys: View {
    let keys: [String]
    let t: Double
    let at: Double

    var body: some View {
        KeyCaps(keys: keys, size: 28)
            .scaleEffect(1 - 0.1 * ramp(t, at, at + 0.015) * (1 - ramp(t, at + 0.03, at + 0.05)), anchor: .bottom)
            .opacity(shown(t, at - 0.07, at + 0.08))
    }
}

private struct DemoChip: View {
    let text: String
    var on = false
    var size: CGFloat = 8.5
    /// Behind the one that's on.
    var tint = Color.accentColor

    var body: some View {
        Text(text).font(.system(size: size, weight: .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(!on ? Color.primary : tint == .ink ? .onInk : .white)
            .padding(.horizontal, size * 0.95).padding(.vertical, size * 0.32)
            .background(Capsule().fill(on ? tint : Color.primary.opacity(0.08)))
    }
}

private struct DemoToast: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill").font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 13).frame(height: 30).demoGlass(Capsule())
    }
}

// MARK: - Shelf

private struct DemoClip: Identifiable {
    let id: Int
    let app: String
    let color: Color
    let text: String
    var isImage = false

    static let all = [
        DemoClip(id: 0, app: "Slack", color: Color(red: 0.88, green: 0.27, blue: 0.48), text: "The new build fixes the login issue."),
        DemoClip(id: 1, app: "Mail", color: Color(red: 0.11, green: 0.55, blue: 0.97), text: "I've sent the updated test plan."),
        DemoClip(id: 2, app: "Screenshot", color: Color(red: 0.48, green: 0.25, blue: 0.88), text: "", isImage: true),
        DemoClip(id: 3, app: "Chrome", color: Color(red: 0.95, green: 0.72, blue: 0.02), text: "Human Interface Guidelines"),
        DemoClip(id: 4, app: "Notes", color: Color(red: 0.95, green: 0.72, blue: 0.02), text: "Họp thứ Sáu 15:00"),
        DemoClip(id: 5, app: "Slack", color: Color(red: 0.88, green: 0.27, blue: 0.48), text: "明日のリリースについて"),
    ]
}

private struct DemoCard: View {
    let clip: DemoClip
    let picked: Bool
    var marked = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1.5).fill(clip.color).frame(width: 5, height: 5)
                Text(clip.app).font(.system(size: 6.5, weight: .semibold))
                Spacer(minLength: 0)
                if marked { AISymbol(size: 5.5) }
                Text("\(clip.id + 1)m").font(.system(size: 5.5)).foregroundStyle(.quiet)
            }
            // A picture goes on to the card's edges.
            if clip.isImage { DemoPicture().padding(.horizontal, -5) } else {
                Text(clip.text).font(.system(size: 6)).lineLimit(3)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 5).padding(.top, 4)
        .frame(maxWidth: .infinity).frame(height: 36, alignment: .topLeading)
        .background(shape.fill(Color(nsColor: .textBackgroundColor)).overlay(shape.fill(LinearGradient(colors: [clip.color.opacity(0.14), clip.color.opacity(0)], startPoint: .top, endPoint: .center))))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
        .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(Color.accentColor, lineWidth: picked ? 1.4 : 0).padding(-1.8))
    }
}

private struct DemoPicture: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.65, green: 0.18, blue: 0.83), Color(red: 1, green: 0.23, blue: 0.37), Color(red: 1, green: 0.6, blue: 0.18)], startPoint: .top, endPoint: .bottom))
    }
}

/// The frame with the picked clip, and the cards beside it.
private struct DemoShelf: View {
    let picked: Int
    /// What AI answered, as far as it's written, in place of the clip.
    var answer: String?
    /// The list of what can be asked, and how far one of it is pointed out.
    var list = 0.0, chosen = 0.0
    /// Paste is being pressed.
    var pressed = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Text("Search").font(.system(size: 8, weight: .medium)).foregroundStyle(.quiet)
                    .padding(.leading, 8).frame(width: 62, height: 16, alignment: .leading)
                    .background(BarFill())
                DemoChip(text: "History", on: true, size: 8, tint: .ink)
                board("Work", NoteColor.red.color)
                board("Snippets", NoteColor.green.color)
            }
            HStack(alignment: .top, spacing: 9) {
                frame.zIndex(1)
                VStack(spacing: 7) { ForEach([0, 3], id: \.self) { row in HStack(spacing: 7) { ForEach(DemoClip.all[row..<row + 3]) { DemoCard(clip: $0, picked: $0.id == picked, marked: answer != nil && $0.id == picked) } } } }
            }
        }
        .padding(.leading, 8).padding(.trailing, 11).padding(.vertical, 8)
        .frame(width: SettingsMetrics.content - 20, height: 120, alignment: .topLeading)
        .demoGlass(radius: 15)
    }

    private var frame: some View {
        let clip = DemoClip.all[picked], shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1.5).fill(clip.color).frame(width: 6, height: 6)
                Text(clip.app).font(.system(size: 7.5, weight: .semibold))
                Spacer(minLength: 0)
                if answer != nil {
                    HStack(spacing: 4) {
                        Text("Original").foregroundStyle(.quiet)
                        Text("Rewrite").padding(.horizontal, 4).frame(height: 8).background(RaisedFill(shape: Capsule(), dark: 0.16))
                    }
                    .font(.system(size: 5.5, weight: .semibold)).padding(.leading, 4).padding(.trailing, 1).frame(height: 10).background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                ForEach(["square.on.square", answer == nil ? "pencil" : "bubble.left", "ellipsis"], id: \.self) { Image(systemName: $0).font(.system(size: 5, weight: .semibold)).foregroundStyle(.quiet).frame(width: 7) }
            }
            if clip.isImage { DemoPicture() } else { Text(answer ?? clip.text).font(.system(size: 7)).lineLimit(4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            // One row, which the field has to itself while something is asked.
            ZStack(alignment: .leading) {
                HStack(spacing: 3) {
                    Text("Paste").font(.system(size: 6.5, weight: .semibold)).foregroundStyle(.onInk).frame(width: 28, height: 13).background(Capsule().fill(Color.ink)).scaleEffect(1 - 0.08 * pressed)
                    ask("Ask AI…")
                    ForEach(answer == nil ? ["Summarize", "Translate"] : ["Shorter", "In detail"], id: \.self) { Text($0).font(.system(size: 5.8, weight: .medium)).lineLimit(1).frame(width: 38, height: 13).background(RaisedFill(shape: Capsule())) }
                }
                .opacity(1 - list)
                ask("Ask AI about it…").opacity(list)
            }
            .overlay(alignment: .bottomLeading) { if list > 0 { asks.opacity(list).offset(y: -16) } }
        }
        .padding(6).frame(width: 168, height: 81, alignment: .topLeading)
        .background(shape.fill(Color(nsColor: .textBackgroundColor)).overlay(shape.fill(LinearGradient(colors: [clip.color.opacity(0.1), clip.color.opacity(0)], startPoint: .top, endPoint: .center))).shadow(color: .black.opacity(0.12), radius: 3, y: 1.5))
    }

    private func ask(_ words: String) -> some View {
        HStack(spacing: 2.5) {
            AISymbol(size: 6)
            Text(words).font(.system(size: 6)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5).frame(height: 13).background(Capsule().fill(Color.field)).aiRim(Capsule(), width: 0.8)
    }

    private var asks: some View {
        let names = ["Summarize", "Translate", "Rewrite", "Fix grammar", "Explain", "Key points"]
        return VStack(spacing: 1) {
            ForEach([0, 3], id: \.self) { row in
                HStack(spacing: 1) {
                    ForEach(row..<row + 3, id: \.self) { i in
                        HStack(spacing: 0) {
                            Text(names[i]).lineLimit(1).fixedSize()
                            Spacer(minLength: 0)
                            Text("\(i + 1)").font(.system(size: 5, weight: .semibold)).foregroundStyle(.quiet).frame(width: 7, height: 7).background(RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color.primary.opacity(0.07)))
                        }
                        .padding(.horizontal, 3).frame(width: 49, height: 14)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(i == 2 ? 0.1 * chosen : 0)))
                    }
                }
            }
        }
        .font(.system(size: 6, weight: .medium)).padding(3).demoPaper(radius: 7).fixedSize()
    }

    private func board(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(name).font(.system(size: 8, weight: .semibold))
        }
    }
}

/// The shelf opens, a clip is picked, and Return pastes it, or copies it for ⌘V.
struct ShelfPreview: View {
    let edge: ShelfEdge
    let mode: PasteMode
    let openKeys: [String]

    var body: some View {
        let bottom = edge == .bottom, copies = mode == .clipboard
        SettingDemo(caption: copies ? "Open, pick, Return. It's copied: press ⌘V where you want it."
                                    : "Open, pick, Return. It lands in the app you were using.", still: 0.42) { t in
            let up = ramp(t, 0.1, 0.17) * (1 - ramp(t, 0.54, 0.6))
            MiniWindow(app: "Mail") {
                Text("To: Team").foregroundStyle(.secondary)
                Text(DemoClip.all[1].text).opacity(copies ? ramp(t, 0.8, 0.82) : ramp(t, 0.58, 0.61))
            }
            .offset(x: 164, y: bottom ? 14 : 82)
            DemoShelf(picked: t < 0.29 ? 0 : 1)
                .offset(x: 10, y: (bottom ? 88 : 8) + (1 - up) * (bottom ? 150 : -150))
            Group {
                DemoKeys(keys: openKeys, t: t, at: 0.08).frame(width: 150, alignment: .trailing).offset(x: 4)
                DemoKeys(keys: ["→"], t: t, at: 0.29).offset(x: 448)
                DemoKeys(keys: ["↩"], t: t, at: 0.5).offset(x: 448)
                if copies { DemoKeys(keys: ["⌘", "V"], t: t, at: 0.79).offset(x: 448) }
            }
            .offset(y: bottom ? 40 : 152)
        }
        .id("\(edge)\(mode)")
    }
}

// MARK: - Screenshots

/// An area is dragged; then what the setting says happens.
struct ScreenshotPreview: View {
    let action: ScreenshotAction

    private var caption: String {
        switch action {
        case .offer: return "Drag an area. A card offers what to do next."
        case .copy: return "Drag an area. It's copied and kept as a clip."
        case .edit: return "Drag an area. It opens for marking up."
        case .float: return "Drag an area. It stays on the screen, above other windows."
        }
    }

    var body: some View {
        SettingDemo(caption: caption) { t in
            let k = ramp(t, 0.14, 0.38), picking = shown(t, 0.06, 0.44)
            let area = CGSize(width: mix(4, 288, k), height: mix(4, 136, k))
            let result = shown(t, 0.51, 0.92)
            MiniWindow(app: "Chrome") { report(1) }.offset(x: 60, y: 40)

            Color.black.opacity(0.36)
                .overlay(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5).frame(width: area.width, height: area.height).offset(x: 51, y: 32).blendMode(.destinationOut)
                }
                .compositingGroup()
                .opacity(picking)
            RoundedRectangle(cornerRadius: 5).strokeBorder(.white, lineWidth: 1.5)
                .frame(width: area.width, height: area.height).offset(x: 51, y: 32).opacity(picking)
            DemoPointer().offset(x: 51 + area.width - 5, y: 32 + area.height - 4).opacity(picking)

            switch action {
            case .offer:
                VStack(spacing: 6) {
                    picture.frame(height: 70)
                    HStack(spacing: 0) {
                        ForEach(ScreenshotOffer.Choice.allCases, id: \.self) { choice in
                            VStack(spacing: 3) {
                                if choice == .ask { AISymbol(size: 9) } else { Image(systemName: choice.symbol).font(.system(size: 9, weight: .medium)) }
                                Text(choice.title).font(.system(size: 7, weight: .medium)).lineLimit(1).fixedSize()
                            }
                            .frame(maxWidth: .infinity).frame(height: 26, alignment: .bottom)
                        }
                    }
                }
                .padding(7).frame(width: 206).demoGlass(radius: 15).offset(x: 378, y: 98).opacity(result)
            case .copy:
                DemoToast(text: "Copied").offset(x: 420, y: 94).opacity(result)
            case .edit:
                VStack(spacing: 7) {
                    HStack(spacing: 9) {
                        ForEach(["arrow.up.right", "rectangle", "textformat", "highlighter", "crop"], id: \.self) { name in
                            Image(systemName: name).font(.system(size: 9, weight: .semibold))
                                .frame(width: 20, height: 20).pickedCapsule(name == "rectangle")
                        }
                    }
                    picture.overlay(alignment: .topLeading) {
                        let drawn = ramp(t, 0.62, 0.74)
                        RoundedRectangle(cornerRadius: 3).strokeBorder(TimerWidget.alert, lineWidth: 2)
                            .frame(width: 8 + 84 * drawn, height: 6 + 14 * drawn).offset(x: 6, y: 6).opacity(ramp(t, 0.6, 0.63))
                    }
                }
                .padding(9).frame(width: 250, height: 156).demoGlass(radius: 15).offset(x: 334, y: 30).opacity(result)
            case .float:
                let moved = ramp(t, 0.62, 0.8)
                picture.frame(width: 288, height: 136)
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 8)
                    .offset(x: 51 + 230 * moved, y: 32 + 22 * moved).opacity(result)
                DemoPointer().offset(x: 210 + 230 * moved, y: 116 + 22 * moved).opacity(shown(t, 0.57, 0.88))
            }
        }
        .id(action)
    }

    private var picture: some View {
        VStack(alignment: .leading, spacing: 3) { report(1) }
            .font(.system(size: 9)).padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
    }

    @ViewBuilder private func report(_ scale: CGFloat) -> some View {
        Text("Weekly report").font(.system(size: 13 * scale, weight: .bold))
        Text("Active users grew by 12% this week.")
    }
}

// MARK: - Translation

/// Text is selected and translated; the number keys pick another language of the list.
struct TranslationPreview: View {
    let targets: [String]
    let keys: [String]

    private static let samples = [
        "vi": "Cảm ơn bạn đã xử lý nhanh!", "en": "Thanks for the quick turnaround!", "ja": "迅速なご対応ありがとうございます！",
        "zh-Hans": "谢谢你这么快处理！", "zh-Hant": "謝謝你這麼快處理！", "ko": "빠르게 처리해 주셔서 감사합니다!",
        "th": "ขอบคุณที่จัดการอย่างรวดเร็ว!", "id": "Terima kasih atas respons cepatnya!", "fr": "Merci pour votre rapidité !",
        "de": "Danke für die schnelle Erledigung!", "es": "¡Gracias por la rapidez!", "it": "Grazie per la rapidità!",
        "pt": "Obrigado pela rapidez!", "ru": "Спасибо за быструю работу!",
    ]

    var body: some View {
        // Into English first, the text is Vietnamese; otherwise it's English.
        let source = targets.first == "en" ? "vi" : "en"
        let text = Self.samples[source] ?? ""
        let into = Array(targets.filter { $0 != source }.prefix(3))
        SettingDemo(caption: into.count > 1 ? "Select, press the shortcut. A number key picks another language, ⌘Return pastes it."
                                            : "Select, press the shortcut. ⌘Return pastes the translation in its place.") { t in
            let second = into.count > 1 && t > 0.7
            let target = into.isEmpty ? targets.first ?? "vi" : into[second ? 1 : 0]
            let selected = ramp(t, 0.06, 0.2)
            MiniWindow(app: "Slack") {
                Text("Emily").font(.system(size: 9.5, weight: .bold))
                Text(text).background(alignment: .leading) {
                    GeometryReader { Color.accentColor.opacity(0.3).frame(width: $0.size.width * selected) }
                }
            }
            .offset(x: 30, y: 26)
            DemoKeys(keys: keys, t: t, at: 0.3).offset(x: 110, y: 164)
            DemoKeys(keys: ["2"], t: t, at: 0.68).opacity(into.count > 1 ? 1 : 0).offset(x: 524, y: 172)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(Translator.name(of: source)).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 6.5, weight: .bold)).foregroundStyle(.secondary).padding(.horizontal, 3)
                    ForEach(into, id: \.self) { DemoCode(text: Translator.shortName(of: $0), on: $0 == target) }
                }
                Text(text).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 7)
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.75).padding(.top, 6)
                Text(Self.samples[target] ?? "").font(.system(size: 12.5)).lineLimit(1).padding(.top, 8)
                    .opacity(ramp(t, 0.42, 0.47) * (into.count > 1 ? 1 - shown(t, 0.67, 0.7) : 1))
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    Spacer(minLength: 0)
                    Image(systemName: "bubble.left").font(.system(size: 6.5, weight: .medium))
                    Text("Chat").font(.system(size: 8, weight: .medium))
                }
                .foregroundStyle(.secondary).padding(.trailing, 4).padding(.bottom, 5)
                DemoAnswerBar(hint: "Change it, or ask anything…")
            }
            .padding(12).frame(width: 292, height: 134, alignment: .topLeading).demoPaper(radius: 15)
            .offset(x: 272, y: 34).opacity(shown(t, 0.35, 0.94))
        }
        .id(targets)
    }
}

// MARK: - AI

/// The bar at the bottom of an answer: the field for AI, Copy and Paste.
private struct DemoAnswerBar: View {
    let hint: String
    /// Paste is being pressed.
    var pressed = 0.0

    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 4) {
                AISymbol(size: 7.5)
                Text(hint).font(.system(size: 8.5)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 21).background(Capsule().fill(Color.field)).aiRim(Capsule(), width: 1)
            Text("Copy").font(.system(size: 9, weight: .semibold))
            Text("Paste").font(.system(size: 9, weight: .semibold)).foregroundStyle(.onInk)
                .padding(.horizontal, 10).frame(height: 21).background(Capsule().fill(Color.ink))
                .scaleEffect(1 - 0.08 * pressed)
        }
    }
}

/// A language or a suggestion, as quiet as in the panels: grey when picked, an outline when offered.
private struct DemoCode: View {
    let text: String
    var on = false
    var outlined = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text).font(.system(size: 8.5, weight: .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(on || outlined ? Color.primary : Color.secondary)
            .padding(.horizontal, 7).frame(height: 17)
            .background { if on || outlined { RaisedFill(shape: Capsule(), dark: on ? 0.12 : 0) } }
            .overlay(Capsule().strokeBorder(Color.primary.opacity(outlined && colorScheme == .dark ? 0.15 : 0), lineWidth: 0.75))
    }
}

/// A on a clip lists what can be asked, a number picks it, and the answer stands in the clip's place: Return pastes it.
struct AIPreview: View {
    /// Who answers, as the caption says it.
    let provider: String

    private static let answer = "I've just shared the updated test plan. Let me know if you have any questions."

    var body: some View {
        SettingDemo(caption: "Press A on a clip, then a number. \(provider == "On this Mac" ? "This Mac" : provider) answers right there, and Return pastes it.", still: 0.68) { t in
            let up = ramp(t, 0.02, 0.09) * (1 - ramp(t, 0.8, 0.86)), typed = Int(Double(Self.answer.count) * min(max((t - 0.42) / 0.16, 0), 1))
            MiniWindow(app: "Mail") {
                Text("To: Team").foregroundStyle(.secondary)
                Text(Self.answer).fixedSize(horizontal: false, vertical: true).opacity(ramp(t, 0.84, 0.87))
            }
            .offset(x: 200, y: 14)
            DemoShelf(picked: 1, answer: t > 0.38 ? String(Self.answer.prefix(typed)) : nil, list: shown(t, 0.17, 0.35), chosen: ramp(t, 0.3, 0.32), pressed: ramp(t, 0.755, 0.765) * (1 - ramp(t, 0.78, 0.8)))
                .offset(x: 10, y: 88 + (1 - up) * 150)
            DemoKeys(keys: ["A"], t: t, at: 0.15).offset(x: 150, y: 34)
            DemoKeys(keys: ["3"], t: t, at: 0.31).offset(x: 150, y: 34)
            DemoKeys(keys: ["↩"], t: t, at: 0.75).offset(x: 150, y: 34)
        }
        .id(provider)
    }
}

// MARK: - Timer

/// Rings drain green, yellow, red; one runs out, glows, and is opened.
struct TimerPreview: View {
    let vertical: Bool
    let scale: Double
    let count: Int
    let look: AppAppearance
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // A column has the height of the picture to fit in, with two rings at least.
        let d = min(8 + 44 * scale, vertical ? 57 : 100), step = d + 7
        let rings = min(count, 4, vertical ? Int((demoHeight - 24) / step) - 1 : 4)
        let origin = vertical ? CGPoint(x: 200, y: demoHeight - 14 - d) : CGPoint(x: 120, y: 134 - d / 2 + 20)
        SettingDemo(caption: "When time's up, the ring glows until you click it.") { t in
            let end = 0.46, due = t >= end, opened = t > 0.7
            let first = CGPoint(x: origin.x + (vertical ? 0 : step), y: origin.y - (vertical ? step : 0))
            Group {
                Image(systemName: "plus").font(.system(size: d * 0.34, weight: .medium))
                    .frame(width: d, height: d).demoGlass(Circle()).offset(x: origin.x, y: origin.y)
                ForEach(0..<max(rings, 1), id: \.self) { i in
                    let left = i == 0 ? max(0, 0.9 * (1 - t / end)) : [0, 0.47, 0.7, 0.92][i] - t * 0.08
                    let out = i == 0 && due
                    ring(d, left: out ? 1 : left, red: out, label: out ? (opened ? "0" : "!") : "\(i == 0 ? max(1, Int((left * 25).rounded(.up))) : [0, 14, 36, 52][i])",
                         glow: out && !opened ? 0.55 + 0.45 * sin(t * 70) : 0)
                        .offset(x: origin.x + (vertical ? 0 : step * Double(i + 1)), y: origin.y - (vertical ? step * Double(i + 1) : 0))
                }
                popup.offset(x: vertical ? first.x + d + 12 : first.x - step, y: vertical ? first.y + d / 2 - 23 : first.y - 56)
                    .opacity(shown(t, 0.7, 0.93))
            }
            .environment(\.colorScheme, look == .system ? colorScheme : look == .dark ? .dark : .light)
            .foregroundStyle(look == .system ? Color.primary : look == .dark ? .white : .black)
            let k = ramp(t, 0.54, 0.67)
            DemoPointer().offset(x: mix(500, first.x + d * 0.62, k), y: mix(180, first.y + d * 0.62, k))
                .opacity(shown(t, 0.5, 0.88))
        }
        .id(vertical)
    }

    private func ring(_ d: Double, left: Double, red: Bool, label: String, glow: Double) -> some View {
        let line = d * 0.106
        let tone: Color = switch TimerMath.tone(progress: left) {
        case .green where !red: Color(nsColor: .systemGreen)
        case .yellow where !red: Color(nsColor: .systemYellow)
        default: TimerWidget.alert
        }
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.13), lineWidth: line)
            Circle().trim(from: 0, to: max(left, 0.01)).stroke(tone, style: StrokeStyle(lineWidth: line, lineCap: .round)).rotationEffect(.degrees(-90))
            Text(verbatim: label).font(.system(size: d * (red ? 0.36 : 0.3), weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(red ? TimerWidget.alert : Color.primary.opacity(0.92))
        }
        .padding(d * 0.13).frame(width: d, height: d)
        .demoGlass(Circle())
        .background(Circle().fill(TimerWidget.alert.opacity(0.7 * glow)).blur(radius: 7).scaleEffect(1.12))
    }

    private var popup: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Review PR").font(.system(size: 12.5, weight: .semibold))
                Text("Time's up · 15:40").font(.system(size: 10, weight: .medium)).opacity(0.62)
            }
            Spacer(minLength: 0)
            Text("+5 min").font(.system(size: 11, weight: .semibold)).padding(.horizontal, 11).frame(height: 33)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 33, height: 33).background(Circle().fill(Color.accentColor))
        }
        .padding(.leading, 18).padding(.trailing, 7).frame(width: 262, height: 46).demoGlass(Capsule())
    }
}

// MARK: - Notes

/// The bar on the edge opens into titled tabs when the pointer rests on it.
struct NotesPreview: View {
    let edge: NotesEdge
    let placement: NotesPlacement
    let timerTab: Color

    var body: some View {
        let right = edge == .right
        let rows: [(String, Color)] = [("Timer", timerTab), ("Release checklist", NoteColor.yellow.color), ("Ideas", NoteColor.pink.color),
                                       ("Họp thứ Sáu", NoteColor.teal.color), ("Shopping", NoteColor.green.color)]
        let height = Double(rows.count) * 26 + 6
        let top = placement == .top ? 12 : placement == .center ? (demoHeight - height) / 2 : demoHeight - height - 12
        SettingDemo(caption: "Rest the pointer on the bar and it opens into your notes.", still: 0.6) { t in
            let open = ramp(t, 0.27, 0.36) * (1 - ramp(t, 0.84, 0.92))
            MiniWindow(app: "Safari") {
                Text("Reading").font(.system(size: 13, weight: .bold))
                Text("The notes bar stays out of the way until you need it.")
            }
            .offset(x: 164, y: 48)
            UnevenRoundedRectangle(topLeadingRadius: right ? 7 : 0, bottomLeadingRadius: right ? 7 : 0,
                                   bottomTrailingRadius: right ? 0 : 7, topTrailingRadius: right ? 0 : 7, style: .continuous)
                .fill(.black.opacity(0.42)).frame(width: 12, height: height)
                .offset(x: right ? SettingsMetrics.content - 12 : 0, y: top).opacity(1 - open)
            VStack(alignment: right ? .trailing : .leading, spacing: 4) {
                ForEach(rows, id: \.0) { row in
                    let r = 2.5 + 5 * open
                    let shape = UnevenRoundedRectangle(topLeadingRadius: right ? r : 2, bottomLeadingRadius: right ? r : 2,
                                                       bottomTrailingRadius: right ? 2 : r, topTrailingRadius: right ? 2 : r, style: .continuous)
                    Text(row.0).font(.system(size: 9.5, weight: .semibold)).lineLimit(1).fixedSize()
                        .foregroundStyle(.black.opacity(0.78)).opacity(ramp(open, 0.5, 1))
                        .padding(.horizontal, 10)
                        .frame(width: 5 + 135 * open, height: 22, alignment: right ? .leading : .trailing)
                        .background(shape.fill(row.1).overlay(shape.fill(.white.opacity(0.42 * open))))
                        .clipShape(shape)
                }
            }
            .padding(right ? .trailing : .leading, 3.5 * (1 - open))
            .frame(width: SettingsMetrics.content, alignment: right ? .trailing : .leading)
            .offset(y: top + 5)
            let k = ramp(t, 0.08, 0.24)
            DemoPointer().offset(x: mix(300, right ? SettingsMetrics.content - 22 : 6, k), y: mix(170, top + 66, k))
        }
        .id("\(edge)\(placement)")
    }
}

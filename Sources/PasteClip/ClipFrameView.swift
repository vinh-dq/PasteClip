import AppKit
import PasteClipCore
import SwiftUI
import Translation

/// The frame at the left of the shelf: the chosen clip, and all that is done with it. Space makes it larger, over the cards;
/// its buttons stay exactly where they are, at the edge of the screen the shelf is on.
struct ClipFrameView: View {
    static let width: CGFloat = 440, largeWidth: CGFloat = 740, tallest: CGFloat = 624
    static let corner: CGFloat = 18
    private static let padding: CGFloat = 12
    /// The row of what is done at once: Paste, the field for AI taking what is left, and the likeliest questions, each at least
    /// as wide as the usual ones, so that they lie in the same places from clip to clip.
    private static let gap: CGFloat = 8, pasteWidth: CGFloat = 96, chipWidth: CGFloat = 86, leastField: CGFloat = 108

    @ObservedObject var frame: FrameModel
    @ObservedObject var ask: CardPanelModel
    @ObservedObject var state: ShelfState
    @ObservedObject var store: ClipStore
    @ObservedObject var settings: AppSettings
    let actions: FrameActions
    /// Its height in the shelf, and made larger.
    let height: CGFloat, largeHeight: CGFloat
    private enum Field { case ask, name, body }
    @FocusState private var focus: Field?
    @StateObject private var overflows = ViewState(false)
    /// The line pointed at in the list beside a picture.
    @StateObject private var line = ViewState<Int?>(nil)
    @Environment(\.colorScheme) private var colorScheme

    private var large: Bool { state.enlarged }
    private var writes: Bool { state.editing || state.composing }
    private var atTop: Bool { settings.shelfEdge == .top }
    private var item: ClipItem? { frame.item }
    /// Two beside each other need the large one; made small again it shows the answer.
    private var side: FrameModel.Side { frame.made == nil ? .original : frame.side == .both && !large ? .made : frame.side }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header.zIndex(1)
            // What is pressed stays by the shelf's edge, whichever that is, as the content grows away from it.
            if atTop {
                actionRow.zIndex(2)
                content
            } else {
                content
                actionRow.zIndex(2)
            }
        }
        // The icon at its start as far from the top as from the side.
        .padding([.horizontal, .bottom], Self.padding).padding(.top, 9.5)
        .frame(width: large ? Self.largeWidth : Self.width, height: large ? largeHeight : height)
        .background { surface }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.place = $0 }
        .contentShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        // Before macOS 26 Apple translates only for a view.
        .modifier(AppleTranslates(model: { if case .translation(let model) = frame.made { model } else { nil } }()))
        .onChange(of: ask.focusRequest) { if ask.takeFocus() { focus = .ask } }
        .onChange(of: ask.blurRequest) { if focus == .ask { focus = nil } }
        .onChange(of: state.renamingID) { _, id in if id == nil, focus == .name { focus = nil } }
        .onChange(of: writes) { _, on in if !on { focus = nil } }
        .onChange(of: focus) { old, new in
            state.typesQuestion = new == .ask
            if new == .ask, !frame.listShown { frame.openList() }
            // Left for something else in the shelf: the list has nothing to be there for.
            if old == .ask, new != .ask, frame.listShown { frame.closeList() }
        }
    }

    private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        let tint = item.flatMap { one in one.pinboardID.flatMap(store.pinboard(withID:))?.color ?? AppTint.wash(for: one) }
        return ZStack {
            shape.fill(colorScheme == .dark ? Color(nsColor: .hex(0x2C2C31)) : Color(nsColor: .hex(large ? 0xFBFBFD : 0xFCFCFE)))
            if let tint { shape.fill(LinearGradient(stops: [.init(color: tint.opacity(colorScheme == .dark ? 0.12 : 0.09), location: 0), .init(color: tint.opacity(0), location: 0.46)], startPoint: .top, endPoint: .bottom)) }
            shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.09) : .shade.opacity(0.11), lineWidth: 0.5)
        }
        .compositingGroup()
        .shadow(color: large ? .black.opacity(colorScheme == .dark ? 0.5 : 0.24) : .shade.opacity(0.13), radius: large ? 22 : 6, y: large ? 12 : 4)
        .shadow(color: .black.opacity(large ? 0.1 : 0), radius: 5, y: 2)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 7) {
            if state.composing {
                Image(systemName: "square.and.pencil").font(.system(size: 12, weight: .semibold)).foregroundStyle(.quiet).frame(width: 19)
                ComposedName(draft: frame.draft)
            } else if frame.several {
                Image(systemName: "square.stack").font(.system(size: 13, weight: .medium)).foregroundStyle(.quiet).frame(width: 19)
                Text("\(frame.items.count) clips").font(.system(size: 13, weight: .semibold))
            } else if let item {
                ClipIcon(item: item, size: 19)
                name(item)
                // With an answer to go back and forth to, there's no room for more in the small one.
                if large || frame.made == nil { Text(details(item)).font(.system(size: 11)).foregroundStyle(.quiet).lineLimit(1).monospacedDigit() }
            }
            Spacer(minLength: 0)
            if !writes, item != nil || frame.several {
                if large, zooms { ZoomSegments(zoom: frame.zoom, reading: frame.zoom.reading) }
                if frame.made != nil { sides }
            }
            HStack(spacing: 0) {
                if !writes, !frame.items.isEmpty {
                    let waits = frame.showsMade && frame.usable == nil
                    if labelled.isEmpty {
                        QuietButton(symbol: "square.on.square", help: "Copy (⌘C)") { actions.copy() }.disabled(waits)
                        if let third { QuietButton(symbol: third.symbol, help: third.help, action: third.press) }
                    }
                    QuietButton(symbol: "ellipsis", help: "More: rename, pin, float, delete…") { actions.menu() }
                }
                if item != nil || state.composing {
                QuietButton(symbol: large ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", help: large ? "Smaller (Space)" : "Larger (Space)") { state.enlarge(!large) }
                }
            }
            .padding(.trailing, -5)
        }
        .frame(height: 24)
    }

    @ViewBuilder private func name(_ item: ClipItem) -> some View {
        if state.renamingID == item.id {
            NameField(item: item, store: store, focus: $focus, field: .name) { if state.renamingID == item.id { state.renamingID = nil } }
        } else {
            Text(item.title ?? item.secret ?? item.sourceName ?? item.kind.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: large ? 240 : frame.made == nil || writes ? 140 : 74, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
                .onTapGesture { state.startRenaming(state.selection) }
                .help("Click to rename (⌘R)")
        }
    }

    private var sides: some View {
        // Two beside each other for one clip: several have no one place to look at.
        let both = item != nil
        let place = switch side { case .original: 0; case .made: 1; case .both: 2 }
        return FrameSegments(choices: ["Original", madeName] + (both ? ["Both"] : []), picked: place, steady: 82) { frame.show([.original, .made, .both][$0]) }
    }

    private var madeName: String {
        switch frame.made {
        case .answer(let model):
            // A question of one's own is long; "Answer" says as much.
            let name = model.turns.last?.question ?? model.title
            return name.count <= 14 ? name : "Answer"
        case .translation(let model): return Translator.shortName(of: model.target)
        case .picture(let picture): return picture.language.map(Translator.shortName) ?? "Translation"
        case nil: return ""
        }
    }

    /// A picture in the large frame can be looked at as closely as one likes.
    private var zooms: Bool {
        guard frame.items.count == 1, let path = frame.picturePath, FileThumbnails.pixelSize(of: path) != nil else { return false }
        return side == .both || showsPicture
    }
    private var showsPicture: Bool { if frame.showsMade { if case .picture = frame.made { true } else { false } } else { true } }

    private func details(_ item: ClipItem) -> String {
        var parts: [String] = []
        if let path = frame.picturePath, let size = FileThumbnails.pixelSize(of: path) { parts.append("\(Int(size.width)) × \(Int(size.height))") }
        else if item.kind == .text { parts.append("\(FrameText.length(of: item).formatted()) characters") }
        if frame.files.count > 1 { parts.insert("\(frame.file + 1) of \(frame.files.count) files", at: 0) }
        parts.append(item.date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        return parts.joined(separator: " · ")
    }

    // MARK: - Content

    private var content: some View {
        VStack(spacing: 8) {
            shownContent
            if !writes, frame.secretQuestion == nil, let secret = frame.secret { SecretRow(item: secret, isShown: frame.uncovered == secret.id, toggle: frame.toggleSecret, keep: frame.keepSecret) }
        }
    }

    private var shownContent: some View {
        ZStack(alignment: .topLeading) {
            if writes { editor } else if let question = frame.secretQuestion { SecretAsked(question: question) } else if frame.items.isEmpty { empty } else if side == .both { both } else if frame.showsMade { made } else { original }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if !large, !writes, frame.secretQuestion == nil, overflows.value, readsOn {
                ReadAll { state.enlarge(true) }.padding(2)
            }
        }
        .clipped()
    }

    private var readsOn: Bool {
        if frame.showsMade { if case .picture = frame.made { return false } else { return frame.usable != nil } }
        return item?.kind == .text || frame.picturePath.flatMap(FileThumbnails.pixelSize(of:)).map(FramePicture.isTall) == true
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: state.query.pinboardID == nil ? "tray" : "pin").font(.system(size: 24))
            Text(emptyMessage).font(.system(size: 13)).multilineTextAlignment(.center)
        }
        .foregroundStyle(.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        if !state.query.text.isEmpty || state.query.hasFilters { return "No matches" }
        if state.query.pinboardID != nil { return "This pinboard is empty.\nDrag a card onto its tab to add it." }
        return "Copy something, and it's here."
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Group {
            if state.editing, let item, item.kind != .color, let rich = FrameText.rich(of: item, store: store) {
                RichTextEditor(text: frame.draft.rich ?? rich) { frame.draft.rich = $0 }
            } else {
                PlainEditor(draft: frame.draft, size: large ? FrameText.large : FrameText.small).focused($focus, equals: .body)
                    // Once it's there: told together with its coming, it now and then didn't take the cursor.
                    .onAppear { DispatchQueue.main.async { focus = .body } }
            }
        }
        .background(shape.fill(Color.field)).clipShape(shape)
        .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 1.4))
    }

    @ViewBuilder private var original: some View {
        if frame.several {
            SeveralClips(items: frame.items)
        } else if let item {
            clip(item)
        }
    }

    private var textSize: CGFloat { side == .both ? FrameText.beside : large ? FrameText.large : FrameText.small }

    private func isCovered(_ item: ClipItem) -> Bool { item.secret != nil && frame.uncovered != item.id }

    @ViewBuilder private func clip(_ item: ClipItem, beside: Bool = false) -> some View {
        switch item.kind {
        case .text where isCovered(item), .link where isCovered(item):
            FrameText(text: FrameText.plain(item.shownText ?? "", size: textSize, isCode: true),
                      inset: large ? NSSize(width: beside ? 8 : 12, height: 8) : NSSize(width: 0, height: 2)) { overflows.value = $0 }
        case .text:
            FrameText(text: FrameText.words(of: item, store: store, size: textSize, settled: frame.settled),
                      inset: large ? NSSize(width: beside ? 8 : 12, height: 8) : NSSize(width: 0, height: 2)) { overflows.value = $0 }
        case .color: ColorSheet(hex: item.text ?? "")
        case .link: LinkSheet(item: item, showsPreview: settings.linkPreviews, large: large)
        case .image:
            if let path = frame.picturePath { picture(path) }
        case .file: files
        }
    }

    private func picture(_ path: String, other: CGImage? = nil, pointed: CGRect? = nil) -> some View {
        LoadedPicture(path: path, enlarged: large, zoom: frame.zoom, pointed: pointed, other: other) {
            state.enlarge(true)
        }
        .onChange(of: path, initial: true) { overflows.value = FileThumbnails.pixelSize(of: path).map(FramePicture.isTall) == true }
    }

    private var files: some View {
        VStack(spacing: 6) {
            if let path = frame.filePath {
                Group {
                    if FileThumbnails.pixelSize(of: path) != nil { picture(path) } else if large, frame.settled { QuickLookView(url: URL(fileURLWithPath: path)).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) } else { FileLine(path: path) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if frame.files.count > 1 { FileStrip(paths: frame.files, selected: frame.file, side: large ? 60 : 32) { frame.showFile($0) } }
        }
    }

    // MARK: What was made

    @ViewBuilder private var made: some View {
        switch frame.made {
        case .answer(let model): FrameAnswer(model: model, scale: textSize / 14, overflows: { overflows.value = $0 })
        case .translation(let model): FrameTranslation(model: model, size: textSize, openSettings: actions.openSettings, openPanel: { actions.translateElsewhere(frame.items, model.target) }, overflows: { overflows.value = $0 })
        case .picture(let picture): translated(picture)
        case nil: EmptyView()
        }
    }

    @ViewBuilder private func translated(_ picture: PictureTranslation) -> some View {
        if let failure = picture.failure {
            FrameProblem(words: failure) { SuggestionChip(title: "Try Again") { frame.askAgain() } }
        } else if let path = frame.picturePath ?? store.pictureURL(for: picture.clip)?.path {
            self.picture(path, other: picture.part ?? picture.made?.image)
                .overlay(alignment: .bottomLeading) {
                    if picture.working { WorkingPill(words: picture.reading == nil ? "Reading the text…" : "Translating…").padding(8) }
                    else if let problem = picture.made?.problem { Text(problem).font(.system(size: 11.5)).lineLimit(2).padding(.horizontal, 10).padding(.vertical, 6).background(PanelBacking().clipShape(RoundedRectangle(cornerRadius: 10))).padding(8) }
                }
        }
    }

    /// The clip and what was made of it, side by side. Pointing at a line shows where it is in the picture.
    private var both: some View {
        HStack(spacing: 10) {
            if let item {
                let lines = item.isImage ? pictureLines(item) : nil
                Group {
                    if let path = frame.picturePath {
                        LoadedPicture(path: path, enlarged: true, zoom: frame.zoom, beside: true, pointed: line.value.flatMap { lines?[safe: $0]?.place })
                    } else { clip(item, beside: true).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035))) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Group {
                    if let lines { LineList(lines: lines, pointed: line) } else { made.padding(.horizontal, 8).padding(.vertical, 6) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RaisedFill(shape: RoundedRectangle(cornerRadius: 12, style: .continuous), dark: 0.05))
            }
        }
        .padding(2)
    }

    /// Each piece of text in the picture with what it says, or its translation; nil when what was made isn't about its words.
    private func pictureLines(_ item: ClipItem) -> [PictureLine]? {
        switch frame.made {
        case .picture(let picture):
            guard let made = picture.made, !picture.working else { return nil }
            return made.spots.map { PictureLine(words: $0.translation, small: $0.original, place: $0.bounds) }
        case .answer(let model) where model.request.action == .readText && model.turns.count == 1 && !model.working:
            guard let reading = frame.lines(of: item)?.reading else { return nil }
            return reading.blocks.map { PictureLine(words: $0.text, small: nil, place: $0.bounds) }
        default: return nil
        }
    }

    // MARK: - Asking

    /// One row for all that is done at once, from edge to edge. Asking, the field has it to itself.
    private var actionRow: some View {
        HStack(spacing: Self.gap) {
            if writes {
                FrameButton(title: "Save", key: "esc", prominent: true, fills: !large, width: large ? 134 : nil, help: "Save (Esc or ⌘S)") { frame.save() }
                FrameButton(title: "Discard", key: "⌥esc", fills: !large, width: large ? 134 : nil, help: "Leave it as it was (⌥Esc)") { frame.leaveEditing() }
                if large { Spacer(minLength: 0) }
            } else if frame.secretQuestion != nil {
                FrameButton(title: "Send Without Secrets", key: "↩", prominent: true, fills: !large, width: large ? 200 : nil, help: "They are left out (Return)") { frame.answerSecretQuestion(sendsAll: false) }
                FrameButton(title: "Send All", width: 86, help: "With the keys and passwords in it") { frame.answerSecretQuestion(sendsAll: true) }
                FrameButton(title: "Cancel", key: "esc", width: 96, help: "Send nothing (Esc)") { frame.answerSecretQuestion(sendsAll: nil) }
                if large { Spacer(minLength: 0) }
            } else if !frame.items.isEmpty {
                let isAsking = frame.listShown && frame.asks
                if !isAsking {
                    FrameButton(title: frame.several && !frame.showsMade ? "Paste \(frame.items.count)" : "Paste", key: "↩", prominent: true, width: Self.pasteWidth,
                                help: frame.showsMade ? "Paste what is shown (Return)" : "Paste (Return, \(settings.plainTextModifier.symbol)Return as plain text)") { actions.paste(false) }
                        .disabled(frame.showsMade && frame.usable == nil)
                }
                if frame.asks { askField(isAsking) } else if ask.showsAI { setup }
                if !isAsking {
                    ForEach(Array(labelled.enumerated()), id: \.offset) { _, one in FrameButton(title: one.title, symbol: one.symbol, fills: !large, width: large ? 110 : nil, help: one.help, action: one.press) }
                    if labelled.isEmpty { chips }
                    if !frame.asks, large || labelled.isEmpty { Spacer(minLength: 0) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
        .overlay(alignment: atTop ? .topLeading : .bottomLeading) {
            if !writes, frame.listShown, frame.asks, ask.field.isEmpty {
                AskList(ask: ask, frame: frame)
                    // Before the offset, which moves only what is drawn: after it, the place is 39 pt off, and a press on the buttons there
                    // counted as one beside the list, which closed it before they could act.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.listPlace = $0 }
                    .onDisappear { frame.listPlace = .zero }
                    .offset(y: atTop ? 39 : -39)
            }
        }
    }

    /// With nothing to ask or translate (a colour, a file) the row has room for these by name; else they are at the top.
    private var labelled: [Third] {
        guard !writes, !frame.items.isEmpty, !frame.asks, !ask.showsAI, !frame.translates, !frame.showsMade else { return [] }
        return [Third(title: "Copy", symbol: "doc.on.doc", help: "Copy (⌘C)") { actions.copy() }, third].compactMap { $0 }
    }

    private func askField(_ isAsking: Bool) -> some View {
        HStack(spacing: 7) {
            AISymbol()
            TextField("", text: $ask.field).textFieldStyle(.plain).tint(.brand).focused($focus, equals: .ask)
                .prompt(!isAsking && !large ? "Ask AI…" : frame.chat != nil ? "Ask a follow-up…" : frame.asksOfTranslation ? "Change it, or ask anything…" : "Ask AI about \(frame.several ? "them" : "it")…", showing: ask.field.isEmpty)
                .font(.system(size: 12.5))
            if ask.field.allSatisfy(\.isWhitespace) {
                KeyHint(keys: isAsking ? "esc" : "A", color: .faint).frame(minWidth: 20).padding(.trailing, isAsking ? 6 : 0)
            } else {
                Button { frame.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Color.brandFill))
                }
                .buttonStyle(.plain).focusable(false).help("Ask (Return)").accessibilityLabel("Ask")
            }
        }
        .padding(.leading, 11).padding(.trailing, 4)
        .frame(minWidth: Self.leastField, maxWidth: .infinity).frame(height: 32)
        .background(Capsule().fill(Color.field))
        .aiRim(Capsule(), glow: focus == .ask ? 0.38 : 0)
        .contentShape(Capsule())
        .onTapGesture { focus = .ask }
    }

    private var setup: some View {
        HStack(spacing: 7) {
            AISymbol()
            ForEach(ask.setupButtons.suffix(1)) { button in SuggestionChip(title: ask.setup == .turnedOff ? "Turn On AI…" : "Set Up AI…") { (ask.setup == .turnedOff ? ask.setupButtons.first ?? button : button).perform() } }
        }
        .padding(.leading, 6)
    }

    private struct Chip { let title: String; var help: String?; let press: () -> Void }

    /// What is likely wanted next, one press away: of the clip, or of what was just made of it.
    private var nexts: [Chip] {
        func into(_ language: String) -> Chip { Chip(title: Translator.shortName(of: language), help: "Translate into \(Translator.name(of: language))") { frame.translate(into: language) } }
        if frame.showsMade {
            if frame.working { return [Chip(title: "Stop", help: "Stop (Esc)") { _ = frame.stop() }] }
            switch frame.made {
            case .answer(let model):
                guard model.canSuggest else { return [] }
                return model.suggestions.map { one in Chip(title: one.title) { model.ask(one) } }
            case .translation(let model):
                let ai = model.phase == .working ? nil : model.aiInstead.map { name in Chip(title: "Use AI", help: "Translate this with \(name)") { model.useAI() } }
                return frame.languages.filter { $0 != model.target }.map(into) + [ai].compactMap { $0 }
            case .picture(let picture): return frame.languages.filter { $0 != picture.language }.map(into)
            case nil: return []
            }
        }
        guard frame.asks else { return frame.translates ? frame.languages.map(into) : [] }
        return ask.quick.map { one in Chip(title: one.title, help: one.detail.map { "\(one.explained ?? one.title): \($0)" } ?? one.explained, press: one.perform) }
    }

    private var chips: some View {
        let nexts = Array(nexts.prefix(large ? 4 : frame.asks ? 2 : 3))
        // As many as fit, whole; the field keeps room for its words.
        return ViewThatFits(in: .horizontal) {
            ForEach(Array((0...nexts.count).reversed()), id: \.self) { count in
                HStack(spacing: Self.gap) {
                    ForEach(Array(nexts.prefix(count).enumerated()), id: \.offset) { _, chip in SuggestionChip(title: chip.title, height: 32, minWidth: Self.chipWidth, action: chip.press).help(chip.help ?? chip.title) }
                }
                .fixedSize()
            }
        }
        // Its room first: the field takes what is left.
        .layoutPriority(1)
    }

    // MARK: - Buttons

    private struct Third { let title: String, symbol: String, help: String, press: () -> Void }

    /// The one that depends on what is shown.
    private var third: Third? {
        if frame.showsMade {
            if case .answer = frame.made { return Third(title: "Chat", symbol: "bubble.left", help: "Go on in the AI window") { frame.goOnInChat() } }
            if case .translation(let model) = frame.made, model.offersChat { return Third(title: "Chat", symbol: "bubble.left", help: "Go on in the AI window, with this translation") { frame.goOnInChat() } }
            if case .picture = frame.made { return Third(title: "Float", symbol: "pip", help: "Keep the translated picture on screen") { actions.floatMade() } }
        }
        guard let item else { return nil }
        if item.kind == .link { return Third(title: "Open", symbol: "safari", help: "Open in the browser") { actions.open(item) } }
        if item.isImage { return Third(title: "Edit", symbol: "pencil", help: "Mark up the picture (⌘E)") { actions.edit() } }
        if item.isTextual { return Third(title: "Edit", symbol: "pencil", help: "Change the text (⌘E)") { actions.edit() } }
        return Third(title: "Finder", symbol: "folder", help: frame.files.count > 1 ? "Show all \(frame.files.count) in Finder" : "Show in Finder") { actions.open(item) }
    }
}

/// What the frame's buttons do outside it.
struct FrameActions {
    /// What is shown; as plain text if true.
    var paste: (Bool) -> Void = { _ in }
    var copy: () -> Void = {}
    var edit: () -> Void = {}
    var open: (ClipItem) -> Void = { _ in }
    var menu: () -> Void = {}
    var floatMade: () -> Void = {}
    var openSettings: () -> Void = {}
    /// In the panel for translations, which can have languages downloaded.
    var translateElsewhere: ([ClipItem], String) -> Void = { _, _ in }
}

// MARK: - Pieces

/// The icon of the app a clip came from, or what kind it is.
struct ClipIcon: View {
    let item: ClipItem
    let size: CGFloat

    var body: some View {
        if let icon = AppTint.icon(for: item) { Image(nsImage: icon).resizable().frame(width: size, height: size) } else {
            Image(systemName: (item.filePaths?.count ?? 0) > 1 ? "doc.on.doc" : item.isImage ? ClipKind.image.symbol : item.kind.symbol)
                .font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size - 1, height: size - 1).background(Circle().fill(AppTint.color(for: item)))
        }
    }
}

private struct ReadAll: View {
    let press: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        Button(action: press) {
            HStack(spacing: 6) {
                Text("Read all").font(.system(size: 12, weight: .semibold))
                KeyHint(keys: "Space")
            }
            .padding(.horizontal, 11).frame(height: 26)
            .background(RaisedFill(shape: Capsule(), hovering: hovering.value, dark: 0.1)).background(PanelBacking().clipShape(Capsule()))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).focusable(false).onHover { hovering.value = $0 }
    }
}

/// Under a clip whose keys and passwords are covered: how long it stays, a look at it, and a way to keep it.
private struct SecretRow: View {
    let item: ClipItem
    let isShown: Bool
    let toggle: () -> Void, keep: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").font(.system(size: 10.5)).foregroundStyle(.quiet).accessibilityHidden(true)
            // Told anew while the shelf stays open.
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                Text(item.timeLeft.map { "Deletes in \($0)" } ?? "Kept like other clips").font(.system(size: 12)).foregroundStyle(.quiet).monospacedDigit().lineLimit(1)
            }
            Spacer(minLength: 0)
            FrameButton(title: isShown ? "Hide" : "Show", key: "⌘J", width: 82, height: 26, help: isShown ? "Cover it again (⌘J)" : "Show the whole text (⌘J)", action: toggle)
            if item.timeLeft != nil { FrameButton(title: "Keep", key: "⌘K", width: 82, height: 26, help: "Keep it as long as other clips (⌘K)", action: keep) }
        }
        .padding(.leading, 11).padding(.trailing, 5).frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

/// Before a clip with secrets goes to a service: what it would get without them.
private struct SecretAsked: View {
    let question: FrameModel.SecretQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(question.isOfSeveral ? "Keys or passwords are in these clips" : question.name == ".env" ? "This clip has keys or passwords" : "This clip has a secret: \(question.name)").font(.system(size: 13, weight: .semibold))
            Text("\(question.service) would get this, without them:").font(.system(size: 12)).foregroundStyle(.quiet)
            FrameText(text: FrameText.plain(question.words, size: FrameText.small, isCode: true), inset: NSSize(width: 6, height: 8))
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(.top, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Two or three views of the same, one picked.
struct FrameSegments: View {
    let choices: [String]
    let picked: Int
    /// The least width of the one whose name changes from clip to clip, so that the others stay where they are.
    var steady: CGFloat = 0
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.offset) { i, title in
                Button { pick(i) } label: {
                    Text(title).font(.system(size: 11.5, weight: i == picked ? .semibold : .medium)).foregroundStyle(i == picked ? Color.primary : .quiet)
                        .lineLimit(1).fixedSize().padding(.horizontal, 9).frame(minWidth: i == 1 ? steady : 0).frame(height: 20)
                        .background { if i == picked { RaisedFill(shape: Capsule(), dark: 0.16) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).focusable(false).accessibilityAddTraits(i == picked ? .isSelected : [])
            }
        }
        .padding(2).background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}

/// How large the picture is: as it fits, or the size it was given, which a press takes back to its own.
struct ZoomSegments: View {
    let zoom: FrameZoom
    @ObservedObject var reading: ViewState<FrameZoom.Reading>

    var body: some View {
        let now = reading.value
        FrameSegments(choices: ["Fit", now.fits ? "100%" : "\(now.percent)%"], picked: now.fits ? 0 : 1, steady: 52) { $0 == 0 ? zoom.picture?.toFit() : zoom.picture?.toActual() }
            .monospacedDigit()
            .help("Pinch, ⌘ scroll or ⌘+ ⌘− to zoom, ⌘0 to fit")
    }
}

struct FrameButton: View {
    var title: String?
    var symbol: String?
    var key: String?
    var prominent = false
    /// Shares the row with the others.
    var fills = false
    /// As wide whatever it says, so that those beside it stay where they are.
    var width: CGFloat?
    var height: CGFloat = 32
    let help: String
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = Capsule()
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
                if let title { Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).fixedSize() }
                if let key { Text(key).font(.system(size: 11, weight: .medium, design: .rounded)).opacity(0.7).fixedSize() }
            }
            .foregroundStyle(!isEnabled ? Color.faint : prominent ? .onInk : .primary)
            .padding(.horizontal, width != nil ? 0 : title == nil ? 9 : 14).frame(maxWidth: fills ? .infinity : nil).frame(width: width, height: height)
            .background { if prominent, isEnabled { FlatFill(shape: shape, hovering: hovering.value) } else if prominent { shape.fill(Color.primary.opacity(0.07)) } else { RaisedFill(shape: shape, hovering: hovering.value && isEnabled) } }
            .contentShape(shape)
        }
        .buttonStyle(PressedStyle()).focusable(false)
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
        .help(help).accessibilityLabel(title ?? help)
    }
}

/// Changes a clip's name in its place. Return, Esc or a click elsewhere saves; ⌥Esc leaves it. An empty name takes it off.
private struct NameField<Field: Hashable>: View {
    let item: ClipItem
    let store: ClipStore
    let focus: FocusState<Field?>.Binding
    let field: Field
    let end: () -> Void
    @StateObject private var draft = ViewState("")
    @StateObject private var done = ViewState(false)

    var body: some View {
        TextField("", text: $draft.value).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
            .prompt("Name this clip", showing: draft.value.isEmpty)
            .focused(focus, equals: field)
            .padding(.horizontal, 7).frame(width: 190, height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.field))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.05))
            .padding(.leading, -5)
            .onAppear {
                draft.value = item.title ?? ""
                DispatchQueue.main.async { focus.wrappedValue = field }
            }
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: !NSEvent.modifierFlags.contains(.option)) }
            .onChange(of: focus.wrappedValue) { old, new in if old == field, new != field { finish(save: true) } }
            .onDisappear { finish(save: true) }
    }

    private func finish(save: Bool) {
        guard !done.value else { return }
        done.value = true
        if save, draft.value != (item.title ?? "") { store.setTitle(item, draft.value) }
        end()
    }
}

private struct ComposedName: View {
    @ObservedObject var draft: EditDraft

    var body: some View {
        TextField("", text: $draft.title).textFieldStyle(.plain).font(.system(size: 13, weight: .semibold))
            .prompt("New clip. Click to name it", showing: draft.title.isEmpty).frame(width: 220)
    }
}

private struct PlainEditor: View {
    @ObservedObject var draft: EditDraft
    let size: CGFloat

    var body: some View {
        TextEditor(text: $draft.text).font(.system(size: size)).lineSpacing(3).scrollContentBackground(.hidden).scrollIndicators(.never).padding(9)
    }
}

/// Several clips, each on a line.
private struct SeveralClips: View {
    let items: [ClipItem]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    HStack(spacing: 8) {
                        ClipIcon(item: item, size: 16)
                        Text(item.title ?? (item.kind == .image ? "Picture" : item.kind == .file ? (item.filePaths ?? []).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                             : String((item.shownText ?? "").prefix(200)).split(whereSeparator: \.isWhitespace).joined(separator: " "))).font(.system(size: 12.5)).lineLimit(1)
                    }
                    .frame(height: 22)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}

private struct ColorSheet: View {
    let hex: String

    var body: some View {
        let rgba = RGBA(hex: hex)
        let light = rgba.map { 0.299 * $0.r + 0.587 * $0.g + 0.114 * $0.b > 0.6 } ?? false
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(rgba.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b, opacity: $0.a) } ?? .clear)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .overlay(alignment: .bottomLeading) {
                Text(hex.uppercased()).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(light ? Color.black.opacity(0.75) : .white).textSelection(.enabled).padding(16)
            }
    }
}

/// The site, the page's title and the link, with the page's picture when it's sharp enough.
private struct LinkSheet: View {
    let item: ClipItem
    let showsPreview: Bool
    let large: Bool

    var body: some View {
        let link = item.text ?? ""
        if showsPreview { Watching(LinkPreviews.shared.slot(for: link)) { sheet(link, $0.preview) } } else { sheet(link, nil) }
    }

    private func sheet(_ link: String, _ preview: LinkPreviews.Preview?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: large ? 10 : 6) {
                HStack(spacing: 7) {
                    if let icon = preview?.icon { Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 18, height: 18) } else { Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(.quiet) }
                    Text(URL(string: link)?.host?.replacingOccurrences(of: "www.", with: "") ?? "").font(.system(size: 12)).foregroundStyle(.quiet).lineLimit(1)
                }
                if let title = preview?.title { Text(title).font(.system(size: large ? 19 : 15, weight: .semibold)).lineLimit(large ? 5 : 2).textSelection(.enabled) }
                Text(link).font(.system(size: 12)).foregroundStyle(Color.accentColor).lineLimit(large ? 8 : 3).truncationMode(.middle).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let picture = preview?.image, Self.isSharp(picture) {
                Image(nsImage: picture).resizable().scaledToFill().frame(width: large ? 280 : 140, height: large ? 180 : 92)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
        }
        .padding(large ? 12 : 3)
        .onAppear { if showsPreview { LinkPreviews.shared.load(link) } }
        .onChange(of: link) { if showsPreview { LinkPreviews.shared.load(link) } }
    }

    /// Small ones, often the site's logo, look blurred blown up.
    static func isSharp(_ image: NSImage) -> Bool { (image.representations.map { CGFloat($0.pixelsWide) }.max() ?? image.size.width) >= 400 }
}

private struct FileLine: View {
    let path: String

    var body: some View {
        Watching(FileThumbnails.shared.slot(for: path)) { slot in
            HStack(spacing: 14) {
                Image(nsImage: slot.image ?? FileThumbnails.icon(for: path)).resizable().scaledToFit().frame(maxWidth: 96, maxHeight: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text((path as NSString).lastPathComponent).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    Text(((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
        }
        .onAppear { FileThumbnails.shared.load(path) }
        .onChange(of: path) { FileThumbnails.shared.load(path) }
    }
}

struct PictureLine { let words: String; let small: String?; let place: CGRect }

private struct LineList: View {
    let lines: [PictureLine]
    @ObservedObject var pointed: ViewState<Int?>

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(line.words).font(.system(size: FrameText.beside)).lineSpacing(2).textSelection(.enabled)
                        if let small = line.small, small != line.words { Text(small).font(.system(size: 11.5)).foregroundStyle(.quiet).lineLimit(2) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor.opacity(pointed.value == i ? 0.12 : 0)))
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { pointed.value = i } else if pointed.value == i { pointed.value = nil } }
                }
            }
            .padding(5)
        }
        .scrollIndicators(.never)
        .onDisappear { pointed.value = nil }
    }
}

private struct WorkingPill: View {
    let words: String

    var body: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.small).scaleEffect(0.8)
            Text(words).font(.system(size: 12, weight: .medium))
        }
        .padding(.leading, 7).padding(.trailing, 12).frame(height: 28)
        .background(PanelBacking().clipShape(Capsule())).overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

private struct FrameProblem<Ways: View>: View {
    let words: String
    @ViewBuilder let ways: Ways

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Label(words, systemImage: "exclamationmark.circle").font(.system(size: 13)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) { ways }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
        .scrollIndicators(.never)
    }
}

/// Words that scroll when there are more than fit, faded at the edge they go on past.
private struct FrameScroll<Content: View>: View {
    var overflows: (Bool) -> Void = { _ in }
    @ViewBuilder let content: Content
    @StateObject private var past = ViewState([false, false])

    var body: some View {
        ScrollView { content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.vertical, 2) }
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: [Bool].self) { [$0.contentOffset.y > 1, $0.contentSize.height - $0.contentOffset.y - $0.containerSize.height > 2, $0.contentSize.height > $0.containerSize.height + 6] } action: { _, new in
                past.value = Array(new.prefix(2))
                overflows(new[2])
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(past.value[0] ? 0.08 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(past.value[1] ? 0.08 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 24)
                }
            }
    }
}

/// The last answer of a chat about the clip.
private struct FrameAnswer: View {
    @ObservedObject var model: AnswerModel
    let scale: Double
    let overflows: (Bool) -> Void

    var body: some View {
        if model.asksConsent {
            VStack(alignment: .leading, spacing: 8) {
                Text("Send \(model.noun) to \(model.source)?").font(.system(size: 13.5, weight: .semibold))
                Text("It answers with your key, so what you ask about leaves this Mac. You're asked only once.").font(.system(size: 12.5)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    SuggestionChip(title: "Send") { model.agree() }
                    if model.access.onDevice == .ready { SuggestionChip(title: "Keep on This Mac") { model.keepOnMac() } }
                }
            }
            .padding(4)
        } else {
            FrameScroll(overflows: overflows) {
                VStack(alignment: .leading, spacing: 8) {
                    if let refusal = model.refusal { Label(refusal, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.quiet) }
                    if let turn = model.turns.last {
                        if model.working {
                            if model.writing { LiveAnswer(live: model.live, markdown: { model.isMarkdown(turn, written: $0) }, scale: scale) } else {
                                AIWaiting()
                                SlowAnswer(live: model.live, model: model)
                            }
                        } else if let failure = model.failure {
                            AnswerFailed(message: failure, model: model)
                        } else if turn.answer.isEmpty {
                            HStack(spacing: 10) {
                                Text("Stopped.").font(.system(size: 13)).foregroundStyle(.quiet)
                                SuggestionChip(title: "Ask Again") { model.askAgain() }
                            }
                        } else {
                            AnswerWords(text: turn.answer, markdown: model.isMarkdown(turn), scale: scale) { model.copy($0) }.equatable()
                        }
                    }
                }
            }
        }
    }
}

private struct FrameTranslation: View {
    @ObservedObject var model: TranslationModel
    let size: CGFloat
    let openSettings: () -> Void
    let openPanel: () -> Void
    let overflows: (Bool) -> Void

    var body: some View {
        switch model.phase {
        case .idle: EmptyView()
        case .working:
            if let before = model.previous { FrameText(text: FrameText.plain(before, size: size)).opacity(0.4).overlay(alignment: .topTrailing) { WorkingPill(words: "Translating…") } } else { WorkingPill(words: "Translating…") }
        case .done:
            VStack(alignment: .leading, spacing: 4) {
                FrameText(text: FrameText.plain(model.shown ?? "", size: size), overflows: overflows)
                if let note = model.note ?? (model.shortened ? "Only the start of this text was translated: it's very long." : nil) { Text(note).font(.system(size: 11)).foregroundStyle(.quiet).lineLimit(2).padding(.leading, 4) }
            }
        case .failed(let words, let retryable):
            FrameProblem(words: words) {
                if retryable { SuggestionChip(title: "Try Again") { model.retry() } } else { SuggestionChip(title: "Open Settings…", action: openSettings) }
                if let ai = model.aiInstead { SuggestionChip(title: "Use \(ai)") { model.useAI() } }
            }
        case .needsDownload(let source, let target):
            FrameProblem(words: "To translate \(Translator.name(of: source)) into \(Translator.name(of: target)) on this Mac, Apple needs both languages downloaded.") {
                SuggestionChip(title: "Download…", action: openPanel)
                if let ai = model.aiInstead { SuggestionChip(title: "Use \(ai)") { model.useAI() } } else { SuggestionChip(title: "Use Google Translate") { model.use(.google) } }
            }
        case .needsConsent:
            FrameProblem(words: "Send this text to \(model.consentService)? It answers with your key, so the text leaves this Mac. You're asked only once.") { SuggestionChip(title: "Send") { model.agree() } }
        }
    }
}

private struct AppleTranslates: ViewModifier {
    let model: TranslationModel?

    func body(content: Content) -> some View {
        content.translationTask(model?.appleConfiguration) { session in await model?.translate(with: session) }
    }
}

/// All there is to ask, over the content: numbered, in three columns so that it stays within the frame.
private struct AskList: View {
    @ObservedObject var ask: CardPanelModel
    @ObservedObject var frame: FrameModel

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ActionSheet(rows: CardPanelModel.inThrees(ask.sheetAsks), focus: ask.focus, width: 406)
            Text(ask.extraAsk == nil ? "My prompts" : "Suggested, and my prompts").font(.system(size: 11, weight: .medium)).foregroundStyle(.quiet).padding(.leading, 9).padding(.top, 2)
            PillRow(buttons: [ask.extraAsk].compactMap { $0 } + ask.prompts + [ask.newPrompt], focus: ask.focus).padding(.horizontal, 4)
            HStack(spacing: 6) {
                Text(ask.likelyReason ?? "A number picks one, or type your own").font(.system(size: 11)).foregroundStyle(.quiet).lineLimit(1)
                Spacer(minLength: 0)
                // Before anything is sent: who it goes to.
                AIChooser(access: frame.access, settings: frame.settings, title: frame.access.provider, quiet: true, openSettings: ask.actions.openSettings)
            }
            .padding(.leading, 9)
        }
        .padding(5).frame(width: 416)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .hex(0x37363E) : .white })))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .compositingGroup().shadow(color: .black.opacity(0.2), radius: 12, y: 6)
        .pointerStyle(.default)
    }
}

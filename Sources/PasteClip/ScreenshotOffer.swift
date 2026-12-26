import AppKit
import PasteClipSystem
import PasteClipCore
import SwiftUI

/// After a screenshot: a small card in the bottom corner of the screen with the picture and what
/// can be done with it next, Copy Text C, Edit E, Float P, Translate T and Ask AI A (those that are on), so one
/// shortcut takes anything from the screen. It takes those keys at once, wherever the pointer is. Any other key closes it and goes
/// on to the app in front, so typing there carries on without losing a letter; Esc just closes it.
/// It goes on its own after a few seconds unless the pointer is over it.
final class ScreenshotOffer {
    enum Choice: CaseIterable {
        case text, edit, float, translate, ask

        var title: String {
            switch self {
            case .text: "Copy Text"
            case .edit: "Edit"
            case .float: "Float"
            case .translate: "Translate"
            case .ask: "Ask AI"
            }
        }

        var symbol: String {
            switch self {
            case .text: "text.viewfinder"
            case .edit: "pencil.tip"
            case .float: "pip"
            case .translate: "character.bubble"
            case .ask: AIColors.symbol
            }
        }

        var key: String {
            switch self {
            case .text: "C"
            case .edit: "E"
            case .float: "P"
            case .translate: "T"
            case .ask: "A"
            }
        }
    }

    private var panel: OfferPanel?
    private var halo: GlowHalo?
    private var closeWork: DispatchWorkItem?
    var sharingType = NSWindow.SharingType.readOnly
    /// The card's windows while it's up, to leave out of the next screenshot, as macOS does with
    /// its own thumbnail.
    var windowIDs: Set<CGWindowID> { panel?.idsWithChildren ?? [] }

    /// From the screen's edges.
    private static let margin: CGFloat = 10

    func show(_ item: ClipItem, image: NSImage, choices: [Choice], onChoose: @escaping (Choice) -> Void) {
        close(animated: false)
        let panel = OfferPanel()
        let pick: (Choice) -> Void = { [weak self] choice in
            self?.close()
            onChoose(choice)
        }
        let tone = GlowTone()
        let hosting = NSHostingView(rootView: OfferView(
            image: image, tone: tone, choices: choices, choose: pick,
            close: { [weak self] in self?.close() },
            hover: { [weak self] inside in self?.hover(inside) }))
        // Rounded as its glass, so the window's shadow is too.
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = 16
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
        panel.onKey = { [weak self] event in
            let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            let key = plain ? event.charactersIgnoringModifiers?.uppercased() : nil
            if let choice = choices.first(where: { $0.key == key }) { return pick(choice) }
            if plain, event.keyCode == 53 { self?.close(); return }      // Esc only closes.
            // At once, so the keyboard is back with the app in front for the key.
            self?.close(animated: false)
            Self.passOn(event)
        }
        // In the corner of the screen itself: the Dock sits in the middle of the bottom edge.
        let size = hosting.fittingSize
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let frame = NSRect(x: screen.visibleFrame.maxX - size.width - Self.margin, y: screen.frame.minY + Self.margin,
                           width: size.width, height: size.height)
        panel.setFrame(frame.offsetBy(dx: 24, dy: 0), display: true)
        panel.sharingType = sharingType
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        // It takes the keyboard only when other keys can be sent on to the app in front
        // (Accessibility); without that, typing would lose its first key here. Clicks still work.
        if Paster.isTrusted { panel.makeKey() }
        halo = GlowHalo(around: panel, kind: .panel, cornerRadius: 16, tone: tone)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }, completionHandler: { panel.invalidateShadow() })
        self.panel = panel
        closeLater()
    }

    func close(animated: Bool = true) {
        closeWork?.cancel()
        closeWork = nil
        guard let panel else { return }
        self.panel = nil
        guard animated else { return panel.orderOut(nil) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(panel.frame.offsetBy(dx: 24, dy: 0), display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    /// Stays while the pointer is over it.
    private func hover(_ inside: Bool) {
        if inside { closeWork?.cancel() } else { closeLater() }
    }

    /// Sends a key the card didn't want on to the app in front, once the card has let the
    /// keyboard go back to it. Needs the Accessibility permission that pasting uses.
    private static func passOn(_ event: NSEvent) {
        guard let key = event.cgEvent?.copy() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { key.post(tap: .cghidEventTap) }
    }

    private func closeLater() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}

private final class OfferPanel: NSPanel {
    var onKey: ((NSEvent) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown { return onKey?(event) ?? () }
        super.sendEvent(event)
    }
}

/// The picture on top, with a close button on hover, and the choices under it.
private struct OfferView: View {
    let image: NSImage
    let tone: GlowTone
    let choices: [ScreenshotOffer.Choice]
    let choose: (ScreenshotOffer.Choice) -> Void
    let close: () -> Void
    let hover: (Bool) -> Void
    @StateObject private var hovering = ViewState(false)

    private let width: CGFloat = 300

    var body: some View {
        VStack(spacing: 6) {
            thumbnail
            HStack(spacing: 2) { ForEach(choices, id: \.self) { choice in OfferButton(choice: choice) { choose(choice) } } }
        }
        .padding(6)
        .frame(width: width)
        // Its words are right on it, over whatever is in that corner of the screen.
        .background(PanelBacking())
        .lightRim(cornerRadius: 16, tone: tone)
        .background(GlassBackground(cornerRadius: 16))
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.15)) { hovering.value = inside }
            hover(inside)
        }
    }

    private var thumbnail: some View {
        let inner = width - 12
        let height = min(max(inner * image.size.height / max(image.size.width, 1), 64), 150)
        return ZStack(alignment: .topLeading) {
            // Over a blurred copy of itself, as on the cards and in the preview, not flat bars.
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: inner, height: height)
                .blur(radius: 22)
                .saturation(1.3)
                .opacity(0.85)
                .clipped()
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: inner, height: height)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.black.opacity(0.55)))
            }
            .buttonStyle(.plain)
            .padding(6)
            .opacity(hovering.value ? 1 : 0)
            .help("Close (Esc)")
        }
        .frame(width: inner, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        // Double-clicking the picture floats it, as P does.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if choices.contains(.float) { choose(.float) } }
        .help(choices.contains(.float) ? "Double-click to float (P)" : "")
    }
}

/// Its symbol over its name, all as wide as each other; its key is in the tooltip.
private struct OfferButton: View {
    let choice: ScreenshotOffer.Choice
    let action: () -> Void
    @StateObject private var hovering = ViewState(false)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(spacing: 4) {
                Group { if choice == .ask { AISymbol(size: 14) } else { Image(systemName: choice.symbol).font(.system(size: 13.5, weight: .medium)) } }.frame(height: 17)
                Text(choice.title).font(.system(size: 10.5, weight: .medium)).lineLimit(1).fixedSize()
            }
            .frame(maxWidth: .infinity).frame(height: 46)
            .background(shape.fill(Color.primary.opacity(hovering.value ? 0.09 : 0)))
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusable(false).help("\(choice.title) (\(choice.key))")
        .onHover { inside in withAnimation(.easeOut(duration: 0.12)) { hovering.value = inside } }
    }
}

import AppKit
import PasteClipCore
import SwiftUI

/// Under the menu bar icon, for a few seconds after saving was paused or goes on: the shortcut pauses at once, and for how
/// long can be changed here. It stays while the pointer is on it.
final class PauseNotice {
    private let panel: NSPanel
    private let hosting: NSHostingView<PauseNoticeView>
    private let store: ClipStore
    private let settings: AppSettings
    private let tone = GlowTone()
    private lazy var halo = GlowHalo(around: panel, kind: .panel, cornerRadius: PauseNoticeView.cornerRadius, tone: tone)
    private var hideWork: DispatchWorkItem?
    private var leaving = false
    private var clickMonitors: [Any] = []
    /// Its windows, to leave out of a screenshot.
    var windowIDs: Set<CGWindowID> { panel.isVisible ? panel.idsWithChildren : [] }

    init(store: ClipStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.animationBehavior = .none
        hosting = HostingView(rootView: PauseNoticeView(store: store, settings: settings, ended: false, tone: tone))
        // Rounded as its glass, so the window's shadow is too.
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = PauseNoticeView.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
    }

    /// `icon` is where the menu bar icon is on screen, if it's there. `ended` when saving goes on as the time is up.
    func show(under icon: NSRect?, ended: Bool = false) {
        hosting.rootView = PauseNoticeView(store: store, settings: settings, ended: ended, tone: tone)
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        // Hidden behind the notch or by a full screen app, the icon says nothing about where to look.
        let holder = icon.flatMap { icon in NSScreen.screens.first { $0.frame.contains(NSPoint(x: icon.midX, y: icon.midY)) } }
        guard let screen = holder ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else { return }
        let room = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let middle = holder == nil ? room.maxX : icon?.midX ?? room.maxX
        let x = min(max(middle - size.width / 2, room.minX), room.maxX - size.width)
        let isNew = !panel.isVisible || leaving
        leaving = false
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.setFrame(NSRect(x: x, y: room.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.sharingType = settings.hideDuringScreenSharing ? .none : .readOnly
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        halo.syncVisibility()
        if isNew {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.18; panel.animator().alphaValue = 1 }
        }
        hide(after: store.paused ? 4.5 : 2.2)
        guard clickMonitors.isEmpty else { return }
        // A click anywhere else ends it.
        clickMonitors = [NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.hide() },
                         NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                             if event.window !== self?.panel { self?.hide() }
                             return event
                         }].compactMap { $0 }
    }

    private func hide(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.panel.frame.contains(NSEvent.mouseLocation) { return self.hide(after: 0.8) }
            self.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        hideWork?.cancel()
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        guard panel.isVisible else { return }
        leaving = true
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; panel.animator().alphaValue = 0 }, completionHandler: { [self] in
            if leaving { panel.orderOut(nil) }
        })
    }
}

struct PauseNoticeView: View {
    static let cornerRadius: CGFloat = 18
    /// Offered in the notice, in minutes; 0 for until the user resumes.
    static let times = [15, 60, 0]
    @ObservedObject var store: ClipStore
    @ObservedObject var settings: AppSettings
    let ended: Bool
    let tone: GlowTone

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 11) {
                Image(systemName: store.paused ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.paused ? "Saving is paused" : ended ? "Time’s up, saving again" : "Saving again").font(.system(size: 13, weight: .semibold))
                    Text(small).font(.system(size: 12)).foregroundStyle(.quiet)
                }
                Spacer(minLength: 8)
                if let combo = settings.pauseHotKey { KeyHint(keys: combo.display) }
            }
            if store.paused {
                PillPicker(label: "Pause for", values: Self.times, selection: Binding(get: { store.pauseMinutes ?? -1 }, set: { store.pause(minutes: $0) })) {
                    $0 == 0 ? "Until I resume" : $0 == 60 ? "1 hour" : "\($0) min"
                }
            }
        }
        .lineLimit(1)
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .background(PanelBacking())
        .lightRim(cornerRadius: Self.cornerRadius, tone: tone)
        .background(GlassBackground(cornerRadius: Self.cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var small: String {
        guard let end = store.pausedUntil else { return "Only what you copy from now on" }
        return end == .distantFuture ? "What you copy isn’t kept" : "Saves again by itself at \(end.formatted(date: .omitted, time: .shortened))"
    }
}

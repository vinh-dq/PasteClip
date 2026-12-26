import AppKit
import SwiftUI

/// A few words beside a dragged card: what letting go of it here does. In a window of its own, as the shelf has no
/// room over its tabs, and clear of the picture under the pointer.
final class DragHint {
    private let panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }()
    /// Half of the largest picture dragged, and a little air.
    private static let clearance: CGFloat = 68
    var sharingType = NSWindow.SharingType.readOnly
    private(set) var words: String?

    func show(_ words: String?) {
        guard words != self.words else { return }
        self.words = words
        guard let words else { return panel.orderOut(nil) }
        let view = NSHostingView(rootView: Words(words: words))
        panel.contentView = view
        panel.setContentSize(view.fittingSize)
        panel.sharingType = sharingType
        follow(NSEvent.mouseLocation)
        panel.orderFrontRegardless()
    }

    /// Above the pointer; below it where there's no room, as with the shelf at the top.
    func follow(_ point: NSPoint) {
        guard words != nil, let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })?.visibleFrame else { return }
        let size = panel.frame.size, above = point.y + Self.clearance
        let y = above + size.height <= screen.maxY ? above : point.y - Self.clearance - size.height
        panel.setFrameOrigin(NSPoint(x: min(max(point.x - size.width / 2, screen.minX + 4), screen.maxX - size.width - 4), y: y))
    }

    struct Words: View {
        let words: String

        var body: some View {
            Text(words).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(.onInk).padding(.horizontal, 13).frame(height: 28)
                .background(FlatFill(shape: Capsule()))
                // The shadow fades out inside the window.
                .padding(8)
        }
    }
}

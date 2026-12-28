import AppKit
import SwiftUI

/// Hosting view for the shelf. Moving cards under a still mouse makes AppKit send
/// `cursorUpdate` over and over, and setting the cursor, even to the same arrow, redraws it;
/// with an enlarged or recoloured pointer (Accessibility settings) that took a good share of
/// every frame. PasteClip shows no custom cursors, so the arrow is only set when it isn't already.
class HostingView<Content: View>: NSHostingView<Content> {
    /// These panels open while another app is in front: the first click must reach the button, not just wake the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func cursorUpdate(with event: NSEvent) {
        guard NSCursor.current != NSCursor.arrow else { return }
        super.cursorUpdate(with: event)
    }

    /// Whether something in another view lies over a point of the window: what is under it isn't pointed at.
    var isCovered: ((NSPoint) -> Bool)?

    override func mouseMoved(with event: NSEvent) {
        guard isCovered?(event.locationInWindow) == true else { return super.mouseMoved(with: event) }
        if let away = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: -100, y: -100), modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                         windowNumber: event.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { super.mouseMoved(with: away) }
    }
}

/// Holds the shelf's frame, over the shelf. A view of its own so that all of it can fade to what it shows next, in one go and
/// drawn once: with SwiftUI animating its size, the text, the pictures and the shadow were laid out anew at every step.
final class FrameHost: HostingView<FrameLayer> {
    /// What of it takes clicks, from its top left; the rest is the shelf's, or see-through.
    var isDrawn: (CGPoint) -> Bool = { _ in false }
    private var lastFade = 0.0

    override func hitTest(_ point: NSPoint) -> NSView? {
        isDrawn(convert(point, from: superview)) ? super.hitTest(point) : nil
    }

    /// Just before a change: what is on screen fades into what is there after it. Changes that come together share one.
    func fade() {
        guard let layer, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, CACurrentMediaTime() - lastFade > Self.length else { return }
        lastFade = CACurrentMediaTime()
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Self.length
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "fade")
    }
    private static let length = 0.16
}

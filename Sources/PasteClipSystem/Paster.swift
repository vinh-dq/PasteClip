import AppKit
import ApplicationServices

/// Sends ⌘V to whichever app is frontmost. Requires Accessibility permission.
public enum Paster {
    public static var isTrusted: Bool { AXIsProcessTrusted() }

    public static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Posts ⌘V after `delay`, once the user has let go of any modifier keys (up to one second),
    /// so a held ⇧ or ⌃ from the triggering shortcut doesn't turn it into a different command. `allowed` is
    /// asked just before it's sent; `sent` is called after.
    public static func pasteIntoFrontApp(after delay: TimeInterval = 0, if allowed: @escaping () -> Bool = { true }, sent: @escaping () -> Void = {}) {
        guard isTrusted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            whenModifiersReleased(deadline: Date().addingTimeInterval(1)) {
                guard allowed() else { return }
                postCommand(key: 9) // V
                sent()
            }
        }
    }

    /// The text selected in the front app, as it tells macOS itself: at once, and without touching the
    /// clipboard. Nil when nothing is, and from apps that don't tell (many made with web technology).
    public static func selectedText() -> String? {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // An app that is busy isn't waited for.
        AXUIElementSetMessagingTimeout(element, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.1)
        var text: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &text) == .success else { return nil }
        return text as? String
    }

    /// Sends ⌘C to the front app once modifier keys are let go, then calls `completion`.
    public static func copyInFrontApp(then completion: @escaping () -> Void) {
        guard isTrusted else { return completion() }
        whenModifiersReleased(deadline: Date().addingTimeInterval(1)) {
            postCommand(key: 8) // C
            completion()
        }
    }

    private static func whenModifiersReleased(deadline: Date, _ action: @escaping () -> Void) {
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        if held.isEmpty || Date() > deadline {
            action()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { whenModifiersReleased(deadline: deadline, action) }
        }
    }

    private static func postCommand(key: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}

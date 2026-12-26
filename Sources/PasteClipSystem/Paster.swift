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
    /// asked just before it's sent; `sent` is called after, or `refused` when it wasn't.
    public static func pasteIntoFrontApp(after delay: TimeInterval = 0, if allowed: @escaping () -> Bool = { true }, sent: @escaping () -> Void = {}, refused: @escaping () -> Void = {}) {
        guard isTrusted else { return refused() }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            whenModifiersReleased(deadline: Date().addingTimeInterval(1)) {
                guard allowed() else { return refused() }
                postCommand(key: 9) // V
                sent()
            }
        }
    }

    /// The text selected in the front app, as it tells macOS itself: at once, and without touching the
    /// clipboard. Nil when nothing is, and from apps that don't tell (many made with web technology).
    public static func selectedText() -> String? {
        guard let field = focusedElement() else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &text) == .success else { return nil }
        return text as? String
    }

    /// Whether the text selected in the front app can be typed over: yes in a field, no on a page that is only
    /// read, nil when the app doesn't tell.
    public static func selectionIsEditable() -> Bool? {
        focusedElement().flatMap(isEditable)
    }

    private static func isEditable(_ field: AXUIElement) -> Bool? {
        for attribute in [kAXSelectedTextAttribute, kAXValueAttribute] {
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(field, attribute as CFString, &settable) == .success, settable.boolValue { return true }
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &value) == .success, let role = value as? String else { return nil }
        // Only when the app also tells what is selected there: some name the whole page for a field in it.
        guard ["AXWebArea", kAXStaticTextRole, kAXTextAreaRole, kAXTextFieldRole].contains(role) else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &text) == .success, (text as? String)?.isEmpty == false else { return nil }
        return false
    }

    /// The same from an app made with web technology (Chrome, Slack, VS Code…), which tells nothing until an assistive
    /// app says it's there: it's told so for a moment, and calls back on the main thread, within some 3 seconds.
    /// `text` is what was read as selected; only a field that has the same selected counts.
    public static func learnWhetherEditable(_ text: String, then completion: @escaping (Bool?, CGRect?) -> Void) {
        guard isTrusted, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return completion(nil, nil) }
        func letters(_ text: String) -> String { String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }) }
        DispatchQueue.global(qos: .userInitiated).async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var known: Bool?, place: CGRect?, elsewhere = 0
            // Electron's, then Chrome's own. One that is on already is someone else's, and stays.
            for name in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
                var before: CFTypeRef?
                AXUIElementCopyAttributeValue(app, name as CFString, &before)
                if (before as? Bool) == true { continue }
                let answer = AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue)
                // Chrome says it doesn't know this one, and does it.
                if name == "AXManualAccessibility", answer != .success { continue }
                let end = Date().addingTimeInterval(3)
                while known == nil, Date() < end {
                    usleep(60_000)
                    guard let field = focusedElement(of: pid) else { continue }
                    var said: CFTypeRef?
                    AXUIElementCopyAttributeValue(field, kAXSelectedTextAttribute as CFString, &said)
                    guard let said = said as? String else { continue }
                    if letters(said) == letters(text) || isPage(field) && !said.isEmpty { place = bounds(of: field) }
                    if letters(said) == letters(text) { known = isEditable(field) } else {
                        // Something was selected, but not in the field that would take the paste. Told for a second, not
                        // only while the app gets ready.
                        elsewhere += said.isEmpty || isPage(field) ? 1 : 0
                        if elsewhere >= 15 { known = false }
                    }
                }
                AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanFalse)
                break
            }
            let found = place
            DispatchQueue.main.async { completion(known, found.map(onScreen)) }
        }
    }

    /// Where the text selected in the front app is on the screen, as AppKit counts it; nil when the app doesn't tell.
    public static func selectionBounds() -> CGRect? { focusedElement().flatMap(bounds).map(onScreen) }

    private static func isPage(_ field: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .success && role as? String == "AXWebArea"
    }

    /// What is selected in a field, as far as its window shows it. From the top of the screen down.
    private static func bounds(of field: AXUIElement) -> CGRect? {
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        // Web pages have ranges of their own kind.
        for (range, lookup) in [(kAXSelectedTextRangeAttribute, kAXBoundsForRangeParameterizedAttribute), ("AXSelectedTextMarkerRange", "AXBoundsForTextMarkerRange")] {
            var found: CFTypeRef?, rect = CGRect.zero
            guard let selected = value(field, range), AXUIElementCopyParameterizedAttributeValue(field, lookup as CFString, selected, &found) == .success,
                  let found, CFGetTypeID(found) == AXValueGetTypeID(), AXValueGetValue(found as! AXValue, .cgRect, &rect), rect.width > 1, rect.height > 1 else { continue }
            if let window = value(field, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
                var origin = CGPoint.zero, size = CGSize.zero
                if let at = value(window as! AXUIElement, kAXPositionAttribute), AXValueGetValue(at as! AXValue, .cgPoint, &origin),
                   let of = value(window as! AXUIElement, kAXSizeAttribute), AXValueGetValue(of as! AXValue, .cgSize, &size) {
                    rect = rect.intersection(CGRect(origin: origin, size: size))
                }
            }
            if !rect.isNull, !rect.isEmpty { return rect }
        }
        return nil
    }

    private static func onScreen(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func focusedElement() -> AXUIElement? {
        guard isTrusted, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return focusedElement(of: app.processIdentifier)
    }

    private static func focusedElement(of pid: pid_t) -> AXUIElement? {
        let element = AXUIElementCreateApplication(pid)
        // An app that is busy isn't waited for.
        AXUIElementSetMessagingTimeout(element, 0.1)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.1)
        return field
    }

    /// Sends ⌘Z to the front app, to take back a paste.
    public static func undoInFrontApp() {
        guard isTrusted else { return }
        whenModifiersReleased(deadline: Date().addingTimeInterval(1)) { postCommand(key: 6) } // Z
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

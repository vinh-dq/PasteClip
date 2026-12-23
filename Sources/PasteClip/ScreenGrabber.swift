import AppKit
@preconcurrency import ScreenCaptureKit

/// Takes pictures of a part of the screen (or one window) with ScreenCaptureKit: everything on
/// it, popups, menus and PasteClip's own windows included, except those it's told to leave out.
/// Made once, then `grab()` as often as needed: scroll capture takes about ten a second.
struct ScreenGrabber {
    private let filter: SCContentFilter
    /// The part of the display to take, in points from its top left; nil for the whole filter.
    private let source: CGRect?
    private let width: Int
    private let height: Int
    private let shadows: Bool
    /// Pixels per point of the screen it reads.
    let scale: CGFloat

    /// What's on the screens now. Asking takes a few hundredths of a second, so one answer
    /// serves every screen of a screenshot.
    static func content() async -> SCShareableContent? {
        try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// Which of PasteClip's windows stay out of a picture.
    enum Hidden {
        /// These, by window number.
        case windows(Set<CGWindowID>)
        /// Those not on screen yet when it started: the scroll capture's frame and panel, which
        /// macOS may not list the moment they're put up, and anything shown while it runs.
        case ownExcept(Set<CGWindowID>)
    }

    /// A region in screen coordinates as AppKit gives them (origin at the bottom left).
    static func region(_ rect: NSRect, hiding hidden: Hidden = .windows([]), in content: SCShareableContent? = nil) async -> ScreenGrabber? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSPoint(x: rect.midX, y: rect.midY), $0.frame, false) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return nil }
        let known: SCShareableContent?
        if let content { known = content } else { known = await Self.content() }
        guard let known, let display = known.displays.first(where: { $0.displayID == number }) else { return nil }
        let filter: SCContentFilter
        switch hidden {
        case .windows(let ids):
            filter = SCContentFilter(display: display, excludingWindows: known.windows.filter { ids.contains($0.windowID) })
        case .ownExcept(let ids):
            filter = SCContentFilter(display: display, excludingApplications: known.applications.filter { $0.processID == getpid() },
                                     exceptingWindows: known.windows.filter { ids.contains($0.windowID) })
        }
        // ScreenCaptureKit counts from the top left of the display.
        let source = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        return ScreenGrabber(filter: filter, source: source,
                             width: Int((rect.width * screen.backingScaleFactor).rounded()),
                             height: Int((rect.height * screen.backingScaleFactor).rounded()),
                             shadows: true, scale: screen.backingScaleFactor)
    }

    /// One window, by itself: what is over it or behind it doesn't show, nor does its shadow.
    static func window(_ window: SCWindow, scale: CGFloat) -> ScreenGrabber {
        ScreenGrabber(filter: SCContentFilter(desktopIndependentWindow: window), source: nil,
                      width: max(Int((window.frame.width * scale).rounded()), 1),
                      height: max(Int((window.frame.height * scale).rounded()), 1), shadows: false, scale: scale)
    }

    func grab() async -> CGImage? {
        // From macOS 26 the older call leaves out the shadows around windows and popups.
        if #available(macOS 26.0, *) {
            let configuration = SCScreenshotConfiguration()
            if let source { configuration.sourceRect = source }
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = false
            configuration.ignoreShadows = !shadows
            // A window on its own: with the windows attached to it (the shelf's glow is wider than
            // the shelf) it came out shrunk to fit them all.
            if source == nil { configuration.includeChildWindows = false }
            configuration.displayIntent = .local
            configuration.dynamicRange = .sdr
            if let image = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration).sdrImage {
                return image
            }
        }
        let configuration = SCStreamConfiguration()
        if let source { configuration.sourceRect = source }
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = !shadows
        if source == nil, #available(macOS 14.2, *) { configuration.includeChildWindows = false }
        configuration.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

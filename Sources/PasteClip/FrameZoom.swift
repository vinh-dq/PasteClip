import AppKit
import os
import PasteClipSystem

/// What fingers and wheels sent and whether it was for a picture; only seen by someone who asks macOS for it, and never kept.
let zoomLog = Logger(subsystem: "io.github.cmdn-vinhdang.pasteclip", category: "zoom")

/// How closely the picture in the large frame is looked at. It outlives the views, so that the picture and its translation are
/// seen at the same place as one goes back and forth between them; another picture starts whole.
final class FrameZoom: ObservableObject {
    struct Reading: Equatable { var fits = true, percent = 100 }

    /// Asked for from closer than whole once, a picture needs all its pixels: its path.
    @Published private(set) var sharp: String?
    /// For the header only, which is all that is drawn again while fingers pinch.
    let reading = ViewState(Reading())
    /// The picture on screen, for the keys, the header and fingers beside it.
    weak var picture: FramePicture.PictureScroll?

    /// Points on screen for a point of the picture; nil as it fits.
    var scale: CGFloat?
    /// The middle of what is seen, as a part of the picture.
    var middle = CGPoint(x: 0.5, y: 0.5)
    private var shown = ""

    /// Another picture, or another place for it, starts as it fits.
    func begin(_ picture: String) {
        guard picture != shown else { return }
        shown = picture
        scale = nil
    }

    func sharpen(_ path: String) { if sharp != path { sharp = path } }

    /// Another clip.
    func forget() { begin("") }

    func tell(fits: Bool, percent: Int, path: String) {
        let new = Reading(fits: fits, percent: percent)
        // Laying out may be part of a view being updated.
        DispatchQueue.main.async { [self] in
            if reading.value != new { reading.value = new }
            if !fits { sharpen(path) }
        }
    }
}

/// macOS sends what two fingers do on the trackpad, other than scrolling, to the app in front and not to the window under the pointer. The
/// shelf leaves the app it was opened over in front, so it never got a pinch. This sees them while the shelf is open, and keeps those
/// that are for the shelf from the app behind. Without the Accessibility permission it can only see them. It never sees keys.
final class PinchWatch {
    private var tap: CFMachPort?
    var isOn: Bool { tap != nil }
    private var source: CFRunLoopSource?
    /// True when the event was for the shelf.
    private let take: (NSEvent) -> Bool

    init(take: @escaping (NSEvent) -> Bool) { self.take = take }
    deinit { stop() }

    func start() {
        guard tap == nil else { return }
        // Trackpad gestures come as type 29; AppKit tells which they are.
        let seen: CGEventTapCallBack = { _, type, event, owner in
            guard let owner else { return Unmanaged.passUnretained(event) }
            let watch = Unmanaged<PinchWatch>.fromOpaque(owner).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = watch.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            // `NSApp.isActive` says nothing here: it's true while the shelf has the keys, and the pinch still goes to the app in front.
            guard let made = NSEvent(cgEvent: event), made.type == .magnify || made.type == .smartMagnify else { return Unmanaged.passUnretained(event) }
            return watch.take(made) ? nil : Unmanaged.passUnretained(event)
        }
        let owner = Unmanaged.passUnretained(self).toOpaque(), ways: [CGEventTapOptions] = Paster.isTrusted ? [.defaultTap, .listenOnly] : [.listenOnly]
        guard let tap = ways.lazy.compactMap({ CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: $0, eventsOfInterest: CGEventMask(1) << 29, callback: seen, userInfo: owner) }).first else {
            return zoomLog.error("no pinches: macOS gave no event tap")
        }
        zoomLog.debug("watching for pinches, trusted \(Paster.isTrusted)")
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }
}

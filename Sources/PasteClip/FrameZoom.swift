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
///
/// Everything a trackpad sends, for every app, waits for the answer given here. So it's given on a thread that does nothing else: on the
/// main one, busy as the shelf opens, scrolling stood still and a click in another app came late.
final class PinchWatch {
    private struct Shared { var places: [CGRect] = []; var tap: CFMachPort? }
    private let shared = OSAllocatedUnfairLock(uncheckedState: Shared())
    private var tap: CFMachPort?, isTrusted = false
    private(set) var isOn = false
    /// On the main thread, a moment later.
    private let take: (NSEvent) -> Void

    init(take: @escaping (NSEvent) -> Void) { self.take = take }

    /// The kinds of gesture, as the event itself says it.
    private static let kind = CGEventField(rawValue: 110)!, zoom: Int64 = 8, doubleTap: Int64 = 22

    /// Where pinches are kept from the app behind, on the screen from its top left as events have it.
    func cover(_ places: [CGRect]) { shared.withLockUnchecked { $0.places = places } }

    /// Made as the app starts, and from then on only turned on and off: for a second after one is made, macOS drops all that comes from the
    /// trackpad, for every app. Made anew each time the shelf opened, it couldn't be scrolled at first.
    func prepare() {
        // The permission may have been given since.
        if tap != nil, isTrusted != Paster.isTrusted { discard() }
        guard tap == nil else { return }
        make()
        if !isOn, let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    func start() {
        prepare()
        guard let tap else { return zoomLog.error("no pinches: macOS gave no event tap") }
        CGEvent.tapEnable(tap: tap, enable: true)
        isOn = true
        zoomLog.debug("watching for pinches, trusted \(self.isTrusted)")
    }

    func stop() {
        isOn = false
        cover([])
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private func make() {
        isTrusted = Paster.isTrusted
        let seen: CGEventTapCallBack = { _, type, event, owner in
            guard let owner else { return Unmanaged.passUnretained(event) }
            return Unmanaged<PinchWatch>.fromOpaque(owner).takeUnretainedValue().sees(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        // It lives as long as the app does, as the shelf.
        let owner = Unmanaged.passUnretained(self).toOpaque(), ways: [CGEventTapOptions] = isTrusted ? [.defaultTap, .listenOnly] : [.listenOnly]
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [shared] in
            let made = ways.lazy.compactMap({ CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: $0, eventsOfInterest: CGEventMask(1) << 29, callback: seen, userInfo: owner) }).first
            shared.withLockUnchecked { $0.tap = made }
            if let made { CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, made, 0), .commonModes) }
            ready.signal()
            // Until the tap is given up, which takes its source away.
            if made != nil { CFRunLoopRun() }
        }
        thread.name = "Pinches"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        tap = shared.withLockUnchecked { $0.tap }
    }

    private func discard() {
        if let tap { CFMachPortInvalidate(tap) }
        shared.withLockUnchecked { $0.tap = nil }
        tap = nil
    }

    /// On the thread of its own. True when it's kept from the app in front.
    private func sees(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = shared.withLockUnchecked({ $0.places.isEmpty ? nil : $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let kind = event.getIntegerValueField(Self.kind)
        guard kind == Self.zoom || kind == Self.doubleTap else { return false }
        let place = pointer()
        guard shared.withLockUnchecked({ $0.places.contains { $0.contains(place) } }), let copy = event.copy() else { return false }
        // `NSApp.isActive` says nothing here: it's true while the shelf has the keys, and the pinch still goes to the app in front.
        DispatchQueue.main.async { [take] in if let made = NSEvent(cgEvent: copy) { take(made) } }
        return true
    }

    /// Where the pointer is, from the top left of the first screen; `Walkthrough` has one of its own.
    var pointer: () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero }
}

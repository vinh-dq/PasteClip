import CoreGraphics
import Foundation
import Testing
@testable import PasteClipCore

private let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)

private func info(_ id: Int, _ frame: CGRect, layer: Int = 0, pid: Int32 = 7, alpha: Double = 1) -> [String: Any] {
    [kCGWindowNumber as String: CGWindowID(id), kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: pid,
     kCGWindowOwnerName as String: "App", kCGWindowAlpha as String: alpha,
     kCGWindowBounds as String: frame.dictionaryRepresentation]
}

@Test func popupsAndPasteClipsOwnWindowsCanBePickedButNotOverlays() {
    let list = [
        info(1, CGRect(x: 0, y: 0, width: 1710, height: 38), layer: 24),        // the menu bar
        info(2, CGRect(x: 900, y: 0, width: 40, height: 38), layer: 25),        // an item in it
        info(3, CGRect(x: 900, y: 40, width: 300, height: 400), layer: 101),    // a menu
        info(4, screen, layer: 20),                                             // the Dock's window
        info(5, CGRect(x: 1514, y: 414, width: 196, height: 308), layer: 25, pid: 1),  // the timer
        info(6, CGRect(x: 1500, y: 400, width: 220, height: 330), layer: 25, pid: 1),  // its glow
        info(7, CGRect(x: 10, y: 10, width: 300, height: 300), layer: 3, alpha: 0),
        info(8, CGRect(x: 10, y: 60, width: 200, height: 26), layer: 101),      // a menu of one item
        info(9, screen),                                                        // a full-screen app
        info(10, screen, layer: -5),                                            // the desktop
    ]
    #expect(ScreenWindow.pickable(from: list, own: 1, ownShown: [5], screens: [screen]).map(\.id) == [3, 5, 8, 9])
}

@Test func aPopupIsPickedByWhatShowsOfIt() throws {
    // 200 × 100 with a panel at (40, 20), 100 × 50, and a faint shadow around it.
    let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 0, alpha: 0.2))
    context.fill(CGRect(x: 20, y: 10, width: 140, height: 80))
    context.setFillColor(CGColor(gray: 1, alpha: 0.6))
    context.fill(CGRect(x: 40, y: 30, width: 100, height: 50))
    let image = try #require(context.makeImage())
    let shape = try #require(WindowShape(image))
    let window = ScreenWindow(id: 1, owner: "App", layer: 25, frame: CGRect(x: 500, y: 300, width: 200, height: 100), shape: shape)
    #expect(window.visibleFrame == CGRect(x: 540, y: 320, width: 100, height: 50))
    #expect(window.shows(at: CGPoint(x: 560, y: 340)))
    #expect(!window.shows(at: CGPoint(x: 510, y: 310)))
    #expect(!window.shows(at: CGPoint(x: 100, y: 100)))
}

@Test func aWindowWithNothingToSeeHasNoShape() throws {
    let context = try #require(CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    #expect(WindowShape(image) == nil)
}

import Foundation
import Testing
@testable import PasteClipCore

struct GridWalkTests {
    // Today 0–4 in rows of three (0 1 2 / 3 4), yesterday 5–6, older 7–13 (7 8 9 / 10 11 12 / 13).
    private let groups = [5, 2, 7]

    @Test(arguments: [(0, 3), (2, 4), (3, 5), (4, 6), (6, 8), (10, 13), (12, 13), (13, 13)])
    func down(from: Int, to: Int) { #expect(GridWalk.step(from: from, down: true, groups: groups, columns: 3) == to) }

    @Test(arguments: [(1, 1), (4, 1), (5, 3), (6, 4), (8, 6), (9, 6), (13, 10)])
    func up(from: Int, to: Int) { #expect(GridWalk.step(from: from, down: false, groups: groups, columns: 3) == to) }

    @Test func nothingToWalk() {
        #expect(GridWalk.step(from: 0, down: true, groups: [], columns: 3) == 0)
        #expect(GridWalk.step(from: 0, down: true, groups: [1], columns: 0) == 0)
    }

    @Test func columns() {
        #expect(GridWalk.columns(in: 720, least: 226, gap: 10) == 3)
        #expect(GridWalk.columns(in: 100, least: 226, gap: 10) == 1)
    }
}

struct ChatListTests {
    /// Closed or open, the list of chats is as it was left, also after a restart.
    @Test func staysAsLeft() {
        let name = "pasteclip-test-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppSettings(defaults: defaults).aiShowsChats)
        AppSettings(defaults: defaults).aiShowsChats = false
        #expect(!AppSettings(defaults: defaults).aiShowsChats)
        AppSettings(defaults: defaults).aiShowsChats = true
        #expect(AppSettings(defaults: defaults).aiShowsChats)
    }
}

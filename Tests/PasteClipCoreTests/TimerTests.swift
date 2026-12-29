import Foundation
import Testing
@testable import PasteClipCore

private func date(_ h: Int, _ m: Int, day: Int = 1) -> Date {
    var c = DateComponents(); c.year = 2026; c.month = 11; c.day = day; c.hour = h; c.minute = m
    return Calendar.current.date(from: c)!
}

@Test func minutesStayBetweenOneAndADay() {
    #expect(TimerMath.clampMinutes(0) == 1)
    #expect(TimerMath.clampMinutes(25) == 25)
    #expect(TimerMath.clampMinutes(5000) == 1440)
}

@Test func clockTextBecomesTheNextTimeItReads() {
    let now = date(14, 10)
    #expect(TimerMath.parseClock("16:30", now: now) == date(16, 30))
    #expect(TimerMath.parseClock("1630", now: now) == date(16, 30))
    #expect(TimerMath.parseClock("9h05", now: now) == date(9, 5, day: 2))   // passed today: tomorrow
    #expect(TimerMath.parseClock("4:30pm", now: now) == date(16, 30))
    #expect(TimerMath.parseClock("12am", now: now) == date(0, 0, day: 2))
    #expect(TimerMath.parseClock("14:10", now: now) == date(14, 10, day: 2)) // now itself is not "later"
    #expect(TimerMath.parseClock("25:00", now: now) == nil)
    #expect(TimerMath.parseClock("12:75", now: now) == nil)
    #expect(TimerMath.parseClock("soon", now: now) == nil)
}

@Test func minutesUntilAnEndRoundAndRespectTheLimits() {
    let now = date(14, 10)
    #expect(TimerMath.minutes(until: date(16, 30), from: now) == 140)
    #expect(TimerMath.minutes(until: now.addingTimeInterval(10), from: now) == nil)
    #expect(TimerMath.minutes(until: now.addingTimeInterval(86_400), from: now) == 1440)
    #expect(TimerMath.minutes(until: now.addingTimeInterval(86_400 + 3600), from: now) == nil)
}

@Test func nameAndMinutesAreSplitFromOneLine() {
    #expect(TimerMath.splitNameAndMinutes("Họp nhóm 25") == ("Họp nhóm", 25))
    #expect(TimerMath.splitNameAndMinutes("25") == ("", 25))
    #expect(TimerMath.splitNameAndMinutes("Call 90 min") == ("Call", 90))
    #expect(TimerMath.splitNameAndMinutes("Read").minutes == nil)
}

@Test func aTaskCountsDownFromItsEndTime() {
    let now = date(14, 0)
    let t = TimerTask(name: "x", total: 600, endsAt: now.addingTimeInterval(600))
    #expect(t.minutesLeft(at: now) == 10)
    #expect(t.minutesLeft(at: now.addingTimeInterval(59)) == 10)   // 541 s rounds up
    #expect(t.minutesLeft(at: now.addingTimeInterval(599)) == 1)
    #expect(t.isDue(at: now.addingTimeInterval(600)))
    #expect(abs(t.progress(at: now.addingTimeInterval(300)) - 0.5) < 0.001)
}

@Test func storeKeepsHistoryNewestFirstWithHowEachEnded() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("timer-\(UUID())")
    let store = TimerStore(directory: dir)
    let now = date(14, 0)
    let a = store.add(name: "A", minutes: 10, now: now)
    let b = store.add(name: " ", minutes: 5000, now: now)
    #expect(store.task(b.id)?.name == "Timer")
    #expect(store.task(b.id)?.total == 86_400.0)
    store.setRemaining(a.id, minutes: 30, now: now)
    #expect(store.task(a.id)?.total == 1_800.0)
    store.setRemaining(a.id, minutes: 10, now: now)
    #expect(store.task(a.id)?.total == 600.0)
    store.setRemaining(a.id, minutes: 30, now: now)
    #expect(store.setEnd(a.id, to: date(16, 30), now: now))
    #expect(store.task(a.id)?.total == 9_000.0)
    #expect(!store.setEnd(a.id, to: now.addingTimeInterval(5), now: now))
    store.finish(a.id, as: .done, now: date(14, 5))
    store.finish(b.id, as: .cancelled, now: date(14, 6))
    #expect(store.history.map(\.outcome) == [.cancelled, .done])
    #expect(store.history.last?.minutes == 150)
    store.deleteRecord(store.history[0].id)
    #expect(store.history.map(\.outcome) == [.done])
    store.finish(store.add(name: "C", minutes: 5, now: now).id, as: .done, now: date(14, 7))
    store.clearHistory()
    #expect(store.history.isEmpty)
    store.finish(store.add(name: "D", minutes: 5, now: now).id, as: .done, now: date(14, 8))
    store.finish(store.add(name: "E", minutes: 5, now: now).id, as: .cancelled, now: date(14, 9))
    #expect(store.tasks.isEmpty)
    store.flush()
    #expect(TimerStore(directory: dir).history.count == 2)
}

@Test func lengthsAreWrittenShortAndDragsReachADay() {
    #expect(TimerMath.label(minutes: 25) == "25 min")
    #expect(TimerMath.label(minutes: 65) == "1 h 05")
    #expect(TimerMath.label(minutes: 1440) == "24 h")
    #expect(TimerMath.ringLabel(minutes: 999) == "999")
    #expect(TimerMath.ringLabel(minutes: 1437) == "24h")
    #expect(TimerMath.ringLabel(minutes: 1000) == "17h")
    #expect(TimerMath.dragMinutes(distance: 30) == 3)
    #expect(TimerMath.dragMinutes(distance: -30) == -3)
    #expect(TimerMath.dragMinutes(distance: 1400) >= 1440)
    #expect(TimerMath.dragMinutes(distance: 1000) < 1440)
}

private func tasks(_ minutes: [Int]) -> [TimerTask] {
    minutes.enumerated().map { TimerTask(name: "t\($0.offset)", total: Double($0.element) * 60, endsAt: date(10, 0).addingTimeInterval(Double($0.element) * 60)) }
}

@Test func widgetShowsAtMostTheLimitAndCountsTheRest() {
    let all = tasks(Array(1...15))
    let r = TimerLayout.visible(all, limit: 8, byRemaining: false)
    #expect(r.shown.map(\.name) == all.prefix(8).map(\.name) && r.hidden == 7)
    #expect(TimerLayout.visible(all, limit: 20, byRemaining: false).hidden == 0)
}

@Test func ringsCanBeOrderedBySoonestEnd() {
    let all = tasks([30, 5, 20])
    let r = TimerLayout.visible(all, limit: 2, byRemaining: true)
    #expect(r.shown.map(\.name) == ["t1", "t2"] && r.hidden == 1 && r.rest.map(\.name) == ["t0"])
}

@Test func theOpenTaskIsNeverHidden() {
    let all = tasks(Array(1...12))
    let r = TimerLayout.visible(all, limit: 4, byRemaining: false, pinned: all[10].id)
    #expect(r.shown.contains { $0.id == all[10].id } && r.shown.count == 4 && r.hidden == 8)
}

@Test func ringToneHasThreeSteps() {
    #expect(TimerMath.tone(progress: 1) == .green && TimerMath.tone(progress: 0.51) == .green)
    #expect(TimerMath.tone(progress: 0.5) == .yellow && TimerMath.tone(progress: 0.21) == .yellow)
    #expect(TimerMath.tone(progress: 0.2) == .red && TimerMath.tone(progress: 0) == .red)
    #expect(TimerMath.tone(progress: -1) == .red)
}

@Test func anUnreadableTimerFileIsKeptAside() throws {
    let folder = Scratch.folder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("not timers".utf8).write(to: folder.appendingPathComponent("timers.json"))
    _ = TimerStore(directory: folder)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("timers-unreadable-") })
}

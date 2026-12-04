import Foundation

/// One running countdown. It stores when it ends, not how much is left, so it stays right across
/// sleep, relaunch and a busy main thread.
public struct TimerTask: Identifiable, Codable, Equatable {
    public var id = UUID()
    public var name: String
    /// The length the ring is measured against; it grows when the task is extended.
    public var total: TimeInterval
    public var endsAt: Date

    public init(name: String, total: TimeInterval, endsAt: Date) {
        self.name = name
        self.total = total
        self.endsAt = endsAt
    }

    public func remaining(at now: Date = Date()) -> TimeInterval { endsAt.timeIntervalSince(now) }
    public func isDue(at now: Date = Date()) -> Bool { remaining(at: now) <= 0 }
    /// Minutes shown in the ring: rounded up, never 0 while it is still running.
    public func minutesLeft(at now: Date = Date()) -> Int { max(1, Int((remaining(at: now) / 60).rounded(.up))) }
    /// 1 when it starts, 0 when it is due.
    public func progress(at now: Date = Date()) -> Double {
        total > 0 ? min(1, max(0, remaining(at: now) / total)) : 0
    }
}

/// How a task left the list.
public enum TimerOutcome: String, Codable {
    case done, cancelled
}

/// A line in the history: a task that was completed or cancelled.
public struct TimerRecord: Identifiable, Codable, Equatable {
    public var id = UUID()
    public var name: String
    public var minutes: Int
    public var outcome: TimerOutcome
    public var finishedAt: Date
}

/// The pure arithmetic of durations and clock times, kept apart from the UI so it can be tested.
public enum TimerMath {
    public static let minMinutes = 1
    /// A task can run for a whole day.
    public static let maxMinutes = 1440
    public static let snoozeMinutes = 5

    public static func clampMinutes(_ minutes: Int) -> Int { min(maxMinutes, max(minMinutes, minutes)) }

    /// The colour of a running ring's glow, like a battery: green with most of the time left, then yellow, orange
    /// and red as it runs out. `progress` is 1 when the task starts and 0 when it is due; the colour blends
    /// smoothly between the stops, so it never jumps. Components are 0...1.
    public static func glowColor(progress: Double) -> (red: Double, green: Double, blue: Double) {
        let stops: [(at: Double, rgb: (Double, Double, Double))] = [
            (1, (52, 199, 89)), (0.6, (160, 210, 60)), (0.4, (255, 204, 0)), (0.2, (255, 149, 0)), (0.08, (255, 59, 48)),
        ]
        let p = min(1, max(0, progress))
        for (a, b) in zip(stops, stops.dropFirst()) where p <= a.at && p >= b.at {
            let t = (a.at - p) / (a.at - b.at)
            func mix(_ x: Double, _ y: Double) -> Double { (x + (y - x) * t) / 255 }
            return (mix(a.rgb.0, b.rgb.0), mix(a.rgb.1, b.rgb.1), mix(a.rgb.2, b.rgb.2))
        }
        return (1, 59 / 255, 48 / 255)
    }

    /// "16:30", "1630", "9:05", "9h05", "4:30pm" → the next time the clock reads that, after `now`.
    /// A time that has passed today means tomorrow, so typing 08:00 at 17:00 gives tomorrow morning.
    /// Returns nil for text that isn't a time, or one further off than 24 hours (never the case here).
    public static func parseClock(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased()
        var pm: Bool?
        for (suffix, value) in [("am", false), ("pm", true), ("a", false), ("p", true)] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            pm = value
            break
        }
        s = s.replacingOccurrences(of: "h", with: ":").replacingOccurrences(of: ".", with: ":")
        var hour: Int, minute: Int
        if s.contains(":") {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let h = Int(parts[0]), let m = parts[1].isEmpty ? 0 : Int(parts[1]), parts[1].count <= 2
            else { return nil }
            (hour, minute) = (h, m)
        } else {
            guard let n = Int(s), s.count <= 4 else { return nil }
            (hour, minute) = s.count <= 2 ? (n, 0) : (n / 100, n % 100)
        }
        if let pm {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (pm ? 12 : 0)
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        guard let today = calendar.date(from: parts) else { return nil }
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today)
    }

    /// Whole minutes from `now` to `end`, rounded to the nearest, kept within a task's limits;
    /// nil when it would be shorter than one minute or longer than a day.
    public static func minutes(until end: Date, from now: Date = Date()) -> Int? {
        let m = Int((end.timeIntervalSince(now) / 60).rounded())
        return (minMinutes...maxMinutes).contains(m) ? m : nil
    }

    /// What goes in a ring: the minutes left, or hours once that is four digits and would not fit.
    public static func ringLabel(minutes: Int) -> String {
        minutes < 1000 ? String(minutes) : "\((minutes + 59) / 60)h"
    }

    /// "25 min", "1 h 05", "24 h": how a length is written on the widget.
    public static func label(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
    }

    /// Minutes a drag of `distance` points adds (or takes off, when negative). Slow at first, one minute
    /// per 10 points for the first 100, so a short task can be set exactly; faster the further it goes, so that a whole day
    /// is reachable inside one screen width.
    public static func dragMinutes(distance: Double) -> Int {
        let a = abs(distance)
        let over = max(0, a - 100)
        return Int((a / 10 + over * over / 1000).rounded()) * (distance < 0 ? -1 : 1)
    }

    /// The name and minutes typed in one go: "Họp nhóm 25" → ("Họp nhóm", 25). No number: nil minutes.
    public static func splitNameAndMinutes(_ text: String) -> (name: String, minutes: Int?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: #"\s*\d{1,4}\s*(m|min|p|phút)?$"#, options: [.regularExpression, .caseInsensitive]),
              let n = Int(trimmed[range].filter(\.isNumber))
        else { return (trimmed, nil) }
        return (String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces), clampMinutes(n))
    }
}

/// The running tasks and the history of finished ones, kept in `timers.json` beside the notes.
public final class TimerStore: ObservableObject {
    @Published public private(set) var tasks: [TimerTask] = []
    @Published public private(set) var history: [TimerRecord] = []
    /// History kept; older lines drop off.
    public static let historyLimit = 200

    private struct Saved: Codable {
        var tasks: [TimerTask]
        var history: [TimerRecord]
    }

    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "PasteClip.TimerStore.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("timers.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            tasks = saved.tasks
            history = saved.history
        }
    }

    public func task(_ id: UUID) -> TimerTask? { tasks.first { $0.id == id } }

    @discardableResult
    public func add(name: String, minutes: Int, now: Date = Date()) -> TimerTask {
        let m = TimerMath.clampMinutes(minutes)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = TimerTask(name: trimmed.isEmpty ? "Timer" : trimmed, total: TimeInterval(m * 60),
                             endsAt: now.addingTimeInterval(TimeInterval(m * 60)))
        tasks.append(task)
        scheduleSave()
        return task
    }

    /// Sets how long is left (the drag handle): the ring restarts full at the new length, so dragging back down never leaves it at the largest value passed.
    public func setRemaining(_ id: UUID, minutes: Int, now: Date = Date()) {
        change(id) {
            let seconds = TimeInterval(TimerMath.clampMinutes(minutes) * 60)
            $0.endsAt = now.addingTimeInterval(seconds)
            $0.total = seconds
        }
    }

    /// Ends the task at a clock time (typed by hand). False when that is not between a minute and a day away.
    @discardableResult
    public func setEnd(_ id: UUID, to end: Date, now: Date = Date()) -> Bool {
        guard TimerMath.minutes(until: end, from: now) != nil else { return false }
        // Ends exactly at the typed time, not at the nearest whole minute from now.
        change(id) {
            $0.endsAt = end
            $0.total = end.timeIntervalSince(now)
        }
        return true
    }

    /// Gives a task that is due five more minutes.
    public func snooze(_ id: UUID, minutes: Int = TimerMath.snoozeMinutes, now: Date = Date()) {
        setRemaining(id, minutes: minutes, now: now)
    }

    public func finish(_ id: UUID, as outcome: TimerOutcome, now: Date = Date()) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        let t = tasks.remove(at: i)
        history.insert(TimerRecord(name: t.name, minutes: Int((t.total / 60).rounded()), outcome: outcome, finishedAt: now), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        scheduleSave()
    }

    public func deleteRecord(_ id: UUID) {
        history.removeAll { $0.id == id }
        scheduleSave()
    }

    public func clearHistory() {
        history = []
        scheduleSave()
    }

    private func change(_ id: UUID, _ edit: (inout TimerTask) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        edit(&tasks[i])
        scheduleSave()
    }

    // MARK: - Saving

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Writes now (at quit).
    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        write(sync: true)
    }

    private func write(sync: Bool = false) {
        let snapshot = Saved(tasks: tasks, history: history)
        let url = fileURL
        let job = {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        if sync { ioQueue.sync(execute: job) } else { ioQueue.async(execute: job) }
    }
}

/// Which rings the widget draws: the window is only so wide, so past `limit` the rest are counted, not drawn.
public enum TimerLayout {
    public static let minLimit = 4
    public static let maxLimit = 10
    public static let defaultLimit = 8

    /// The tasks to draw, in order, and how many are left out. A task the pill is open on is always drawn
    /// (it takes the last place), so a task that falls due is never hidden behind the "+N".
    public static func visible(_ tasks: [TimerTask], limit: Int, byRemaining: Bool, pinned: UUID? = nil,
                               now: Date = Date()) -> (shown: [TimerTask], hidden: Int, rest: [TimerTask]) {
        let ordered = byRemaining ? tasks.sorted { $0.endsAt < $1.endsAt } : tasks
        let limit = max(1, limit)
        guard ordered.count > limit else { return (ordered, 0, []) }
        var shown = Array(ordered.prefix(limit))
        if let pinned, !shown.contains(where: { $0.id == pinned }), let task = ordered.first(where: { $0.id == pinned }) {
            shown[limit - 1] = task
        }
        let rest = ordered.filter { task in !shown.contains { $0.id == task.id } }
        return (shown, rest.count, rest)
    }
}

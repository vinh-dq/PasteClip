import PasteClipCore
import SwiftUI

// Small looping pictures and picture tiles for Settings, so a setting shows what it does.
// Only the settings that change how PasteClip looks or behaves on screen get one.

/// A mini screen that plays `content` on a loop, with a one-line caption under it.
/// `content` gets the loop position (0...1) and draws everything as a pure function of it.
struct SettingDemo<Content: View>: View {
    let caption: String
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let period = 3.6

    var body: some View {
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
                let t = reduceMotion ? 0.8 : timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: period) / period
                MiniScreen { content(t) }
            }
            Text(caption)
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MiniScreen<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack { content }
            .frame(maxWidth: .infinity)
            .frame(height: 124)
            .background(Wallpaper())
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct Wallpaper: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.62, green: 0.55, blue: 0.93), Color(red: 0.90, green: 0.60, blue: 0.80)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double {
    let x = min(max((t - from) / (to - from), 0), 1)
    return x * x * (3 - 2 * x)
}

/// A clip card as the shelf draws it: a white card, a small label capsule top left, lines of text.
private struct MiniClip: View {
    var size = CGSize(width: 26, height: 28)
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor))
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 2) {
                        Circle().fill(Color.accentColor.opacity(0.7)).frame(width: 5, height: 5)
                        Capsule().fill(.secondary.opacity(0.5)).frame(width: size.width * 0.22, height: 2)
                    }
                    .padding(.horizontal, 2).frame(height: 7)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    Capsule().frame(width: size.width * 0.7, height: 2)
                    Capsule().frame(width: size.width * 0.8, height: 2)
                    Capsule().frame(width: size.width * 0.45, height: 2)
                }
                .foregroundStyle(.secondary.opacity(0.35)).padding(4)
            }
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
    }
}

// MARK: - Shelf edge

/// The shelf as it is: one wide glass panel along the edge, tabs and search on top, a row of cards below.
private struct MiniShelf: View {
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Capsule().fill(.primary.opacity(0.28)).frame(width: 26, height: 7)
                Capsule().fill(.primary.opacity(0.12)).frame(width: 22, height: 7)
                Capsule().fill(.primary.opacity(0.12)).frame(width: 22, height: 7)
                Spacer()
                Capsule().fill(.primary.opacity(0.12)).frame(width: 46, height: 7)
            }
            HStack(spacing: 5) {
                ForEach(0..<8, id: \.self) { _ in MiniClip(size: CGSize(width: 44, height: 46)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).clipped()
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.05)],
                                         startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }
}

struct ShelfEdgePreview: View {
    let edge: ShelfEdge

    var body: some View {
        SettingDemo(caption: edge == .bottom ? "The shelf slides up from the bottom of the screen."
                                             : "The shelf slides down from the top of the screen.") { t in
            let slide = (1 - ramp(t, 0.1, 0.35)) * (edge == .bottom ? 90 : -90)
            VStack {
                if edge == .bottom { Spacer() }
                MiniShelf().offset(y: slide)
                if edge == .top { Spacer() }
            }
            .padding(8)
        }
    }
}

// MARK: - Paste mode

struct PasteModePreview: View {
    let mode: PasteMode

    var body: some View {
        SettingDemo(caption: mode == .frontApp ? "Click a clip and it appears in the app you were using."
                                               : "Click a clip and it is copied; press ⌘V where you want it.") { t in
            let fly = ramp(t, 0.15, 0.5)
            ZStack {
                // The app the clip goes into.
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().frame(width: 60, height: 3).foregroundStyle(.secondary.opacity(0.4))
                    Capsule().frame(width: mode == .frontApp ? 70 * ramp(t, 0.5, 0.75) : 0, height: 4)
                        .foregroundStyle(Color.accentColor)
                }
                .padding(10).frame(width: 110, height: 60, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .position(x: 80, y: 42)

                MiniClip()
                    .scaleEffect(mode == .frontApp ? 1 - 0.35 * fly : 1)
                    .opacity(mode == .frontApp ? 1 - ramp(t, 0.5, 0.65) : 1)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: mode == .clipboard ? 2 : 0))
                    .position(x: 230 - 140 * (mode == .frontApp ? fly : 0), y: 84 - 44 * (mode == .frontApp ? fly : 0))

                if mode == .clipboard {
                    Text("Copied ✓").font(.system(size: 9, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.7), in: Capsule())
                        .opacity(ramp(t, 0.15, 0.25) * (1 - ramp(t, 0.55, 0.65)))
                        .position(x: 230, y: 52)
                    Text("⌘ V").font(.system(size: 10, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 5))
                        .offset(y: t > 0.6 && t < 0.7 ? 1.5 : 0)
                        .position(x: 80, y: 100)
                }
            }
            .frame(width: 300, height: 124)
        }
    }
}

// MARK: - Timer

struct TimerPreview: View {
    let vertical: Bool
    let scale: Double
    let count: Int

    private let colors: [Color] = [.orange, .green, .blue, .pink, .purple]

    var body: some View {
        SettingDemo(caption: vertical ? "Timers stack in a column that grows upward."
                                      : "Timers sit in a row beside the +. Each ring drains as time passes.") { t in
            let d = 30 * scale
            let n = min(max(count, 1), 4)
            ZStack(alignment: .bottomLeading) {
                Group {
                    if vertical {
                        VStack(spacing: 6) { rings(n, d, t); plus(d) }
                    } else {
                        HStack(spacing: 6) { plus(d); rings(n, d, t) }
                    }
                }
                .padding(.leading, 12).padding(.bottom, 24)
                Capsule().fill(.white.opacity(0.4)).frame(width: 150, height: 14)
                    .frame(maxWidth: .infinity).padding(.bottom, 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }

    private func plus(_ d: Double) -> some View {
        Circle().fill(.ultraThinMaterial).frame(width: d, height: d)
            .overlay(Image(systemName: "plus").font(.system(size: 11 * d / 30, weight: .medium)))
            .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
    }

    @ViewBuilder private func rings(_ n: Int, _ d: Double, _ t: Double) -> some View {
        ForEach(0..<n, id: \.self) { i in
            let left = 1 - (t + Double(i) * 0.3).truncatingRemainder(dividingBy: 1)
            Circle().fill(.ultraThinMaterial).frame(width: d, height: d)
                .overlay(Circle().stroke(.black.opacity(0.1), lineWidth: 3).padding(3))
                .overlay(Circle().trim(from: 0, to: left)
                    .stroke(colors[i % colors.count], style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(3))
                .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
        }
    }
}

// MARK: - Notes edge

/// The notes bar as it is: a dark glass rail with a thin coloured pill per note, which widen into
/// titled tabs when the pointer rests on it. The first row is the Timer tab.
struct NotesEdgePreview: View {
    let edge: NotesEdge
    let placement: NotesPlacement
    private let rows: [(String, Color)] = [("Timer", .orange), ("Shopping", Color(red: 1, green: 0.8, blue: 0.2)),
                                           ("Ideas", Color(red: 1, green: 0.55, blue: 0.7))]

    var body: some View {
        SettingDemo(caption: "Rest the pointer on the bar and the pills open into your notes.") { t in
            let out = ramp(t, 0.15, 0.4) * (1 - ramp(t, 0.8, 0.95))
            let right = edge == .right
            let align: Alignment = {
                switch placement {
                case .top: return right ? .topTrailing : .topLeading
                case .center: return right ? .trailing : .leading
                case .bottom: return right ? .bottomTrailing : .bottomLeading
                }
            }()
            ZStack(alignment: align) {
                Color.clear
                ZStack(alignment: right ? .trailing : .leading) {
                    rail(right).opacity(1 - out)
                    VStack(alignment: right ? .trailing : .leading, spacing: 3) {
                        ForEach(rows.indices, id: \.self) { i in tab(rows[i], right: right, out: out) }
                    }
                    .padding(.vertical, 4)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func rail(_ right: Bool) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: right ? 5 : 0, bottomLeadingRadius: right ? 5 : 0,
                               bottomTrailingRadius: right ? 0 : 5, topTrailingRadius: right ? 0 : 5, style: .continuous)
            .fill(.black.opacity(0.4)).frame(width: 9, height: 3 * 15 + 2 * 3 + 8)
    }

    private func tab(_ row: (String, Color), right: Bool, out: Double) -> some View {
        let r = 3 + 2 * out
        let shape = UnevenRoundedRectangle(topLeadingRadius: right ? r : 3, bottomLeadingRadius: right ? r : 3,
                                           bottomTrailingRadius: right ? 3 : r, topTrailingRadius: right ? 3 : r,
                                           style: .continuous)
        return Text(row.0).font(.system(size: 7.5, weight: .semibold)).foregroundStyle(.black.opacity(0.75))
            .opacity(out).lineLimit(1)
            .padding(.horizontal, 7)
            .frame(width: 3.5 + 84 * out, height: 15, alignment: right ? .leading : .trailing)
            .background(shape.fill(row.1.opacity(0.95 - 0.3 * out)))
            .clipShape(shape)
            .padding(right ? .trailing : .leading, out < 0.05 ? 2 : 0)
    }
}

// MARK: - Picture tiles

/// A row of picture tiles that replaces a short dropdown: the picture shows the result of each choice.
struct OptionTiles<Value: Hashable, Icon: View>: View {
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    @ViewBuilder let icon: (Value) -> Icon

    var body: some View {
        HStack(spacing: 8) {
            ForEach(values, id: \.self) { value in
                let on = selection == value
                Button { selection = value } label: {
                    VStack(spacing: 5) {
                        icon(value)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .background(Wallpaper())
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(title(value)).font(.system(size: 11.5, weight: on ? .semibold : .regular))
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(on ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(on ? Color.accentColor : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Tile pictures: a small bar or dot standing for the thing being placed.
enum TileArt {
    static func shelf(_ edge: ShelfEdge) -> some View {
        VStack { if edge == .bottom { Spacer() }
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.9)).frame(width: 9, height: 8) }
            }
            .padding(3).frame(maxWidth: .infinity).background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
            if edge == .top { Spacer() } }
            .padding(5)
    }

    static func layout(vertical: Bool) -> some View {
        let dots = ForEach(0..<3, id: \.self) { _ in Circle().fill(.white.opacity(0.9)).frame(width: 10, height: 10) }
        return Group {
            if vertical { VStack(spacing: 3) { dots } } else { HStack(spacing: 3) { dots } }
        }
    }

    static func appearance(_ a: AppAppearance) -> some View {
        let light = Color(white: 0.95), dark = Color(white: 0.18)
        return Group {
            switch a {
            case .system: HStack(spacing: 0) { light; dark }
            case .light: light
            case .dark: dark
            }
        }
    }

    static func note(edge: NotesEdge, placement: NotesPlacement) -> some View {
        let right = edge == .right
        let rail = ZStack {
            Capsule().fill(.black.opacity(0.4)).frame(width: 6, height: 20)
            VStack(spacing: 1.5) {
                Capsule().fill(Color.orange); Capsule().fill(Color(red: 1, green: 0.8, blue: 0.2))
                Capsule().fill(Color(red: 1, green: 0.55, blue: 0.7))
            }
            .frame(width: 3, height: 15)
        }
        let a: Alignment = {
            switch placement {
            case .top: return right ? .topTrailing : .topLeading
            case .center: return right ? .trailing : .leading
            case .bottom: return right ? .bottomTrailing : .bottomLeading
            }
        }()
        return ZStack(alignment: a) { Color.clear; rail.padding(.vertical, 3).padding(right ? .trailing : .leading, 1) }
    }
}

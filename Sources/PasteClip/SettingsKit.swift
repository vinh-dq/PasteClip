import PasteClipCore
import SwiftUI

// The parts Settings pages are made of: a page, a card of rows, a row, and the controls in it.
// A grouped Form drew them in the system's look, unlike every other surface of the app.

/// The size of the Settings window and of what's in it.
enum SettingsMetrics {
    static let window = CGSize(width: 860, height: 640)
    static let sidebar: CGFloat = 206
    static let margin: CGFloat = 27
    /// The width of a page's content, which the guide pictures are drawn for.
    static let content = window.width - sidebar - margin * 2
}

/// A page: its title and what it's about, then its cards, scrolling together.
struct SettingsPageView<Content: View>: View {
    let title: String
    let subtitle: String
    /// A part of it to go to, once.
    @ObservedObject var place: ViewState<SettingsPlace?>
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { page in
            scroll
                .onAppear { go(page) }
                .onChange(of: place.value) { go(page) }
        }
    }

    private func go(_ page: ScrollViewProxy) {
        guard let to = place.value else { return }
        // A page just made has no heights yet.
        DispatchQueue.main.async {
            // A little under the edge of the window.
            page.scrollTo(to, anchor: UnitPoint(x: 0.5, y: 0.08))
            place.value = nil
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(.quiet).padding(.top, 2)
                VStack(alignment: .leading, spacing: 20) { content }.padding(.top, 16)
            }
            .frame(width: SettingsMetrics.content, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.margin)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.never)
        // With "Show scroll bars: Always" its bar sat on a white track down the page.
        .scrollIndicators(.never)
    }
}

/// A part of a page that is opened from elsewhere.
enum SettingsPlace: Hashable { case aboutYou, services }

/// Rows on one card with hairlines between them, a title above and small print below.
struct SettingsGroup<Content: View, Accessory: View>: View {
    var title: String?
    var note: String?
    var footer: String?
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String? = nil, note: String? = nil, footer: String? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.footer = footer
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if title != nil || note != nil {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        if let title { Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader) }
                        Spacer(minLength: 8)
                        accessory
                    }
                    if let note { small(note) }
                }
                .padding(.horizontal, 4)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1).padding(.horizontal, 14)
                        }
                        row
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(colorScheme == .dark ? 0.055 : 0.78)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
            if let footer { small(footer).padding(.horizontal, 4) }
        }
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.quiet)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension SettingsGroup where Accessory == EmptyView {
    init(_ title: String? = nil, note: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, note: note, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

extension View {
    /// The room every row of a card has.
    func settingsRow() -> some View {
        padding(.horizontal, 14).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

/// A row: what it sets on the left, with a line of small print if it needs one, the control on the right.
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let control: Control

    init(_ title: String, _ detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13))
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control
        }
        .settingsRow()
    }
}

struct SettingToggle: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        SettingRow(title, detail) {
            Toggle(title, isOn: $isOn).toggleStyle(FlatSwitch()).labelsHidden()
                .accessibilityHint(detail ?? "")
        }
    }
}

/// A switch, flat, in charcoal when on. macOS darkens the colour its own is given: black on a light page, and on a dark
/// one no different from off.
struct FlatSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var size
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let on = configuration.isOn, height: CGFloat = size == .small ? 18 : 22, width = height * 1.73
            // The row says what it's for.
            Button { configuration.isOn.toggle() } label: {
                Capsule().fill(on ? Color.switched : Color.primary.opacity(0.14))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(on ? 0 : 0.06), lineWidth: 0.5))
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5).padding(2)
                    }
                    .frame(width: width, height: height)
                    .contentShape(Capsule())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: on)
            }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
        }
    }
}

/// A slider, flat, as the switch is and for the same reason: on a dark page macOS drew what is set no lighter than the rest.
struct FlatSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    /// Told before the first change of a drag, and after its last.
    var editing: (Bool) -> Void = { _ in }
    @StateObject private var dragging = ViewState(false)
    private static let knob: CGFloat = 18

    var body: some View {
        GeometryReader { room in
            let way = max(room.size.width - Self.knob, 1), span = range.upperBound - range.lowerBound
            let x = way * min(max((value - range.lowerBound) / span, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(height: 4)
                Capsule().fill(Color.switched).frame(width: x + Self.knob / 2, height: 4)
                Circle().fill(.white).shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .frame(width: Self.knob, height: Self.knob).offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !dragging.value {
                        dragging.value = true
                        editing(true)
                    }
                    value = range.lowerBound + span * min(max((drag.location.x - Self.knob / 2) / way, 0), 1)
                }
                .onEnded { _ in
                    dragging.value = false
                    editing(false)
                })
        }
        .frame(width: 190, height: 22)
        .accessibilityRepresentation { Slider(value: $value, in: range) { Text(label) } }
    }
}

/// A few short choices side by side instead of a menu: all in sight, one click. The picked one is
/// filled with charcoal, like a tab of the shelf.
struct PillPicker<Value: Hashable>: View {
    let label: String
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { value in
                let on = selection == value
                Button { selection = value } label: {
                    Text(title(value)).font(.system(size: 12.5, weight: .medium)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 25)
                        .foregroundStyle(on ? Color.onInk : Color.primary)
                        .slidesWhenPicked(on)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .slidingFill(selection) { CapsuleFill(prominent: true) }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A slider with what it's set to beside it.
struct SettingSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let shown: String

    var body: some View {
        HStack(spacing: 10) {
            Text(shown).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.quiet)
            FlatSlider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), range: range, label: label)
        }
    }
}

/// A quiet capsule button for a row.
struct SettingsButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @StateObject private var hovering = ViewState(false)
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12.5, weight: .medium)).lineLimit(1).fixedSize()
                .foregroundStyle(configuration.role == .destructive ? TimerWidget.alert : Color.primary)
                .padding(.horizontal, 12).frame(height: 27)
                .background(RaisedFill(shape: Capsule(), hovering: isEnabled && (hovering.value || configuration.isPressed)))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering.value = $0 }
        }
    }
}

/// A key as it looks on a keyboard.
struct KeyCap: View {
    let key: String
    var size: CGFloat = 25
    @Environment(\.colorScheme) private var colorScheme

    init(_ key: String, size: CGFloat = 25) {
        self.key = key
        self.size = size
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Text(key).font(.system(size: size * 0.48, weight: .semibold, design: .rounded)).lineLimit(1).fixedSize()
            .padding(.horizontal, size * 0.24)
            .frame(minWidth: size, minHeight: size, maxHeight: size)
            .background(shape.fill(colorScheme == .dark ? Color(white: 0.24) : .white)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.2), radius: 1, y: 1))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

struct KeyCaps: View {
    let keys: [String]
    var size: CGFloat = 25

    var body: some View {
        HStack(spacing: 4) { ForEach(Array(keys.enumerated()), id: \.offset) { KeyCap($1, size: size) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(keys.joined(separator: " "))
    }
}

extension KeyCombo {
    /// Its keys one by one: ⇧, ⌘, 1.
    var caps: [String] { display.dropLast(keyName.count).map(String.init) + [keyName] }
}

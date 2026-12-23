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
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 2)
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
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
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
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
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
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
                .accessibilityHint(detail ?? "")
        }
    }
}

/// A few short choices side by side instead of a menu: all in sight, one click. The picked one is
/// filled with the accent colour, like a tab of the shelf.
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
                        .pickedCapsule(on)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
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
            Text(shown).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(.secondary)
            // Without its step the slider draws no tick marks; the value still lands on one.
            Slider(value: Binding(get: { value }, set: { value = ($0 / step).rounded() * step }), in: range) { Text(label) }
                .labelsHidden().frame(width: 190)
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
                .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering.value && isEnabled ? 0.11 : 0.07)))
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

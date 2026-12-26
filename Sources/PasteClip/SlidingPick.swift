import SwiftUI

private struct PickedBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// One fill for a row of choices, which slides from the one picked before to the one picked now. It's one shape
/// with one place, so when the row itself moves or grows it goes along at once: only another choice makes it slide.
private struct SlidingFill<Value: Equatable, Fill: View>: ViewModifier {
    let value: Value
    @ViewBuilder let fill: Fill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(PickedBounds.self) { anchor in
            GeometryReader { room in
                if let anchor {
                    let place = room[anchor]
                    fill.frame(width: place.width, height: place.height).offset(x: place.minX, y: place.minY)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: value)
                }
            }
        }
    }
}

extension View {
    /// On each choice of a row with `slidingFill`.
    func slidesWhenPicked(_ picked: Bool) -> some View {
        anchorPreference(key: PickedBounds.self, value: .bounds) { picked ? $0 : nil }
    }

    /// On the row: what is behind the picked one. `value` is what is picked.
    func slidingFill(_ value: some Equatable, @ViewBuilder _ fill: () -> some View) -> some View {
        modifier(SlidingFill(value: value, fill: fill))
    }
}

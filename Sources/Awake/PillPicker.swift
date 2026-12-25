// The look is adapted from Burnrate's PillPicker (MIT, © 2026 Tom Weiss).
import SwiftUI

private final class Hover<Value: Hashable>: ObservableObject {
    @Published var value: Value?
}

/// A capsule segmented control with a selection that slides between its segments.
struct PillPicker<Value: Hashable>: View {
    let values: [Value]
    let selection: Value
    let tint: Color
    let title: (Value) -> String
    /// What VoiceOver and the tooltip say.
    let help: (Value) -> String
    let select: (Value) -> Void

    // Not `@State`: it is a macro in recent SDKs, and the Command Line Tools lack its plugin.
    @StateObject private var hover = Hover<Value>()
    @Namespace private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values, id: \.self) { segment($0) }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: selection)
    }

    private func segment(_ value: Value) -> some View {
        let selected = value == selection
        return Button {
            if !selected { select(value) }
        } label: {
            Text(title(value))
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(selected ? Color.white : hover.value == value ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background {
                    if selected {
                        Capsule().fill(tint).matchedGeometryEffect(id: "selection", in: namespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hover.value = value
            } else if hover.value == value {
                hover.value = nil
            }
        }
        .help(help(value))
        .accessibilityLabel(help(value))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

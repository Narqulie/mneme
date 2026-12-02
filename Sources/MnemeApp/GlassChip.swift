import SwiftUI

/// Filter chip in the glass layer: the system glass button, tinted when selected.
/// Use inside a GlassEffectContainer.
struct GlassChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        if selected {
            Button(title, action: action).buttonStyle(.glassProminent)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(title, action: action).buttonStyle(.glass)
        }
    }
}

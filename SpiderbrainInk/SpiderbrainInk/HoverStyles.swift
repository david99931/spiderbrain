import SwiftUI

/// A soft highlight under the pointer, so it's clear what a click will hit.
///
/// Works with a Mac's mouse or trackpad and an iPad's pointer. Does nothing for
/// touch or the Pencil, which have no hover. The whole rounded area is
/// clickable, not just the icon or text inside it.
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = 8
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.primary.opacity(hovering && isEnabled ? 0.09 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
            }
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = 8) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius))
    }
}

/// Toolbar buttons: a generous click area that highlights on hover and dims
/// while pressed. Destructive buttons are red.
struct ToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration)
    }

    private struct StyledButton: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                // Inside the label, so the button itself takes clicks on the
                // padding, not just on the text or icon.
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(configuration.role == .destructive ? Color.red : Color.accentColor)
                .hoverHighlight()
                .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.4)
        }
    }
}

import SwiftUI

extension View {
    /// System glass behind a control; a plain material on systems that predate it.
    @ViewBuilder
    func deskGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    /// See-through glass for a large surface like the dock: the desk shows through it.
    @ViewBuilder
    func deskClearGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.clear, in: shape)
        } else {
            background(.ultraThinMaterial.opacity(0.6), in: shape)
        }
    }

    /// Popovers are glass by default where the system has it.
    @ViewBuilder
    func panelBackground() -> some View {
        if #available(iOS 26, *) {
            self
        } else if #available(iOS 16.4, *) {
            presentationBackground(.thickMaterial)
        } else {
            // The system's own opaque popover.
            self
        }
    }
}

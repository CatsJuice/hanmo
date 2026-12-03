import SwiftUI

extension View {
    /// System glass behind a control; a plain material on systems that predate it.
    @ViewBuilder
    func deskGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        if Perf.noGlass {
            background(Color(white: 0.5, opacity: 0.35), in: shape)
        } else if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    /// The dock's surface: almost opaque, so a zoomed sheet passing under it does not show
    /// through, with the glass left at its rim.
    @ViewBuilder
    func deskClearGlass<S: Shape>(in shape: S) -> some View {
        let fill = background(Color(.systemBackground).opacity(0.94), in: shape)
        if Perf.noGlass {
            fill
        } else if #available(iOS 26, *) {
            fill.glassEffect(.regular, in: shape)
        } else {
            fill.background(.ultraThinMaterial, in: shape)
        }
    }

    /// Popovers are glass by default where the system has it.
    func panelBackground(scrolls: Bool = false) -> some View {
        panelMaterial().phonePanel(scrolls: scrolls)
    }

    @ViewBuilder
    private func panelMaterial() -> some View {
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

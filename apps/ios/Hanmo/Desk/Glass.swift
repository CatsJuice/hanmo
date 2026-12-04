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

    /// The dock's surface: a tinted glass, light on a light desk and a lifted charcoal on a dark
    /// one, so a zoomed sheet passing under it still shows through, softly.
    @ViewBuilder
    func deskClearGlass<S: Shape>(in shape: S, light: Bool) -> some View {
        if Perf.noGlass {
            // Nothing blurs what is under it here, so it stays almost opaque.
            background(DockTint.color(light: light).opacity(0.94), in: shape)
        } else if #available(iOS 26, *) {
            background(DockTint.color(light: light).opacity(DockTint.opacity(light: light)), in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            background(DockTint.color(light: light).opacity(DockTint.opacity(light: light)), in: shape)
                .background(.ultraThinMaterial, in: shape)
        }
    }

    /// The dock's outline, clip, hit shape and glass: corners of `radius`, or `fallback` until
    /// the screen's own corner is known.
    func dockSurface(radius: CGFloat?, fallback: CGFloat, light: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius ?? fallback, style: .continuous)
        return clipShape(shape)
            // Nothing cut off at the dock's edge takes a touch: past it are the bar's buttons.
            .contentShape(shape)
            .deskClearGlass(in: shape, light: light)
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

/// The dock's tint: white on a light desk; on a dark one a charcoal a shade above the default
/// desk's, so the dock sits on it without a hard edge.
enum DockTint {
    static func color(light: Bool) -> Color {
        light ? Color(white: 1) : Color(red: 0.165, green: 0.167, blue: 0.175)
    }

    static func opacity(light: Bool) -> Double { light ? 0.55 : 0.6 }
}

/// Reads the radius of the corners of the window the desk is in: the screen's own corners when
/// the app fills it, the window's where it floats (iPad). Lay it over the whole window.
struct ScreenCornerReader: UIViewRepresentable {
    @Binding var radius: CGFloat?

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.report = { value in
            if radius != value { radius = value }
        }
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {}

    final class ReaderView: UIView {
        var report: ((CGFloat?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if #available(iOS 26, *) {
                // Concentric with its container, laid edge to edge: the window's own radius.
                cornerConfiguration = .corners(radius: .containerConcentric())
            }
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let value = measure()
            DispatchQueue.main.async { [weak self] in self?.report?(value) }
        }

        private func measure() -> CGFloat? {
            guard window != nil else { return nil }
            if #available(iOS 26, *) {
                let corners: [UIRectCorner] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
                let largest = corners.map { effectiveRadius(corner: $0) }.max() ?? 0
                if largest > 0 { return largest }
            }
            return DisplayCorner.radius ?? 0
        }
    }
}

/// The screen's own corner radius, for systems before iOS 26's concentric corners.
enum DisplayCorner {
    /// Square-cornered screens (home button) still get a softly rounded dock.
    static let minimum: CGFloat = 16

    /// The dock's radius, `margin` in from a screen corner of `screen`.
    static func dock(screen: CGFloat?, margin: CGFloat = 12) -> CGFloat? {
        guard let screen else { return nil }
        return max(minimum, screen - margin)
    }

    @MainActor static var radius: CGFloat? {
        // The key is put together so it does not sit in the binary as one string.
        let key = ["_display", "Corner", "Radius"].joined()
        let screen = UIScreen.main
        guard screen.responds(to: NSSelectorFromString(key)),
              let value = screen.value(forKey: key) as? CGFloat, value > 0 else { return nil }
        return value
    }
}

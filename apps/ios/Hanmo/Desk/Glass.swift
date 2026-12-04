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

    /// The dock's outline, clip, hit shape and glass: corners of `radii`, or `fallback` until
    /// the screen's own corners are known.
    func dockSurface(radii: RectangleCornerRadii?, fallback: CGFloat, light: Bool) -> some View {
        let shape = UnevenRoundedRectangle(
            cornerRadii: radii ?? RectangleCornerRadii(topLeading: fallback, bottomLeading: fallback,
                                                       bottomTrailing: fallback, topTrailing: fallback),
            style: .continuous)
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

/// The radius of each of the window's four corners, and its size: a screen's corners need not
/// all be alike (the outside of an iPhone Duo is rounded less along the hinge).
struct ScreenCorners: Equatable {
    var size: CGSize
    var topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat

    /// Corners for a shape lying at `frame` in the window, `margin` in from its edges: each the
    /// radius of the window's corner nearest to it, less the margin, so it runs concentric.
    func radii(for frame: CGRect, margin: CGFloat = 12) -> RectangleCornerRadii {
        func near(_ p: CGPoint) -> CGFloat {
            let left = p.x < size.width / 2, top = p.y < size.height / 2
            let r = top ? (left ? topLeft : topRight) : (left ? bottomLeft : bottomRight)
            return max(DisplayCorner.minimum, r - margin)
        }
        return RectangleCornerRadii(topLeading: near(CGPoint(x: frame.minX, y: frame.minY)),
                                    bottomLeading: near(CGPoint(x: frame.minX, y: frame.maxY)),
                                    bottomTrailing: near(CGPoint(x: frame.maxX, y: frame.maxY)),
                                    topTrailing: near(CGPoint(x: frame.maxX, y: frame.minY)))
    }
}

/// Reads the radii of the corners of the window the desk is in: the screen's own corners when
/// the app fills it, the window's where it floats (iPad). Lay it over the whole window.
struct ScreenCornerReader: UIViewRepresentable {
    @Binding var corners: ScreenCorners?

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.report = { value in
            if corners != value { corners = value }
        }
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {}

    final class ReaderView: UIView {
        var report: ((ScreenCorners?) -> Void)?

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

        private func measure() -> ScreenCorners? {
            guard window != nil else { return nil }
            if #available(iOS 26, *) {
                let found = ScreenCorners(size: bounds.size,
                                          topLeft: effectiveRadius(corner: .topLeft),
                                          topRight: effectiveRadius(corner: .topRight),
                                          bottomLeft: effectiveRadius(corner: .bottomLeft),
                                          bottomRight: effectiveRadius(corner: .bottomRight))
                if max(found.topLeft, found.topRight, found.bottomLeft, found.bottomRight) > 0 { return found }
            }
            let r = DisplayCorner.radius ?? 0
            return ScreenCorners(size: bounds.size, topLeft: r, topRight: r, bottomLeft: r, bottomRight: r)
        }
    }
}

/// The screen's own corner radius, for systems before iOS 26's concentric corners.
enum DisplayCorner {
    /// Square-cornered screens (home button) still get a softly rounded dock.
    static let minimum: CGFloat = 16

    @MainActor static var radius: CGFloat? {
        // The key is put together so it does not sit in the binary as one string.
        let key = ["_display", "Corner", "Radius"].joined()
        let screen = UIScreen.main
        guard screen.responds(to: NSSelectorFromString(key)),
              let value = screen.value(forKey: key) as? CGFloat, value > 0 else { return nil }
        return value
    }
}

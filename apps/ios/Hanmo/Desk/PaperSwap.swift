import SwiftUI

/// A sheet being changed for a new one: the old sheet is crumpled and thrown into a waste-paper
/// basket that pops up from the bottom left, while the new one unrolls onto the desk.
/// apps/web/src/desk/paperSwap.ts plays the same scene in the browser.
struct PaperSwap: Identifiable {
    let id = UUID()
    /// Pictures of the old and the new sheet, and where each lies, in global coordinates.
    /// The new sheet is laid a moment after the old one's picture covers it, so these come late.
    let old: UIImage
    var fresh: UIImage?
    let from: CGRect
    var to: CGRect
    /// The top of the dock along the bottom, in portrait, in global coordinates: the basket
    /// stands on it and slides in from the side instead of rising from the bottom edge.
    var floor: CGFloat?
    /// The right edge of a dock running down the left side, in global coordinates: the basket
    /// rises beside it rather than behind it.
    var wall: CGFloat?
    let start = Date()
    let seed = Float.random(in: 0..<10)
}

/// When each part of the scene plays, in seconds from the confirmation.
enum SwapTiming {
    static let crumple = 0.0...0.7
    static let rise = 0.05
    static let toss = 0.7...1.3
    static let unroll = 0.6...1.75
    static let drop = 1.6...2.05
    /// The live sheet takes over from the picture of the new one.
    static let reveal = 1.75
    static let total = 2.1

    static func progress(_ t: Double, _ r: ClosedRange<Double>) -> Double {
        min(1, max(0, (t - r.lowerBound) / (r.upperBound - r.lowerBound)))
    }
}

struct PaperSwapOverlay: View {
    let swap: PaperSwap

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            TimelineView(.animation) { context in
                scene(t: context.date.timeIntervalSince(swap.start), size: geo.size,
                      from: swap.from.offsetBy(dx: -origin.x, dy: -origin.y),
                      to: swap.to.offsetBy(dx: -origin.x, dy: -origin.y),
                      floor: swap.floor.map { $0 - origin.y },
                      wall: swap.wall.map { $0 - origin.x })
            }
        }
        .ignoresSafeArea()
        // Nothing gets written while the sheets change.
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private func scene(t: Double, size: CGSize, from: CGRect, to: CGRect, floor: CGFloat?, wall: CGFloat?) -> some View {
        let basket = BasketPose(t: t, screen: size, floor: floor, wall: wall)
        return ZStack(alignment: .topLeading) {
            Color.clear
            unroll(t: t, to: to)
            basket.place(WasteBasket(part: .back))
            ball(t: t, from: from, screen: size, basket: basket)
            basket.place(WasteBasket(part: .front))
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: The new sheet

    @ViewBuilder
    private func unroll(t: Double, to: CGRect) -> some View {
        let p = SwapTiming.progress(t, SwapTiming.unroll)
        let eased = 1 - pow(1 - p, 3)
        let r0 = min(44, max(14, to.height * 0.07))
        let pad = r0 + 4
        let fadeIn = min(1, max(0, (t - SwapTiming.unroll.lowerBound) / 0.1))
        let fadeOut = 1 - SwapTiming.progress(t, SwapTiming.reveal...SwapTiming.reveal + 0.15)
        if let fresh = swap.fresh, t >= SwapTiming.unroll.lowerBound, fadeOut > 0 {
            unrolling(fresh, to: to, pad: pad, eased: eased, r0: r0)
                .shadow(color: .black.opacity(0.28), radius: 7, y: 4)
                .opacity(min(fadeIn, fadeOut))
                .position(x: to.midX, y: to.midY)
        }
    }

    /// The new sheet `eased` of the way unrolled, in a view `pad` taller than it above and below.
    @ViewBuilder
    private func unrolling(_ fresh: UIImage, to: CGRect, pad: CGFloat, eased: Double, r0: CGFloat) -> some View {
        let sheet = Image(uiImage: fresh).resizable().frame(width: to.width, height: to.height)
        if #available(iOS 17, *), Compat.shaderEffects {
            sheet
                .padding(.vertical, pad)
                .layerEffect(ShaderLibrary.paperUnroll(.float2(to.width, to.height), .float(pad), .float(eased), .float(r0)),
                             maxSampleOffset: CGSize(width: 0, height: to.height + 2 * pad))
        } else {
            // Without a shader to wind the paper round the roll: the sheet is uncovered from the
            // top, and a shaded band stands for the roll at its edge, thinning as it gives out.
            let down = to.height * eased
            let rest = to.height - down
            let r = rest > 0.5 ? max(2.5, r0 * (rest / max(to.height, 1)).squareRoot()) : 0
            let top = max(0, down - r)
            let shown = min(to.height, down + r)
            sheet
                .overlay(alignment: .top) {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.3), location: 0), .init(color: .white.opacity(0.12), location: 0.3),
                        .init(color: .black.opacity(0.1), location: 0.6), .init(color: .black.opacity(0.42), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                        .frame(height: max(0, shown - top))
                        .offset(y: top)
                        .opacity(r > 0 ? 1 : 0)
                }
                .mask(alignment: .top) { Rectangle().frame(height: shown) }
                .padding(.vertical, pad)
        }
    }

    /// The old sheet crumpled `c` (0 flat … 1 a ball) of the way, about its centre.
    @ViewBuilder
    private func crumpling(_ old: UIImage, from: CGRect, c: Double) -> some View {
        let sheet = Image(uiImage: old).resizable().frame(width: from.width, height: from.height)
        if #available(iOS 17, *), Compat.shaderEffects {
            sheet.layerEffect(ShaderLibrary.paperCrumple(.float2(from.width, from.height), .float(c), .float(swap.seed)),
                              maxSampleOffset: from.size)
        } else {
            // Without a shader to crease it: the sheet draws in to a rounded lump the size of
            // the ball, lit from the top left.
            let e = c * c * (3 - 2 * c)
            let m = min(from.width, from.height)
            let ball = m * 0.84
            sheet
                .overlay(RadialGradient(colors: [.white.opacity(0.1 * e), .black.opacity(0.45 * e)],
                                        center: UnitPoint(x: 0.34, y: 0.3), startRadius: 0, endRadius: max(from.width, from.height) * 0.75))
                .clipShape(RoundedRectangle(cornerRadius: e * m / 2, style: .continuous))
                .scaleEffect(x: 1 + (ball / max(from.width, 1) - 1) * e, y: 1 + (ball / max(from.height, 1) - 1) * e)
        }
    }

    // MARK: The old sheet

    @ViewBuilder
    private func ball(t: Double, from: CGRect, screen: CGSize, basket: BasketPose) -> some View {
        if t < SwapTiming.toss.upperBound {
            let c = SwapTiming.progress(t, SwapTiming.crumple)
            let u = SwapTiming.progress(t, SwapTiming.toss)
            // A thrown ball: a parabola, from the middle of the sheet over into the basket's mouth.
            let p0 = CGPoint(x: from.midX, y: from.midY)
            let p1 = CGPoint(x: basket.mouth.x, y: basket.mouth.y + basket.size.height * 0.3)
            let control = CGPoint(x: (p0.x + p1.x) / 2, y: max(40, min(p0.y, p1.y) - screen.height * 0.3))
            let a = (1 - u) * (1 - u), b = 2 * u * (1 - u), d = u * u
            let pos = CGPoint(x: a * p0.x + b * control.x + d * p1.x, y: a * p0.y + b * control.y + d * p1.y)
            let ballRadius = min(from.width, from.height) / 2 * 0.42
            let endScale = basket.size.width * 0.2 / max(ballRadius, 1)
            let scale = 1 + (endScale - 1) * (1 - pow(1 - u, 2))
            crumpling(swap.old, from: from, c: c)
                .shadow(color: .black.opacity(0.22 + 0.1 * c), radius: 6, y: 4)
                .scaleEffect(scale)
                .rotationEffect(.degrees(c * 20 + u * 540))
                .position(pos)
        }
    }
}

/// Where the basket is at a moment: springing up from the bottom edge (or sliding in from the
/// left onto the dock, in portrait), flinching as the ball lands, then leaving the way it came.
private struct BasketPose {
    let size: CGSize
    /// Resting frame, and the middle of the mouth there.
    let frame: CGRect
    var mouth: CGPoint { CGPoint(x: frame.midX, y: frame.minY + WasteBasket.rimY(size)) }
    var lift: CGFloat = 0
    var slide: CGFloat = 0
    var squash: CGFloat = 0
    var tilt: Double = 0

    init(t: Double, screen: CGSize, floor: CGFloat?, wall: CGFloat?) {
        let k: CGFloat = min(screen.width, screen.height) < 600 ? 0.8 : 1
        size = CGSize(width: 120 * k, height: 128 * k)
        let bottom = floor.map { $0 - 8 } ?? screen.height - 24
        frame = CGRect(x: (wall ?? 0) + 28, y: bottom - size.height, width: size.width, height: size.height)

        let r = t - SwapTiming.rise
        let spring = r <= 0 ? 0 : 1 - exp(-7 * r) * cos(11 * r)
        let fall = SwapTiming.progress(t, SwapTiming.drop)
        let landed = t - SwapTiming.toss.upperBound
        if landed > 0, landed < 0.3 {
            squash = sin(landed / 0.3 * .pi) * exp(-landed * 4)
            tilt = 4 * sin(landed * 25) * exp(-landed * 8)
        }
        if floor != nil {
            // In from off the left edge, leaning back as it brakes; out the same way.
            let away = frame.maxX + 40
            slide = -(1 - spring) * away - fall * fall * away
            tilt += 8 * (1 - spring) - 8 * fall
        } else {
            lift = (1 - spring) * (size.height + 60) + fall * fall * (size.height + 120)
            tilt -= 10 * fall
        }
    }

    func place(_ part: WasteBasket) -> some View {
        part
            .frame(width: size.width, height: size.height)
            .scaleEffect(x: 1 + 0.07 * squash, y: 1 - 0.1 * squash, anchor: .bottom)
            .rotationEffect(.degrees(tilt), anchor: .bottom)
            .position(x: frame.midX + slide, y: frame.midY + lift)
    }
}

/// A woven bamboo waste-paper basket, in two layers so a ball can drop in between: the inside
/// and the back of the rim behind, the body and the front of the rim in front.
struct WasteBasket: View {
    enum Part { case back, front }
    let part: Part

    static func rimY(_ size: CGSize) -> CGFloat { size.height * 0.13 }

    var body: some View {
        Canvas { ctx, size in
            let g = Geometry(size: size)
            switch part {
            case .back: drawBack(&ctx, g)
            case .front: drawFront(&ctx, g)
            }
        }
    }

    private struct Geometry {
        let cx, rx, ry, rimY, brx, bry, bottomY: CGFloat
        init(size: CGSize) {
            cx = size.width / 2
            rx = size.width / 2 - 4
            ry = size.height * 0.11
            rimY = WasteBasket.rimY(size)
            brx = size.width * 0.36
            bry = size.height * 0.06
            bottomY = size.height - bry - 2
        }

        /// A point on the ellipse at height `f` (0 rim … 1 bottom), angle `a` (0 right, π/2 front).
        func point(_ f: CGFloat, _ a: CGFloat) -> CGPoint {
            let x = rx + (brx - rx) * f, y = ry + (bry - ry) * f
            return CGPoint(x: cx + x * cos(a), y: rimY + (bottomY - rimY) * f + y * sin(a))
        }

        /// The front half of the ring at height `f`, left to right.
        func frontArc(_ f: CGFloat, into path: inout Path, start: Bool) {
            for k in 0...32 {
                let p = point(f, .pi - .pi * CGFloat(k) / 32)
                if k == 0, start { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
    }

    private static let bamboo = Color(red: 0.80, green: 0.64, blue: 0.40)
    private static let shadowed = Color(red: 0.47, green: 0.33, blue: 0.18)
    private static let bright = Color(red: 0.94, green: 0.81, blue: 0.57)
    private static let rim = Color(red: 0.42, green: 0.27, blue: 0.14)

    private func drawBack(_ ctx: inout GraphicsContext, _ g: Geometry) {
        // The shadow it casts on the desk.
        let shadow = Path(ellipseIn: CGRect(x: g.cx - g.brx * 1.25, y: g.bottomY - g.bry * 0.6, width: g.brx * 2.5, height: g.bry * 2.6))
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 6))
            layer.fill(shadow, with: .color(.black.opacity(0.35)))
        }
        let mouth = Path(ellipseIn: CGRect(x: g.cx - g.rx, y: g.rimY - g.ry, width: g.rx * 2, height: g.ry * 2))
        ctx.fill(mouth, with: .linearGradient(Gradient(colors: [Color(red: 0.14, green: 0.09, blue: 0.05), Color(red: 0.33, green: 0.22, blue: 0.12)]),
                                              startPoint: CGPoint(x: g.cx, y: g.rimY - g.ry), endPoint: CGPoint(x: g.cx, y: g.rimY + g.ry)))
        var back = Path()
        for k in 0...32 {
            let p = g.point(0, .pi + .pi * CGFloat(k) / 32)
            if k == 0 { back.move(to: p) } else { back.addLine(to: p) }
        }
        ctx.stroke(back, with: .color(Self.rim), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        ctx.stroke(back, with: .color(Self.bright.opacity(0.35)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }

    private func drawFront(_ ctx: inout GraphicsContext, _ g: Geometry) {
        var body = Path()
        g.frontArc(1, into: &body, start: true)
        // Up the right side, then back along the front of the rim.
        for k in 0...32 {
            body.addLine(to: g.point(0, .pi * CGFloat(k) / 32))
        }
        body.closeSubpath()
        let left = g.cx - g.rx, right = g.cx + g.rx
        ctx.fill(body, with: .linearGradient(Gradient(stops: [
            .init(color: Self.shadowed, location: 0), .init(color: Self.bamboo, location: 0.18),
            .init(color: Self.bright, location: 0.38), .init(color: Self.bamboo, location: 0.65),
            .init(color: Self.shadowed, location: 1),
        ]), startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: right, y: 0)))

        var woven = ctx
        woven.clip(to: body)
        // Upright slats, fading towards the sides where they turn away.
        for k in 1..<16 {
            let a = CGFloat.pi * CGFloat(k) / 16
            var slat = Path()
            slat.move(to: g.point(0, a))
            slat.addLine(to: g.point(1, a))
            woven.stroke(slat, with: .color(Self.shadowed.opacity(0.35 * sin(a))), lineWidth: 1.2)
        }
        // Bands woven across, each with a lit upper edge.
        for f in stride(from: CGFloat(0.2), through: 0.92, by: 0.18) {
            var band = Path()
            g.frontArc(f, into: &band, start: true)
            woven.stroke(band, with: .color(Self.shadowed.opacity(0.45)), style: StrokeStyle(lineWidth: 5, dash: [7, 3]))
            woven.stroke(band.offsetBy(dx: 0, dy: -2.2), with: .color(Self.bright.opacity(0.4)), lineWidth: 1)
        }

        var lip = Path()
        g.frontArc(0, into: &lip, start: true)
        ctx.stroke(lip, with: .color(Self.rim), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        ctx.stroke(lip.offsetBy(dx: 0, dy: -1.5), with: .color(Self.bright.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }
}

import SwiftUI

// MARK: - Surfaces

/// The desk top, in whichever material is chosen (or a given one, for swatches).
struct WoodSurface: View {
    @CurrentDesk private var current
    @Environment(\.displayScale) private var displayScale
    var material: DeskMaterial?

    var body: some View {
        let m = material ?? current
        GeometryReader { geo in
            if #available(iOS 17, *), Compat.shaderEffects {
                Rectangle()
                    .fill(m.dark.color)
                    .colorEffect(ShaderLibrary.deskSurface(.float2(geo.size), .float(m.kind), .color(m.dark.color), .color(m.light.color),
                                                           .float4(m.plank, m.rings, m.sheen, m.knots)))
            } else if let picture = SurfacePicture.desk(m, size: geo.size, scale: displayScale) {
                Image(uiImage: picture).resizable()
            } else {
                Rectangle().fill(m.light.color)
            }
        }
    }
}

/// 毛毡
struct FeltMat: View {
    @AppStorage("feltColor") private var feltID = "slate"
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            wool(size: geo.size)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.black.opacity(0.25), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 9, x: 3, y: 6)
        }
    }

    @ViewBuilder
    private func wool(size: CGSize) -> some View {
        let felt = FeltColor.find(feltID).rgb
        let shape = RoundedRectangle(cornerRadius: 5)
        if #available(iOS 17, *), Compat.shaderEffects {
            shape
                .fill(felt.color)
                // The colour goes in as an argument: a shader whose arguments have not changed
                // is not run again, so changing only the fill would leave the old felt showing.
                .colorEffect(ShaderLibrary.feltWool(.float2(size), .color(felt.color)))
        } else if let picture = SurfacePicture.felt(felt, size: size, scale: displayScale) {
            Image(uiImage: picture).resizable().clipShape(shape)
        } else {
            shape.fill(felt.color)
        }
    }
}

struct DeskLabel: View {
    @CurrentDesk private var desk
    let text: LocalizedStringKey
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .serif))
            .tracking(2)
            .foregroundStyle(desk.textColor.opacity(desk.isLight ? 0.7 : 0.62))
            .shadow(color: desk.textShadow, radius: 1, y: 1)
    }
}

// MARK: - Brushes

private func hash01(_ i: Int, _ salt: Int) -> CGFloat {
    var x = UInt64(truncatingIfNeeded: i &* 374_761_393 &+ salt &* 668_265_263)
    x = (x ^ (x >> 13)) &* 1_274_126_177
    x ^= x >> 16
    return CGFloat(x % 10_000) / 10_000
}

private extension RGB {
    func shaded(_ k: Double) -> Color {
        Color(red: min(1, r * k), green: min(1, g * k), blue: min(1, b * k))
    }
}

/// The head of a brush lying on its side, tip to the left; the handle runs off the right edge.
struct BrushHead: View {
    let kind: BrushKind
    /// Ink on the tuft: colour and how much the brush is carrying (0…1).
    var ink: Color = .black
    var load: Double = 0
    var scale: CGFloat = 1

    /// Drawn size of the tuft and ferrule, in points.
    static func metrics(_ kind: BrushKind, scale: CGFloat = 1) -> (length: CGFloat, diameter: CGFloat, ferrule: CGFloat) {
        let diameterCM = 0.35 + 0.45 * pow(kind.widthCM, 0.9)
        let d = (9 + 11 * diameterCM) * scale
        return ((30 + 11 * kind.tuftCM) * scale, d, kind.widthCM > 3 ? d * 0.9 : max(7, d * 0.5))
    }

    var body: some View {
        Canvas { ctx, size in
            let m = Self.metrics(kind, scale: scale)
            let L = m.length, R = m.diameter / 2
            let cy = size.height / 2
            let x0: CGFloat = 1.5, x1 = x0 + L
            let cup = kind.widthCM > 3
            let hr = cup ? R * 0.52 : max(4.2, R * 0.86)
            let xh = x1 + m.ferrule
            func pt(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: x0 + fx * L, y: cy + fy * R) }

            // Tuft: a full belly drawn out to a point.
            var tuft = Path()
            tuft.move(to: pt(0, 0))
            tuft.addCurve(to: pt(0.66, -1.04), control1: pt(0.2, -0.1), control2: pt(0.42, -0.98))
            tuft.addQuadCurve(to: pt(1, -0.84), control: pt(0.9, -1.06))
            tuft.addLine(to: pt(1, 0.84))
            tuft.addQuadCurve(to: pt(0.66, 1.04), control: pt(0.9, 1.06))
            tuft.addCurve(to: pt(0, 0), control1: pt(0.42, 0.98), control2: pt(0.2, 0.1))

            ctx.drawLayer { g in
                g.clip(to: tuft)
                g.fill(tuft, with: .linearGradient(
                    Gradient(colors: [kind.hair.shaded(1.06), kind.hair.color, kind.hair.shaded(0.74)]),
                    startPoint: CGPoint(x: 0, y: cy - R), endPoint: CGPoint(x: 0, y: cy + R)))
                // Individual hairs, gathered towards the tip.
                let strands = max(18, Int(R * 3.2))
                for i in 0..<strands {
                    let v = (CGFloat(i) + 0.5) / CGFloat(strands) * 2 - 1
                    let j = hash01(i, 1)
                    var hair = Path()
                    hair.move(to: pt(1, v * 0.84))
                    hair.addQuadCurve(to: pt(0.02 + 0.05 * j, v * 0.05), control: pt(0.5 + 0.1 * j, v * 1.14))
                    g.stroke(hair, with: .color(j > 0.5 ? kind.hair.shaded(0.62).opacity(0.5) : kind.hair.shaded(1.25).opacity(0.45)),
                             lineWidth: 0.45 + 0.35 * hash01(i, 2))
                }
                if load > 0.02 {
                    // Ink soaks up from the tip, further along some hairs than others.
                    let reach = min(1.0, 0.22 + 0.78 * load)
                    g.fill(Path(CGRect(x: x0 - 2, y: cy - R * 1.2, width: (reach + 0.22) * L + 2, height: R * 2.4)), with: .linearGradient(
                        Gradient(stops: [.init(color: ink, location: 0),
                                         .init(color: ink.opacity(0.94), location: reach / (reach + 0.22)),
                                         .init(color: ink.opacity(0), location: 1)]),
                        startPoint: CGPoint(x: x0, y: cy), endPoint: CGPoint(x: x0 + (reach + 0.22) * L, y: cy)))
                    for i in 0..<strands where i % 2 == 0 {
                        let v = (CGFloat(i) + 0.5) / CGFloat(strands) * 2 - 1
                        let far = min(1, reach + 0.05 + 0.2 * hash01(i, 3))
                        var wick = Path()
                        wick.move(to: pt(0.02, v * 0.05))
                        wick.addQuadCurve(to: pt(far, v * (0.84 + 0.2 * (1 - far))), control: pt(far * 0.55, v * 1.1 * far))
                        g.stroke(wick, with: .color(ink.opacity(0.55)), lineWidth: 0.8)
                    }
                    // Wet hair shines.
                    var shine = Path()
                    shine.move(to: pt(0.12, -0.2))
                    shine.addQuadCurve(to: pt(min(reach, 0.8), -0.62), control: pt(0.4, -0.72))
                    g.drawLayer { h in
                        h.addFilter(.blur(radius: 0.7))
                        h.stroke(shine, with: .color(.white.opacity(0.22 + 0.25 * load)), style: StrokeStyle(lineWidth: max(0.8, R * 0.12), lineCap: .round))
                    }
                } else {
                    // A washed brush never quite loses the grey at its tip.
                    g.fill(tuft, with: .linearGradient(Gradient(colors: [.black.opacity(0.24), .clear]),
                                                       startPoint: pt(0, 0), endPoint: pt(0.32, 0)))
                }
                // Roundness.
                g.fill(tuft, with: .linearGradient(
                    Gradient(stops: [.init(color: .white.opacity(0.2), location: 0), .init(color: .clear, location: 0.42),
                                     .init(color: .black.opacity(0.34), location: 1)]),
                    startPoint: CGPoint(x: 0, y: cy - R), endPoint: CGPoint(x: 0, y: cy + R)))
            }

            // Handle: lacquered bamboo.
            let handle = CGRect(x: xh - 1, y: cy - hr, width: size.width - xh + 6, height: hr * 2)
            ctx.fill(Path(handle), with: .linearGradient(
                Gradient(stops: [.init(color: kind.handle.shaded(0.95), location: 0),
                                 .init(color: kind.handle.shaded(1.3), location: 0.24),
                                 .init(color: kind.handle.color, location: 0.52),
                                 .init(color: kind.handle.shaded(0.5), location: 1)]),
                startPoint: CGPoint(x: 0, y: handle.minY), endPoint: CGPoint(x: 0, y: handle.maxY)))
            for i in 0..<6 {
                let y = handle.minY + (0.12 + 0.76 * hash01(i, 7)) * handle.height
                var fibre = Path()
                fibre.move(to: CGPoint(x: handle.minX, y: y))
                fibre.addLine(to: CGPoint(x: handle.maxX, y: y + (hash01(i, 8) - 0.5) * 0.8))
                ctx.stroke(fibre, with: .color((i % 2 == 0 ? Color.black : Color.white).opacity(0.1)), lineWidth: 0.5)
            }
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: 0.5))
                var spec = Path()
                spec.move(to: CGPoint(x: handle.minX, y: cy - hr * 0.5))
                spec.addLine(to: CGPoint(x: handle.maxX, y: cy - hr * 0.5))
                g.stroke(spec, with: .color(.white.opacity(0.3)), lineWidth: max(0.8, hr * 0.16))
            }
            // A node of the bamboo.
            let nodeX = xh + 34 * scale
            ctx.fill(Path(CGRect(x: nodeX, y: handle.minY, width: 1, height: handle.height)), with: .color(.black.opacity(0.3)))
            ctx.fill(Path(CGRect(x: nodeX + 1, y: handle.minY, width: 1.2, height: handle.height)), with: .color(.white.opacity(0.16)))
            // The maker's inscription, cut along the handle and filled with colour.
            let lightHandle = kind.handle.r + kind.handle.g + kind.handle.b > 1.2
            let incised = lightHandle ? Color(red: 0.1, green: 0.27, blue: 0.2) : Color(red: 0.88, green: 0.73, blue: 0.4)
            let glyphs = Array("翰墨" + kind.name)
            let step = max(8, hr * 1.5)
            for (i, glyph) in glyphs.enumerated() {
                var g = ctx
                g.translateBy(x: xh + 46 * scale + CGFloat(glyphs.count - 1 - i) * step, y: cy)
                g.rotate(by: .degrees(90))
                g.draw(Text(String(glyph)).font(.system(size: max(6.5, hr * 1.15), weight: .semibold, design: .serif))
                    .foregroundColor(incised.opacity(0.85)), at: .zero)
            }

            // Ferrule: dark horn, a cup on the big brush, bound with brass.
            let horn = Gradient(stops: [.init(color: Color(red: 0.2, green: 0.15, blue: 0.12), location: 0),
                                        .init(color: Color(red: 0.42, green: 0.34, blue: 0.28), location: 0.26),
                                        .init(color: Color(red: 0.13, green: 0.09, blue: 0.07), location: 0.6),
                                        .init(color: Color(red: 0.04, green: 0.03, blue: 0.03), location: 1)])
            let fr = cup ? R * 0.9 : hr * 1.08
            var ferrule = Path()
            if cup {
                ferrule.move(to: CGPoint(x: x1 - 0.5, y: cy - fr))
                ferrule.addCurve(to: CGPoint(x: xh, y: cy - hr * 1.12), control1: CGPoint(x: x1 + m.ferrule * 0.75, y: cy - fr),
                                 control2: CGPoint(x: xh - m.ferrule * 0.3, y: cy - hr * 1.12))
                ferrule.addLine(to: CGPoint(x: xh, y: cy + hr * 1.12))
                ferrule.addCurve(to: CGPoint(x: x1 - 0.5, y: cy + fr), control1: CGPoint(x: xh - m.ferrule * 0.3, y: cy + hr * 1.12),
                                 control2: CGPoint(x: x1 + m.ferrule * 0.75, y: cy + fr))
                ferrule.closeSubpath()
            } else {
                ferrule.addRoundedRect(in: CGRect(x: x1 - 0.5, y: cy - fr, width: m.ferrule + 0.5, height: fr * 2), cornerSize: CGSize(width: 1, height: 1))
            }
            ctx.fill(ferrule, with: .linearGradient(horn, startPoint: CGPoint(x: 0, y: cy - fr), endPoint: CGPoint(x: 0, y: cy + fr)))
            let brass = Gradient(colors: [Color(red: 0.62, green: 0.48, blue: 0.22), Color(red: 0.98, green: 0.88, blue: 0.58),
                                          Color(red: 0.7, green: 0.54, blue: 0.24), Color(red: 0.3, green: 0.22, blue: 0.1)])
            for (x, half) in [(x1 - 0.3, fr), (xh - 1.6, cup ? hr * 1.14 : fr)] {
                ctx.fill(Path(roundedRect: CGRect(x: x, y: cy - half - 0.4, width: 1.9, height: half * 2 + 0.8), cornerRadius: 0.8),
                         with: .linearGradient(brass, startPoint: CGPoint(x: 0, y: cy - half), endPoint: CGPoint(x: 0, y: cy + half)))
            }
        }
    }
}

/// 印章: a jade seal lying after the brushes, its face to the left and red with paste. Along it:
/// the maker's lines and a spray of plum cut into its side, a band of scrolls round its shoulder,
/// and the bridge its cord runs through. The picture is rendered ahead of time.
struct SealStone: View {
    var scale: CGFloat = 1

    /// How far the paste has crept up the stone from its face, and the stone's thickness, in points.
    static func metrics(scale: CGFloat = 1) -> (bare: CGFloat, thickness: CGFloat) { (24 * scale, 30 * scale) }

    var body: some View {
        if let picture = SealArt.side {
            // The picture has a little room round the stone, for the tassel's spread.
            let height = Self.metrics(scale: scale).thickness * 1.24
            Color.clear.overlay(alignment: .leading) {
                Image(uiImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: height * picture.size.width / max(picture.size.height, 1), height: height)
            }
        }
    }
}

/// A block rubber lying among the brushes, its rubbing end to the left; the paper sleeve runs off
/// the right edge.
struct RubberBlock: View {
    var scale: CGFloat = 1

    /// Drawn size of the bare end and the block's thickness, in points.
    static func metrics(scale: CGFloat = 1) -> (bare: CGFloat, thickness: CGFloat) { (24 * scale, 21 * scale) }

    var body: some View {
        Canvas { ctx, size in
            let m = Self.metrics(scale: scale)
            let R = m.thickness / 2
            let cy = size.height / 2
            let x0: CGFloat = 1.5, xs = x0 + m.bare
            let right = size.width + 6

            // The block: its working end rubbed round, more at the corner that meets the paper.
            var block = Path()
            block.move(to: CGPoint(x: right, y: cy - R))
            block.addLine(to: CGPoint(x: x0 + R * 0.8, y: cy - R))
            block.addCurve(to: CGPoint(x: x0, y: cy - R * 0.2), control1: CGPoint(x: x0 + R * 0.25, y: cy - R), control2: CGPoint(x: x0, y: cy - R * 0.7))
            block.addLine(to: CGPoint(x: x0 + R * 0.06, y: cy + R * 0.5))
            block.addCurve(to: CGPoint(x: x0 + R * 0.62, y: cy + R), control1: CGPoint(x: x0 + R * 0.1, y: cy + R * 0.86), control2: CGPoint(x: x0 + R * 0.3, y: cy + R))
            block.addLine(to: CGPoint(x: right, y: cy + R))
            block.closeSubpath()

            func grey(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r / 255, green: g / 255, blue: b / 255) }
            ctx.drawLayer { g in
                g.clip(to: block)
                g.fill(block, with: .linearGradient(
                    Gradient(stops: [.init(color: grey(240, 237, 228), location: 0), .init(color: grey(252, 250, 244), location: 0.22),
                                     .init(color: grey(236, 232, 221), location: 0.6), .init(color: grey(182, 176, 162), location: 1)]),
                    startPoint: CGPoint(x: 0, y: cy - R), endPoint: CGPoint(x: 0, y: cy + R)))
                // What it has taken off the paper stays on the end, in smears along the way it
                // was rubbed.
                let soot = grey(40, 38, 36)
                g.fill(block, with: .linearGradient(
                    Gradient(stops: [.init(color: soot.opacity(0.5), location: 0), .init(color: soot.opacity(0.2), location: 0.35),
                                     .init(color: soot.opacity(0), location: 1)]),
                    startPoint: CGPoint(x: x0, y: cy), endPoint: CGPoint(x: x0 + m.bare * 0.62, y: cy)))
                let vs: [CGFloat] = [-0.62, -0.3, 0.02, 0.36, 0.68], lens: [CGFloat] = [0.3, 0.46, 0.36, 0.5, 0.28]
                for i in 0..<5 {
                    var smear = Path()
                    smear.move(to: CGPoint(x: x0 + 1.5, y: cy + vs[i] * R))
                    smear.addLine(to: CGPoint(x: x0 + m.bare * lens[i], y: cy + (vs[i] + 0.1) * R))
                    g.stroke(smear, with: .color(grey(30, 28, 27).opacity(i % 2 == 0 ? 0.16 : 0.1)),
                             style: StrokeStyle(lineWidth: max(0.8, R * 0.12), lineCap: .round))
                }
                // Rounded over at the end.
                g.fill(block, with: .linearGradient(Gradient(colors: [.black.opacity(0.2), .clear]),
                                                    startPoint: CGPoint(x: x0, y: cy), endPoint: CGPoint(x: x0 + R * 0.7, y: cy)))
                // The sleeve's shadow on the rubber.
                g.fill(Path(CGRect(x: xs - 5 * scale, y: cy - R, width: 5 * scale, height: R * 2)),
                       with: .linearGradient(Gradient(colors: [.clear, .black.opacity(0.26)]),
                                             startPoint: CGPoint(x: xs - 5 * scale, y: cy), endPoint: CGPoint(x: xs, y: cy)))
                g.drawLayer { h in
                    h.addFilter(.blur(radius: 0.6))
                    var spec = Path()
                    spec.move(to: CGPoint(x: x0 + R * 0.7, y: cy - R * 0.62))
                    spec.addLine(to: CGPoint(x: xs - 2, y: cy - R * 0.62))
                    h.stroke(spec, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: max(0.8, R * 0.14), lineCap: .round))
                }
            }

            // The sleeve: indigo paper wrapped a hair proud of the block.
            let sr = R + 0.7
            let sleeve = CGRect(x: xs, y: cy - sr, width: right - xs, height: sr * 2)
            ctx.fill(Path(roundedRect: sleeve, cornerRadius: 1), with: .linearGradient(
                Gradient(stops: [.init(color: grey(40, 60, 104), location: 0), .init(color: grey(58, 84, 138), location: 0.2),
                                 .init(color: grey(38, 58, 102), location: 0.55), .init(color: grey(17, 27, 54), location: 1)]),
                startPoint: CGPoint(x: 0, y: sleeve.minY), endPoint: CGPoint(x: 0, y: sleeve.maxY)))
            // The cut edge of the paper catches the light.
            ctx.fill(Path(CGRect(x: xs, y: sleeve.minY + 0.6, width: 0.8, height: sleeve.height - 1.2)), with: .color(.white.opacity(0.3)))
            // Two gold rules, and the maker's name between them and the edge of the screen.
            let gold = Gradient(stops: [.init(color: grey(158, 122, 56), location: 0), .init(color: grey(246, 220, 146), location: 0.3),
                                        .init(color: grey(190, 148, 70), location: 0.66), .init(color: grey(84, 62, 30), location: 1)])
            for (x, w) in [(xs + 4 * scale, 1.6), (xs + 4 * scale + 3.4, 0.8)] {
                ctx.fill(Path(CGRect(x: x, y: sleeve.minY, width: w, height: sleeve.height)),
                         with: .linearGradient(gold, startPoint: CGPoint(x: 0, y: sleeve.minY), endPoint: CGPoint(x: 0, y: sleeve.maxY)))
            }
            let glyphs = Array("翰墨")
            let fontSize = max(7, R * 0.92)
            for (i, glyph) in glyphs.enumerated() {
                var g = ctx
                g.translateBy(x: xs + 15 * scale + CGFloat(glyphs.count - 1 - i) * fontSize * 1.25, y: cy)
                g.rotate(by: .degrees(90))
                g.draw(Text(String(glyph)).font(.system(size: fontSize, weight: .semibold, design: .serif))
                    .foregroundColor(grey(232, 198, 118).opacity(0.9)), at: .zero)
            }
        }
    }
}

/// The brushes, laid so that only their heads reach in from the edge of the screen, and the rubber
/// and the seal after them. The one in use is drawn further out.
struct BrushDock: View {
    @CurrentDesk private var desk
    @ObservedObject var session: DeskSession
    @ObservedObject var meter: LoadMeter
    var scale: CGFloat = 1.4
    /// How many of the brushes lie on the rest, where there is not the room for them all: the one
    /// in use is always among them, and the others are a touch away, in its panel.
    var count = BrushKind.presets.count
    /// The dock's left edge, in the window: the brush in use comes out no further than leaves
    /// its name on the dock, where the dock is narrower than the brush is long.
    var leading: CGFloat?
    /// 印章: the seal is in the hand, and everything else back on the rest.
    var sealing = false
    let onPick: (BrushKind) -> Void
    let onRubber: () -> Void
    let onSeal: () -> Void
    /// The seals to choose from, shown from the seal itself.
    var sealPanel: Binding<Bool> = .constant(false)
    var sealChoices: AnyView?
    /// Where the seal's picture lies, in the window; and whether the stone itself is shown
    /// there in its place, to fly to the sheet and back.
    var onSealFrame: (CGRect) -> Void = { _ in }
    var sealSolid = false

    private var slide: CGFloat { 46 * scale }

    /// The first of the brushes shown, of those there are: it moves only when the brush in use
    /// would otherwise be left out.
    @State private var first: Int?
    /// Where each brush's row starts, in the window, drawn out as far as it goes.
    @State private var rowStart: [String: CGFloat] = [:]

    /// How far back the brush in use stays, for its name to keep clear of the dock's edge.
    private func held(_ id: String) -> CGFloat {
        guard let leading, let start = rowStart[id] else { return 0 }
        // Its name is set bolder, and so wider, than on the rest: on the narrowest dock it lies
        // a little further back than the others for that.
        return min(slide + 14, max(0, leading + 6 - start))
    }

    /// How tall the rest stands with `count` brushes on it, the rubber and the seal after them:
    /// with its thickest brushes, so that it is no taller whichever are shown.
    static func height(scale: CGFloat, count: Int) -> CGFloat {
        let brushes = BrushKind.presets.suffix(max(1, count)).map { max(30, BrushHead.metrics($0, scale: scale).diameter + 10) }
        let rows = brushes + [max(30, RubberBlock.metrics(scale: scale).thickness + 10), max(30, SealStone.metrics(scale: scale).thickness + 10)]
        return rows.reduce(0, +) + CGFloat(rows.count - 1) * 6 * scale
    }

    /// How many brushes a rest no taller than `room` holds: all of them where they fit, and one
    /// at the least.
    static func count(fitting room: CGFloat, scale: CGFloat) -> Int {
        (1...BrushKind.presets.count).last { height(scale: scale, count: $0) <= room } ?? 1
    }

    /// Where the brushes shown start, for the one in use to be among them.
    private var start: Int {
        let all = BrushKind.presets
        let shown = min(max(1, count), all.count)
        let current = all.firstIndex { $0.id == session.brush.id } ?? 0
        // Until one is picked: the brush in use and those around it.
        let from = min(max(0, first ?? current - shown / 2), all.count - shown)
        return min(max(from, current - shown + 1), current)
    }

    private var shown: ArraySlice<BrushKind> {
        let all = BrushKind.presets
        return all[start..<start + min(max(1, count), all.count)]
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            // As wide as with every brush on it, so that the ones shown lie where they would
            // among the rest, whichever they are.
            ForEach(BrushKind.presets) { kind in
                let m = BrushHead.metrics(kind, scale: scale)
                HStack(spacing: 9) {
                    Text(kind.localizedName)
                        .font(.system(size: 11, weight: .bold, design: .serif))
                        .tracking(1)
                        .fixedSize()
                    Color.clear.frame(width: m.length + m.ferrule + 26 * scale + slide)
                }
                .padding(.leading, 10)
                .frame(height: 0)
                .hidden()
                .accessibilityHidden(true)
            }
            rest
        }
    }

    private var rest: some View {
        VStack(alignment: .trailing, spacing: 6 * scale) {
            ForEach(shown) { kind in
                // With the rubber in the hand, every brush is back on the rest.
                let selected = kind.id == session.brush.id && !session.erasing && !sealing
                let m = BrushHead.metrics(kind, scale: scale)
                let rgb = session.brushState.inkRGB
                Button {
                    onPick(kind)
                } label: {
                    HStack(spacing: 9) {
                        Text(kind.localizedName)
                            .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                            .tracking(1)
                            .foregroundStyle(desk.textColor.opacity(selected ? 0.95 : 0.55))
                            .shadow(color: desk.textShadow, radius: 1, y: 1)
                            .fixedSize()
                            // The brush in use stands for the ones put away: a touch brings them up.
                            .overlay(alignment: .leading) {
                                if selected, count < BrushKind.presets.count {
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(desk.textColor.opacity(0.6))
                                        .offset(x: -13)
                                        .transition(.opacity)
                                }
                            }
                        BrushHead(kind: kind,
                                  ink: Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)),
                                  load: selected ? meter.value : 0, scale: scale)
                            .frame(width: m.length + m.ferrule + 26 * scale + slide, height: m.diameter + 8)
                            .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
                    }
                    .frame(height: max(30, m.diameter + 10))
                    .padding(.leading, 10)
                    .fixedSize()
                    .contentShape(Rectangle())
                    .offset(x: selected ? held(kind.id) : slide)
                }
                .buttonStyle(.plain)
                // The button's own frame: where the row lies before it is slid either way.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX.rounded() } action: { rowStart[kind.id] = $0 }
                .accessibilityLabel("毛笔 \(kind.localizedName)")
                .transition(.opacity)
            }
            rubber
            seal
        }
        .onAppear { first = start }
        .onChanged(of: session.brush.id) { _ in first = start }
        .onChanged(of: count) { _ in first = start }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: count)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.brush.id)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.erasing)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: sealing)
    }
}

private extension BrushDock {
    var seal: some View {
        let selected = sealing
        let m = SealStone.metrics(scale: scale)
        return Button(action: onSeal) {
            HStack(spacing: 9) {
                Text("印章")
                    .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                    .tracking(1)
                    .foregroundStyle(desk.textColor.opacity(selected ? 0.95 : 0.55))
                    .shadow(color: desk.textShadow, radius: 1, y: 1)
                    .fixedSize()
                SealStone(scale: scale)
                    .opacity(sealSolid ? 0 : 1)
                    // Its head runs off the end of the rest, as the brushes' handles do.
                    .frame(width: m.bare + 43 * scale + slide, height: m.thickness + 8)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        // The picture lies at the leading edge, this high and as wide as it is drawn.
                        let high = m.thickness * 1.24
                        let wide = high * (SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27)
                        onSealFrame(CGRect(x: frame.minX, y: frame.midY - high / 2, width: wide, height: high))
                    }
                    .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
            }
            .frame(height: max(30, m.thickness + 10))
            .padding(.leading, 10)
            .fixedSize()
            .contentShape(Rectangle())
            // Shorter than a brush, it has less far to go back to leave as much of itself showing.
            .offset(x: selected ? 0 : slide * 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("印章")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .popover(isPresented: sealPanel, arrowEdge: .trailing) { sealChoices }
    }

    var rubber: some View {
        let selected = session.erasing && !sealing
        let m = RubberBlock.metrics(scale: scale)
        return Button(action: onRubber) {
            HStack(spacing: 9) {
                Text("橡皮")
                    .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                    .tracking(1)
                    .foregroundStyle(desk.textColor.opacity(selected ? 0.95 : 0.55))
                    .shadow(color: desk.textShadow, radius: 1, y: 1)
                    .fixedSize()
                RubberBlock(scale: scale)
                    .frame(width: m.bare + 66 * scale + slide, height: m.thickness + 8)
                    .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
            }
            .frame(height: max(30, m.thickness + 10))
            .padding(.leading, 10)
            .fixedSize()
            .contentShape(Rectangle())
            .offset(x: selected ? 0 : slide)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "橡皮：擦除方式、大小" : "橡皮")
    }
}

// MARK: - Paper stack

struct PaperStack: View {
    let paper: PaperKind

    var body: some View {
        ZStack {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(paper.tint.color)
                    .brightness(-0.05 + Double(i) * 0.012)
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.07), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.12), radius: 1.5, x: 0, y: 1)
                    .rotationEffect(.degrees([-8, 6, -4, 3, 0][i]))
                    .offset(x: CGFloat([-7, 7, -4, 4, 0][i]), y: CGFloat([6, -5, 5, -3, 0][i]))
            }
            Text(paper.localizedName)
                .font(.system(size: 13, weight: .medium, design: .serif))
                .foregroundStyle(paper.flecks > 0 ? Color(red: 0.95, green: 0.8, blue: 0.4) : Color.black.opacity(0.42))
        }
        .padding(16)
    }
}

// MARK: - Ink stick, water bowl

/// 墨锭
struct InkStick: View {
    let color: Color

    /// Lying on its side: the maker's name along it, a seal of the ink's colour at the end.
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.05), Color(white: 0.11)], startPoint: .top, endPoint: .bottom))
            .overlay(
                HStack(spacing: 4) {
                    Text(verbatim: "翰").font(.system(size: 13, weight: .bold, design: .serif))
                    Text(verbatim: "墨").font(.system(size: 13, weight: .bold, design: .serif))
                    Spacer(minLength: 2)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color(red: 0.85, green: 0.7, blue: 0.35).opacity(0.8), lineWidth: 1))
                        .frame(width: 16, height: 16)
                }
                .foregroundStyle(Color(red: 0.86, green: 0.71, blue: 0.36))
                .padding(.horizontal, 10)
            )
            .shadow(color: .black.opacity(0.45), radius: 3, x: 2, y: 3)
    }
}

/// How much ink the brush is carrying.
/// The gauge fed straight from the meter, so only it follows the brush emptying.
struct LiveLoadGauge: View {
    @ObservedObject var meter: LoadMeter
    let color: Color
    var vertical = false

    var body: some View { LoadGauge(load: meter.value, color: color, vertical: vertical) }
}

struct LoadGauge: View {
    @CurrentDesk private var desk
    let load: Double
    let color: Color
    /// Standing up, filling from the bottom, with the label written down above it.
    var vertical = false

    var body: some View {
        if vertical { column } else { row }
    }

    private var column: some View {
        VStack(spacing: 6) {
            // Two characters stand one over the other; a word in another script lies across.
            VStack(spacing: 2) {
                let label = String(localized: "含墨")
                if label.count <= 2, label.unicodeScalars.allSatisfy({ $0.value >= 0x2E80 }) {
                    ForEach(Array(label.enumerated()), id: \.offset) { DeskLabel(text: LocalizedStringKey(String($0.element))) }
                } else {
                    DeskLabel(text: "含墨")
                }
            }
            .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    Capsule().fill(desk.textColor.opacity(0.2))
                    Capsule()
                        .fill(color)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                        .frame(height: max(0, geo.size.height * load))
                    // Above this mark the brush is over-full and will blot.
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(height: 1)
                        .offset(y: -geo.size.height * 0.8)
                }
            }
            .frame(width: 12)
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            // On one line however narrow the dock: the bar gives way instead.
            DeskLabel(text: "含墨").fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(desk.textColor.opacity(0.2))
                    Capsule()
                        .fill(color)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                        .frame(width: max(0, geo.size.width * load))
                    // Above this mark the brush is over-full and will blot.
                    Rectangle()
                        .fill(Color.white.opacity(0.45))
                        .frame(width: 1)
                        .offset(x: geo.size.width * 0.8)
                }
            }
            .frame(height: 12)
        }
    }
}

struct DeskButton: View {
    @CurrentDesk private var desk
    let symbol: String
    let label: LocalizedStringKey
    var enabled = true
    /// Shown filled in: the tool this button stands for is the one in use.
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.primary.opacity(enabled ? 0.9 : 0.3)))
                .frame(width: 44, height: 44)
                .background { if active { Circle().fill(Color.primary.opacity(0.86)) } }
                .contentShape(Circle())
                .deskGlass(in: Circle(), interactive: enabled)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        // Glass picks its tone from the colour scheme: dark glass on a dark desk.
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .accessibilityLabel(label)
    }
}

/// The look of a `DeskButton`, for controls that are not plain buttons (a share link, a menu).
struct DeskGlyph: View {
    @CurrentDesk private var desk
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.9))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .deskGlass(in: Circle())
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
    }
}

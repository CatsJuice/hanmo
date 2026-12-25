import UIKit

// MARK: - 装饰：底纹、字底、边框、角花

/// Where on the sheet a piece of decoration goes.
enum DecorSlot: String, Codable, CaseIterable, Identifiable {
    /// 底纹: a faint pattern over the whole sheet.
    case ground
    /// 字底: under each character, in its cell.
    case cell
    /// 边框: a band round the sheet's edges.
    case edge
    /// 角花: in the four corners.
    case corner
    /// 天头地脚: across the two ends, top and foot of a line (left and right of a banner); or a
    /// single mark of the year (生肖) at the foot.
    case ends

    var id: String { rawValue }
    var name: String {
        switch self {
        case .ground: "底纹"
        case .cell: "字底"
        case .edge: "边框"
        case .corner: "角花"
        case .ends: "天头地脚"
        }
    }
    var localizedName: String { localized(name) }
}

/// What colour the decoration is printed in.
enum DecorTone: String, Codable, CaseIterable, Identifiable {
    case gold, ink, vermilion, white
    var id: String { rawValue }
    var name: String {
        switch self {
        case .gold: "金"
        case .ink: "墨"
        case .vermilion: "朱"
        case .white: "白"
        }
    }
    var localizedName: String { localized(name) }
    /// The deep indigo some pictures have beside their lines, whatever the tone.
    static let accent = UIColor(red: 0.16, green: 0.25, blue: 0.5, alpha: 1)
    var color: UIColor {
        switch self {
        // A soft champagne gold, as foil reads on red paper, not a bright yellow.
        case .gold: UIColor(red: 0.86, green: 0.71, blue: 0.45, alpha: 1)
        case .ink: UIColor(red: 0.09, green: 0.08, blue: 0.07, alpha: 1)
        case .vermilion: UIColor(red: 0.76, green: 0.2, blue: 0.13, alpha: 1)
        case .white: UIColor(red: 0.98, green: 0.96, blue: 0.9, alpha: 1)
        }
    }
}

/// The decoration printed on a sheet, under the ink: one choice for each slot, nil for none.
struct Decor: Codable, Hashable {
    var ground: String?
    var cell: String?
    var edge: String?
    var corner: String?
    var ends: String?
    var tone: DecorTone = .gold

    /// What a new couplet starts with: a diamond under each character, in gold.
    static let couplet = Decor(cell: "lingfang", tone: .gold)

    subscript(slot: DecorSlot) -> String? {
        get {
            switch slot {
            case .ground: ground
            case .cell: cell
            case .edge: edge
            case .corner: corner
            case .ends: ends
            }
        }
        set {
            switch slot {
            case .ground: ground = newValue
            case .cell: cell = newValue
            case .edge: edge = newValue
            case .corner: corner = newValue
            case .ends: ends = newValue
            }
        }
    }

    var isEmpty: Bool { DecorSlot.allCases.allSatisfy { self[$0] == nil } }
    /// Any of its pieces is one of the finer ones that need Pro.
    var needsPro: Bool { DecorSlot.allCases.contains { self[$0].flatMap(DecorAsset.find)?.pro ?? false } }
}

/// One piece of decoration that can be chosen: drawn here in code, or a picture that comes
/// with the app (made offline, see scripts/decor).
struct DecorAsset: Identifiable, Hashable {
    let id: String
    let slot: DecorSlot
    let name: String
    /// The finer pieces are Pro.
    var pro = false
    /// The picture's file in the app's Decor folder; nil for those drawn in code.
    var file: String?
    /// 字底 that fill the whole cell and run into the next (云纹开光), rather than sitting in it
    /// with paper round them.
    var fill = false
    /// 天头地脚 that is one mark at the foot (a year's 生肖), not a pair across both ends; the
    /// only kind a 斗方 takes.
    var mark = false
    /// Blue-and-gold motif accompanied by a `<file>-accent.png` indigo layer.
    var duo = false

    var localizedName: String { localized(name) }

    /// Drawn in code, free: gold leaf, and the plainest shapes and lines.
    static let drawn: [DecorAsset] = [
        DecorAsset(id: "sajin", slot: .ground, name: "洒金"),
        DecorAsset(id: "lengjin", slot: .ground, name: "细金"),
        DecorAsset(id: "lingfang", slot: .cell, name: "菱形斗方"),
        DecorAsset(id: "yuan", slot: .cell, name: "圆光"),
        DecorAsset(id: "shuangxian", slot: .edge, name: "双线"),
        DecorAsset(id: "huiwen", slot: .edge, name: "回纹"),
        DecorAsset(id: "lianzhu", slot: .edge, name: "连珠"),
        DecorAsset(id: "fangsheng", slot: .edge, name: "方胜"),
    ]

    /// The pictures made offline (scripts/decor), one of each kind. Only those that came with
    /// the app are offered.
    static let pictured: [DecorAsset] = [
        DecorAsset(id: "xiangyun", slot: .ground, name: "祥云", pro: true, file: "ground-xiangyun"),
        DecorAsset(id: "mudan", slot: .ground, name: "缠枝牡丹", pro: true, file: "ground-mudan"),
        DecorAsset(id: "tuanlong", slot: .cell, name: "团龙", pro: true, file: "cell-tuanlong"),
        DecorAsset(id: "longfeng", slot: .cell, name: "龙凤呈祥", pro: true, file: "cell-longfeng"),
        DecorAsset(id: "yuntuan", slot: .cell, name: "祥云团", pro: true, file: "cell-yuntuan"),
        DecorAsset(id: "mudantuan", slot: .cell, name: "蓝牡丹", pro: true, file: "cell-mudantuan", duo: true),
        DecorAsset(id: "baoxiang", slot: .cell, name: "宝相花", pro: true, file: "cell-baoxiang"),
        DecorAsset(id: "jiexiang", slot: .cell, name: "中国结", pro: true, file: "cell-jiexiang"),
        DecorAsset(id: "yanhua", slot: .cell, name: "烟花", pro: true, file: "cell-yanhua"),
        DecorAsset(id: "yunkaiguang", slot: .cell, name: "云纹开光", pro: true, file: "cell-yunkaiguang", fill: true),
        DecorAsset(id: "yun-corner", slot: .corner, name: "如意角", file: "corner-ruyi"),
        DecorAsset(id: "bat-corner", slot: .corner, name: "蝠纹角", pro: true, file: "corner-bianfu"),
        DecorAsset(id: "lanyun-corner", slot: .corner, name: "蓝云角", pro: true, file: "corner-lanyun", duo: true),
        DecorAsset(id: "mudan-corner", slot: .corner, name: "牡丹角", pro: true, file: "corner-mudan", duo: true),
        DecorAsset(id: "ends-erlong", slot: .ends, name: "二龙戏珠", pro: true, file: "ends-erlong"),
        DecorAsset(id: "ends-ruyi", slot: .ends, name: "如意云头", pro: true, file: "ends-ruyi"),
        DecorAsset(id: "ends-mudan", slot: .ends, name: "牡丹簇", pro: true, file: "ends-mudan"),
        DecorAsset(id: "ends-huiwen", slot: .ends, name: "回纹垂珠", pro: true, file: "ends-huiwen"),
        DecorAsset(id: "tu2027", slot: .ends, name: "兔年 2027", pro: true, file: "emblem-tu2027", mark: true),
    ]

    static let all: [DecorAsset] = drawn + pictured.filter { DecorPictures.url($0.file ?? "") != nil }

    static func find(_ id: String) -> DecorAsset? { all.first { $0.id == id } }
    static func `for`(_ slot: DecorSlot) -> [DecorAsset] { all.filter { $0.slot == slot } }
}

/// A whole look, one tap: a choice for every slot and a tone, as printed couplet paper comes.
struct DecorStyle: Identifiable, Hashable {
    let id: String
    let name: String
    let decor: Decor

    var localizedName: String { localized(name) }
    var pro: Bool { decor.needsPro }
    /// All its pieces came with the app.
    var available: Bool { DecorSlot.allCases.allSatisfy { decor[$0].map { DecorAsset.find($0) != nil } ?? true } }

    /// One for each kind of printed paper there is: plain gold leaf, the classic dragons, clouds,
    /// blue-and-gold, knots, fireworks, the palace border, and the year's own.
    static let all: [DecorStyle] = [
        DecorStyle(id: "sajin", name: "洒金", decor: Decor(ground: "sajin", tone: .gold)),
        DecorStyle(id: "doufang", name: "斗方", decor: Decor(ground: "lengjin", cell: "lingfang", tone: .gold)),
        DecorStyle(id: "tuanlong", name: "团龙", decor: Decor(ground: "sajin", cell: "tuanlong", ends: "ends-erlong", tone: .gold)),
        DecorStyle(id: "longfeng", name: "龙凤呈祥", decor: Decor(ground: "sajin", cell: "longfeng", ends: "ends-ruyi", tone: .gold)),
        DecorStyle(id: "xiangyun", name: "祥云", decor: Decor(ground: "lengjin", cell: "yuntuan", tone: .gold)),
        DecorStyle(id: "qinghua", name: "青花牡丹", decor: Decor(ground: "lengjin", cell: "mudantuan", corner: "mudan-corner", tone: .gold)),
        DecorStyle(id: "gongting", name: "宫廷", decor: Decor(cell: "longfeng", edge: "huiwen", corner: "lanyun-corner", tone: .gold)),
        DecorStyle(id: "kaiguang", name: "云纹开光", decor: Decor(cell: "yunkaiguang", tone: .gold)),
        DecorStyle(id: "jiexiang", name: "中国结", decor: Decor(ground: "lengjin", cell: "jiexiang", tone: .gold)),
        DecorStyle(id: "yanhua", name: "烟花", decor: Decor(ground: "sajin", cell: "yanhua", tone: .gold)),
        DecorStyle(id: "baoxiang", name: "宝相", decor: Decor(cell: "baoxiang", ends: "ends-huiwen", tone: .gold)),
        DecorStyle(id: "tu2027", name: "兔年", decor: Decor(ground: "sajin", cell: "yuntuan", ends: "tu2027", tone: .gold)),
    ].filter(\.available)
}

/// The pictures that come with the app, as masks: what is opaque gets the tone's colour.
enum DecorPictures {
    private static var cache: [String: UIImage] = [:]
    private static let lock = NSLock()

    static func url(_ file: String) -> URL? {
        Bundle.main.url(forResource: file, withExtension: "png", subdirectory: "Decor")
    }

    static func mask(_ file: String) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        if let kept = cache[file] { return kept }
        guard let url = url(file), let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache[file] = image
        return image
    }
}

// MARK: - Drawing it

/// Draws a sheet's decoration on a clear ground, for the renderer to lay between paper and ink.
enum DecorPainter {
    /// `layout` is where the characters' cells are, for 字底. `longSide` in pixels. `diamond`: the
    /// paper is a square stood on its corner (斗方) inside this one, and the decoration follows it.
    static func image(_ decor: Decor, widthCM: Double, heightCM: Double, layout: GuideLayout?, longSide: Int,
                      diamond: Bool = false) -> UIImage? {
        guard !decor.isEmpty, widthCM > 0, heightCM > 0, longSide > 0 else { return nil }
        let k = Double(longSide) / max(widthCM, heightCM)
        let size = CGSize(width: max(1, (widthCM * k).rounded()), height: max(1, (heightCM * k).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { r in
            draw(decor, in: r.cgContext, size: size, layout: layout, diamond: diamond, widthCM: widthCM, heightCM: heightCM)
        }
    }

    /// Draws into a context whose origin is at the top left, `size` the whole sheet.
    static func draw(_ decor: Decor, in ctx: CGContext, size: CGSize, layout: GuideLayout?, diamond: Bool = false,
                     widthCM: Double? = nil, heightCM: Double? = nil) {
        let color = decor.tone.color
        let sheet = CGRect(origin: .zero, size: size)
        ctx.setLineCap(.square)
        ctx.setLineJoin(.miter)
        // The paper's own square: on a 斗方 the one stood on its corner, drawn in turned axes.
        let paper: CGRect
        if diamond {
            let side = min(size.width, size.height) / 2.squareRoot()
            paper = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        } else {
            paper = sheet
        }
        let physW = widthCM ?? Double(size.width)
        let physH = heightCM ?? Double(size.height)
        let seedW = diamond ? min(physW, physH) / 2.squareRoot() : physW
        let seedH = diamond ? seedW : physH
        let leafSeed = (UInt64(max(0, (seedW * 100).rounded())) &* 7 &+ UInt64(max(0, (seedH * 100).rounded())) &* 13) | 1
        func inPaperAxes(_ body: () -> Void) {
            ctx.saveGState()
            if diamond {
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.rotate(by: .pi / 4)
            }
            body()
            ctx.restoreGState()
        }
        let short = min(paper.width, paper.height)
        if let id = decor.ground, let asset = DecorAsset.find(id) {
            inPaperAxes {
                ctx.clip(to: paper)
                // Gold leaf is laid on full; a pattern only faintly, a picture a little more.
                ctx.setAlpha(asset.id == "sajin" || asset.id == "lengjin" ? 0.9 : asset.file != nil ? 0.38 : 0.2)
                ground(asset, in: ctx, rect: paper, tile: short * 0.16, color: color, leafSeed: leafSeed)
            }
        }
        if let id = decor.cell, let asset = DecorAsset.find(id), let layout {
            for row in 0..<layout.rows {
                for col in 0..<layout.cols {
                    let f = layout.rect(col: col, row: row)
                    let r = CGRect(x: f.minX * size.width, y: f.minY * size.height, width: f.width * size.width, height: f.height * size.height)
                    cell(asset, in: ctx, rect: r, color: color)
                }
            }
        }
        let inset = short * 0.035
        // A picture's band is drawn finer, so it is given a little more room.
        let band = short * 0.06
        let frame = paper.insetBy(dx: inset, dy: inset)
        // On a border the corner pieces sit over its four corners, which it leaves to them;
        // without one they sit in the corners of the paper, larger.
        let cornerSide = decor.edge != nil ? band * 2.6 : short * 0.2
        let cornerAsset = decor.corner.flatMap(DecorAsset.find)
        if let id = decor.edge, let asset = DecorAsset.find(id) {
            inPaperAxes {
                if cornerAsset != nil {
                    // Everything but the four corner squares.
                    let path = CGMutablePath()
                    path.addRect(paper.insetBy(dx: -1, dy: -1))
                    for c in [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX - cornerSide, y: frame.minY),
                              CGPoint(x: frame.minX, y: frame.maxY - cornerSide), CGPoint(x: frame.maxX - cornerSide, y: frame.maxY - cornerSide)] {
                        path.addRect(CGRect(origin: c, size: CGSize(width: cornerSide, height: cornerSide)).insetBy(dx: -1, dy: -1))
                    }
                    ctx.addPath(path)
                    ctx.clip(using: .evenOdd)
                }
                edge(asset, in: ctx, rect: frame, band: band, keepClear: cornerAsset != nil ? cornerSide : 0, color: color)
            }
        }
        if !diamond, let id = decor.ends, let asset = DecorAsset.find(id), !asset.mark, let file = asset.file, let image = tinted(file, color, duo: asset.duo) {
            let box = decor.edge == nil ? frame : frame.insetBy(dx: band * 1.15, dy: band * 1.15)
            ends(image, in: ctx, rect: box)
        }
        if let cornerAsset {
            inPaperAxes { corners(cornerAsset, in: ctx, rect: frame, side: cornerSide, color: color) }
        }
        if let id = decor.ends, let asset = DecorAsset.find(id), asset.mark, let file = asset.file, let image = tinted(file, color, duo: asset.duo) {
            // Kept clear of the border and of the corner pieces.
            let edgeClear = decor.edge != nil ? inset + band * 1.15 : 0
            let cornerReach = cornerAsset != nil ? inset + cornerSide : 0
            emblem(image, in: ctx, sheet: sheet, diamond: diamond, edgeClear: edgeClear, cornerReach: cornerReach)
        }
    }

    /// The year's mark, upright at the foot of the sheet: below the last character of a line, at
    /// the right end of a banner, in the bottom corner of a 斗方, at the bottom right of a sheet.
    /// `edgeClear`: how far in from the paper's edge the border reaches; `cornerReach`: how far
    /// along each side from a corner its corner piece reaches (both in paper units).
    private static func emblem(_ image: UIImage, in ctx: CGContext, sheet: CGRect, diamond: Bool,
                               edgeClear: CGFloat, cornerReach: CGFloat) {
        let aspect = image.size.width / max(1, image.size.height)
        var box: CGRect
        if diamond {
            // At the bottom tip, above the corner piece and between the two borders.
            let s = min(sheet.width, sheet.height)
            let lift = max(s * 0.08, cornerReach * 2.squareRoot() + s * 0.02, edgeClear * 2.squareRoot() + s * 0.06)
            let room = 2 * (lift - edgeClear * 2.squareRoot())
            let w = min(s * 0.32, max(room, s * 0.1)), h = s * 0.12
            box = CGRect(x: sheet.midX - w / 2, y: sheet.maxY - lift - h, width: w, height: h)
        } else {
            let area = sheet.insetBy(dx: edgeClear, dy: edgeClear)
            let short = min(area.width, area.height)
            if area.height > area.width * 2 {
                // A tall line: across the foot, above the corner pieces.
                box = CGRect(x: area.minX + short * 0.1, y: area.maxY - short * 0.3, width: short * 0.8, height: short * 0.26)
                box.origin.y = min(box.minY, sheet.maxY - cornerReach - box.height)
            } else if area.width > area.height * 2 {
                // A banner: at its foot, in the middle, small, under the characters.
                box = CGRect(x: area.midX - short * 0.3, y: area.maxY - short * 0.2, width: short * 0.6, height: short * 0.16)
            } else {
                // At the foot, in the middle.
                box = CGRect(x: area.midX - short * 0.16, y: area.maxY - short * 0.17, width: short * 0.32, height: short * 0.14)
            }
        }
        // Fitted into the box, keeping its shape.
        let w = min(box.width, box.height * aspect), h = w / aspect
        box = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
        image.draw(in: box)
    }

    // MARK: 底纹

    private static func ground(_ asset: DecorAsset, in ctx: CGContext, rect: CGRect, tile t: CGFloat, color: UIColor, leafSeed: UInt64) {
        if let file = asset.file, let image = tinted(file, color, duo: asset.duo) {
            // A seamless tile, repeated.
            let step = max(1, t * 2)
            var y = rect.minY
            while y < rect.maxY {
                var x = rect.minX
                while x < rect.maxX {
                    image.draw(in: CGRect(x: x, y: y, width: step, height: step))
                    x += step
                }
                y += step
            }
            return
        }
        // The rest are gold leaf.
        ctx.setFillColor(color.cgColor)
        leaf(fine: asset.id == "lengjin", in: ctx, rect: rect, seed: leafSeed)
    }

    /// 洒金: flakes of gold leaf scattered at random, the same every time for the same sheet.
    /// `fine` is 细金, many small specks.
    private static func leaf(fine: Bool, in ctx: CGContext, rect: CGRect, seed: UInt64) {
        let short = min(rect.width, rect.height)
        guard short > 0, rect.width > 0, rect.height > 0 else { return }
        var rng = Seeded(seed: seed | 1)
        let biggest = short * (fine ? 0.006 : 0.016)
        let spacing = max(0.5, short * (fine ? 0.035 : 0.075))
        let rawCount = (rect.width * rect.height) / (spacing * spacing)
        guard rawCount.isFinite, rawCount > 0 else { return }
        let count = min(200_000, Int(rawCount))
        for idx in 0..<count {
            let c = CGPoint(x: rect.minX + rng.unit() * rect.width, y: rect.minY + rng.unit() * rect.height)
            // Mostly small, now and then a larger one.
            let u = rng.unit()
            let r = biggest * (0.25 + 0.75 * u * u * u)
            let corners = 4 + Int(rng.unit() * 4)
            let turn = rng.unit() * .pi * 2
            let p = CGMutablePath()
            for i in 0..<corners {
                let a = turn + CGFloat(i) / CGFloat(corners) * .pi * 2 + (rng.unit() - 0.5) * 0.6
                let rr = r * (0.45 + 0.55 * rng.unit())
                let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath()
            ctx.addPath(p)
            if (idx + 1) % 1024 == 0 { ctx.fillPath() }
        }
        ctx.fillPath()
    }

    /// A small random number generator that gives the same numbers for the same seed.
    private struct Seeded {
        var seed: UInt64
        mutating func unit() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 11) / CGFloat(1 << 53)
        }
    }

    // MARK: 天头地脚

    /// The piece drawn for the top end, across the sheet's width, and turned over for the foot;
    /// on a sheet wider than tall the two ends are its left and right.
    private static func ends(_ image: UIImage, in ctx: CGContext, rect: CGRect) {
        let tall = rect.height >= rect.width
        let across = tall ? rect.width : rect.height
        let along = tall ? rect.height : rect.width
        let aspect = image.size.width / max(1, image.size.height)
        // Within the paper left at the ends of a couplet's line (about 0.3 of its width), so it
        // stays clear of the first character.
        let h = min(across / aspect, across * 0.28, along * 0.2)
        let w = h * aspect
        let piece = CGRect(x: (across - w) / 2, y: 0, width: w, height: h)
        let placings: [CGAffineTransform] = tall
            ? [CGAffineTransform(translationX: rect.minX, y: rect.minY),
               CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: 1, y: -1)]
            : [CGAffineTransform(translationX: rect.minX, y: rect.maxY).rotated(by: -.pi / 2),
               CGAffineTransform(translationX: rect.maxX, y: rect.minY).rotated(by: .pi / 2)]
        for t in placings {
            ctx.saveGState()
            ctx.concatenate(t)
            image.draw(in: piece)
            ctx.restoreGState()
        }
    }

    /// A square spiral from the outside in, as 回纹 is drawn.
    private static func spiral(center c: CGPoint, half: CGFloat, turns: Int) -> CGPath {
        let p = CGMutablePath()
        let step = half / CGFloat(turns * 2)
        var h = half
        var pt = CGPoint(x: c.x - h, y: c.y + h)
        p.move(to: pt)
        var dir = 0
        // Up, right, down, left, each side a step shorter every half turn.
        for i in 0..<(turns * 4) {
            let len = 2 * h - (i >= 2 ? step : 0)
            switch dir {
            case 0: pt.y -= len
            case 1: pt.x += len
            case 2: pt.y += len
            default: pt.x -= len
            }
            p.addLine(to: pt)
            dir = (dir + 1) % 4
            if i % 2 == 1 { h -= step }
        }
        return p
    }

    // MARK: 字底

    private static func cell(_ asset: DecorAsset, in ctx: CGContext, rect r: CGRect, color: UIColor) {
        if let file = asset.file, let image = tinted(file, color, duo: asset.duo) {
            if asset.fill {
                // Runs into the gap on every side, so the cells join into one ground.
                image.draw(in: r.insetBy(dx: -r.width * 0.06, dy: -r.height * 0.06))
            } else {
                // About three quarters of the cell, so there is paper between one character's and
                // the next; a shade lighter than the lines round it, as the character goes on top.
                // Fitted, never stretched: a motif a little taller than wide stays so.
                let s = min(r.width, r.height) * 0.78
                let aspect = image.size.width / max(1, image.size.height)
                let w = aspect >= 1 ? s : s * aspect, h = aspect >= 1 ? s / aspect : s
                image.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h), blendMode: .normal, alpha: 0.85)
            }
            return
        }
        let s = min(r.width, r.height)
        let c = CGPoint(x: r.midX, y: r.midY)
        let lw = s * 0.014
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(lw)
        switch asset.id {
        case "lingfang":
            // A square stood on its corner, as large as the cell allows, with a second line inside.
            let h = s * 0.47
            let outer = diamond(c, h)
            ctx.addPath(outer); ctx.fillPath()
            ctx.addPath(outer); ctx.strokePath()
            ctx.setLineWidth(lw * 0.6)
            ctx.addPath(diamond(c, h * 0.9)); ctx.strokePath()
        default: // yuan
            let rr = s * 0.4
            ctx.fillEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
            ctx.strokeEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
            ctx.setLineWidth(lw * 0.6)
            let r2 = rr * 0.9
            ctx.strokeEllipse(in: CGRect(x: c.x - r2, y: c.y - r2, width: r2 * 2, height: r2 * 2))
        }
        ctx.restoreGState()
    }

    private static func diamond(_ c: CGPoint, _ h: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: c.x, y: c.y - h), CGPoint(x: c.x + h, y: c.y), CGPoint(x: c.x, y: c.y + h), CGPoint(x: c.x - h, y: c.y)])
        p.closeSubpath()
        return p
    }

    // MARK: 边框

    /// `keepClear` is how far from each corner the band stops, for a corner piece to sit there.
    /// A border, drawn in code so it runs unbroken round the sheet and turns its corners: a
    /// heavier outer rule and a finer inner one, the band between them filled with a running
    /// pattern laid out afresh along each side, so a whole number of repeats ends exactly at the
    /// corners, and in each corner a square of its own. With corner pieces the corners are left
    /// to them (`keepClear` from each corner along every side).
    private static func edge(_ asset: DecorAsset, in ctx: CGContext, rect: CGRect, band b: CGFloat, keepClear: CGFloat,
                             color: UIColor) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.miter)
        let outer = b * 0.075, inner = b * 0.045
        if asset.id == "shuangxian" {
            ctx.setLineWidth(outer * 1.3)
            ctx.stroke(rect.insetBy(dx: outer * 0.65, dy: outer * 0.65))
            ctx.setLineWidth(inner)
            ctx.stroke(rect.insetBy(dx: b * 0.42, dy: b * 0.42))
            return
        }
        // The two rules, all the way round.
        ctx.setLineWidth(outer)
        ctx.stroke(rect.insetBy(dx: outer / 2, dy: outer / 2))
        ctx.setLineWidth(inner)
        ctx.stroke(rect.insetBy(dx: b - inner / 2, dy: b - inner / 2))
        let clear = max(keepClear, b)
        let cornerBoxes = keepClear <= 0
        // Each side in its own axes: x along it from the end of one corner square to the start
        // of the next, y inward from the paper's edge, 0…b.
        for side in 0..<4 {
            let long = side % 2 == 0 ? rect.width : rect.height
            let span = long - 2 * clear
            guard span > b else { continue }
            ctx.saveGState()
            switch side {
            case 0: ctx.translateBy(x: rect.minX + clear, y: rect.minY)
            case 1: ctx.translateBy(x: rect.maxX, y: rect.minY + clear); ctx.rotate(by: .pi / 2)
            case 2: ctx.translateBy(x: rect.maxX - clear, y: rect.maxY); ctx.rotate(by: .pi)
            default: ctx.translateBy(x: rect.minX, y: rect.maxY - clear); ctx.rotate(by: -.pi / 2)
            }
            run(asset.id, in: ctx, length: span, band: b)
            ctx.restoreGState()
        }
        guard cornerBoxes else { return }
        // The corner squares: closed off from the run, with a motif of their own.
        for (i, origin) in [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)].enumerated() {
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: i % 2 == 0 ? 1 : -1, y: i < 2 ? 1 : -1)
            ctx.setLineWidth(inner)
            ctx.move(to: CGPoint(x: b - inner / 2, y: 0)); ctx.addLine(to: CGPoint(x: b - inner / 2, y: b))
            ctx.move(to: CGPoint(x: 0, y: b - inner / 2)); ctx.addLine(to: CGPoint(x: b, y: b - inner / 2))
            ctx.strokePath()
            cornerMotif(asset.id, in: ctx, box: CGRect(x: 0, y: 0, width: b, height: b))
            ctx.restoreGState()
        }
    }

    /// One side's run of pattern, x 0…length, y 0…b inward.
    private static func run(_ id: String, in ctx: CGContext, length L: CGFloat, band b: CGFloat) {
        let top = b * 0.24, h = b * 0.52 // the pattern's own strip, clear of the rules
        switch id {
        case "lianzhu":
            // 连珠: a string of pearls, evenly spaced.
            let r = b * 0.15
            let n = max(1, Int((L / (r * 3.4)).rounded()))
            let step = L / CGFloat(n)
            for i in 0..<n {
                let x = (CGFloat(i) + 0.5) * step
                ctx.fillEllipse(in: CGRect(x: x - r, y: b / 2 - r, width: 2 * r, height: 2 * r))
            }
        case "fangsheng":
            // 方胜: a chain of lozenges point to point, each with a pearl in the middle.
            let n = max(1, Int((L / (h * 1.5)).rounded()))
            let w = L / CGFloat(n)
            ctx.setLineWidth(b * 0.055)
            for i in 0..<n {
                let x0 = CGFloat(i) * w, mid = top + h / 2
                ctx.move(to: CGPoint(x: x0, y: mid))
                ctx.addLine(to: CGPoint(x: x0 + w / 2, y: top))
                ctx.addLine(to: CGPoint(x: x0 + w, y: mid))
                ctx.addLine(to: CGPoint(x: x0 + w / 2, y: top + h))
                ctx.closePath()
                let r = h * 0.11
                ctx.addEllipse(in: CGRect(x: x0 + w / 2 - r, y: mid - r, width: 2 * r, height: 2 * r))
            }
            ctx.strokePath()
        default:
            // 回纹: the running key fret, each hook a square spiral rising off a common base.
            // On a grid of 4 cells high; a hook is 4 cells wide with a cell between hooks.
            let g = h / 4
            let n = max(1, Int(((L + g) / (5 * g)).rounded()))
            let gx = L / CGFloat(5 * n - 1)
            ctx.setLineWidth(g * 0.42)
            ctx.setLineJoin(.miter)
            func p(_ cx: CGFloat, _ cy: CGFloat) -> CGPoint { CGPoint(x: cx * gx, y: top + h - cy * g) }
            ctx.move(to: p(0, 0)); ctx.addLine(to: p(CGFloat(5 * n - 1), 0))
            let hook: [(CGFloat, CGFloat)] = [(0, 0), (0, 4), (4, 4), (4, 1), (1, 1), (1, 3), (3, 3), (3, 2), (2, 2)]
            for i in 0..<n {
                let ox = CGFloat(5 * i)
                ctx.move(to: p(ox + hook[0].0, hook[0].1))
                for q in hook.dropFirst() { ctx.addLine(to: p(ox + q.0, q.1)) }
            }
            ctx.strokePath()
        }
    }

    /// What sits in a border's corner square.
    private static func cornerMotif(_ id: String, in ctx: CGContext, box: CGRect) {
        let c = CGPoint(x: box.midX, y: box.midY)
        switch id {
        case "lianzhu":
            let r = box.width * 0.2
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        case "fangsheng":
            ctx.setLineWidth(box.width * 0.055)
            ctx.addPath(diamond(c, box.width * 0.3))
            let r = box.width * 0.06
            ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.strokePath()
        default:
            // A 回: a square spiral, on the same grid as the run.
            let g = box.width * 0.52 / 4, o = CGPoint(x: c.x - 2 * g, y: c.y - 2 * g)
            ctx.setLineWidth(g * 0.42)
            let pts: [(CGFloat, CGFloat)] = [(0, 4), (0, 0), (4, 0), (4, 4), (1, 4), (1, 1), (3, 1), (3, 3), (2, 3), (2, 2)]
            ctx.move(to: CGPoint(x: o.x + pts[0].0 * g, y: o.y + pts[0].1 * g))
            for q in pts.dropFirst() { ctx.addLine(to: CGPoint(x: o.x + q.0 * g, y: o.y + q.1 * g)) }
            ctx.strokePath()
        }
    }

    // MARK: 角花

    private static func corners(_ asset: DecorAsset, in ctx: CGContext, rect: CGRect, side s: CGFloat, color: UIColor) {
        let image = asset.file.flatMap { tinted($0, color, duo: asset.duo) }
        // Drawn once for the top left corner, mirrored for the others.
        for (i, origin) in [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)].enumerated() {
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: i % 2 == 0 ? 1 : -1, y: i < 2 ? 1 : -1)
            image?.draw(in: CGRect(x: 0, y: 0, width: s, height: s))
            ctx.restoreGState()
        }
    }

    // MARK: Pictures

    private static var tintCache: [String: UIImage] = [:]
    private static let tintLock = NSLock()

    /// A picture's mask filled with the colour.
    private static func tinted(_ file: String, _ color: UIColor, duo: Bool = false) -> UIImage? {
        let key = file + "|" + color.description
        tintLock.lock()
        if let kept = tintCache[key] { tintLock.unlock(); return kept }
        tintLock.unlock()
        guard let mask = DecorPictures.mask(file) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = mask.scale
        let accent = duo ? DecorPictures.mask(file + "-accent") : nil
        let image = UIGraphicsImageRenderer(size: mask.size, format: format).image { r in
            let all = CGRect(origin: .zero, size: mask.size)
            color.setFill()
            r.fill(all)
            mask.draw(in: all, blendMode: .destinationIn, alpha: 1)
            // The blue of the blue-and-gold papers, under the lines.
            if let accent {
                let layer = UIGraphicsImageRenderer(size: mask.size, format: format).image { a in
                    DecorTone.accent.setFill()
                    a.fill(all)
                    accent.draw(in: all, blendMode: .destinationIn, alpha: 1)
                }
                layer.draw(in: all, blendMode: .destinationOver, alpha: 1)
            }
        }
        tintLock.lock()
        tintCache[key] = image
        tintLock.unlock()
        return image
    }
}

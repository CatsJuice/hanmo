import SwiftUI
import simd

/// The name as the user's language has it. Names of papers, brushes, inks and the like are kept
/// in Chinese in the model (they go into saved files and settings) and looked up when shown.
func localized(_ name: String) -> String {
    String(localized: String.LocalizationValue(name))
}

// MARK: - Colour

struct RGB: Codable, Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r; self.g = g; self.b = b
    }

    init(_ color: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(Double(r), Double(g), Double(b))
    }

    var color: Color { Color(red: r, green: g, blue: b) }
    var vec: SIMD3<Float> { SIMD3(Float(r), Float(g), Float(b)) }

    /// Beer–Lambert absorbance of a full-strength layer of this colour over white.
    /// Ink on paper is rendered as `paper * exp(-absorbance * amount)`.
    var absorbance: SIMD3<Float> {
        SIMD3(-log(max(Float(r), 0.03)), -log(max(Float(g), 0.03)), -log(max(Float(b), 0.03)))
    }
}

// MARK: - Ink

struct InkColor: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var rgb: RGB

    var localizedName: String { localized(name) }

    static let presets: [InkColor] = [
        InkColor(id: "xuan", name: "玄墨", rgb: RGB(0.07, 0.065, 0.06)),
        InkColor(id: "songyan", name: "松烟", rgb: RGB(0.07, 0.085, 0.11)),
        InkColor(id: "zhusha", name: "朱砂", rgb: RGB(0.80, 0.17, 0.10)),
        InkColor(id: "huaqing", name: "花青", rgb: RGB(0.13, 0.25, 0.42)),
        InkColor(id: "zheshi", name: "赭石", rgb: RGB(0.52, 0.27, 0.14)),
        InkColor(id: "shilv", name: "石绿", rgb: RGB(0.16, 0.45, 0.36)),
        InkColor(id: "tenghuang", name: "藤黄", rgb: RGB(0.90, 0.68, 0.12)),
        gold,
    ]

    /// 泥金: gold powder in glue. It lies on the paper as a film of metal instead of dyeing it.
    static let gold = InkColor(id: "nijin", name: "泥金", rgb: RGB(0.83, 0.65, 0.20))
    /// What a unit of gold adds to the brush's `pigment`, which is how the hairs and the water
    /// show it.
    static let goldPigment = gold.rgb.absorbance
    var isGold: Bool { id == Self.gold.id }
}

struct InkSettings: Codable, Hashable {
    var color: InkColor = InkColor.presets[0]
    /// 0 = 很慢（久湿、洇得开） … 1 = 很快
    var drying: Double = 0.45
    /// 0 = 淡墨 … 1 = 浓墨
    var concentration: Double = 0.85

    /// Pigment strength of the ink in the pool (absorbance × concentration).
    var pigment: SIMD3<Float> {
        if color.isGold { return InkColor.goldPigment * metal }
        return color.rgb.absorbance * (0.04 * pow(27, Float(concentration)))
    }

    /// Gold in the ink: 0 for every ink but 泥金, about 1 for one ground thick.
    var metal: Float { color.isGold ? 0.35 + 0.75 * Float(concentration) : 0 }

    /// Water evaporation, units of water per second.
    var evaporation: Float { 0.04 * pow(50, Float(drying)) }
}

// MARK: - Paper

struct PaperKind: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var detail: String
    var tint: RGB
    var guide: RGB
    /// 0…1：吸水 / 洇墨程度
    var absorbency: Double
    /// 0…1：纸面粗糙度，影响飞白
    var grain: Double
    /// 0…1：行笔的涩感
    var friction: Double
    /// 可见纤维强度
    var fiber: Double
    /// 洒金
    var flecks: Double

    var localizedName: String { localized(name) }
    var localizedDetail: String { localized(detail) }

    static let presets: [PaperKind] = [
        PaperKind(id: "sheng", name: "生宣", detail: "吸水极强，墨分五色，易洇", tint: RGB(0.955, 0.945, 0.915),
                  guide: RGB(0.72, 0.2, 0.15), absorbency: 1.0, grain: 0.55, friction: 0.62, fiber: 0.7, flecks: 0),
        PaperKind(id: "banshu", name: "半熟宣", detail: "略洇，行笔顺而不滑", tint: RGB(0.95, 0.935, 0.895),
                  guide: RGB(0.72, 0.2, 0.15), absorbency: 0.42, grain: 0.42, friction: 0.45, fiber: 0.5, flecks: 0),
        PaperKind(id: "shu", name: "熟宣", detail: "不洇不走墨，线条清晰", tint: RGB(0.94, 0.925, 0.875),
                  guide: RGB(0.72, 0.2, 0.15), absorbency: 0.07, grain: 0.25, friction: 0.25, fiber: 0.3, flecks: 0),
        PaperKind(id: "maobian", name: "毛边纸", detail: "竹浆练习纸，涩而易出飞白", tint: RGB(0.90, 0.83, 0.64),
                  guide: RGB(0.70, 0.22, 0.14), absorbency: 0.6, grain: 0.8, friction: 0.8, fiber: 0.9, flecks: 0),
        PaperKind(id: "sajin", name: "洒金红宣", detail: "熟宣加工，喜庆题字", tint: RGB(0.74, 0.13, 0.10),
                  guide: RGB(0.93, 0.76, 0.36), absorbency: 0.1, grain: 0.3, friction: 0.3, fiber: 0.25, flecks: 1),
    ]

    static func find(_ id: String) -> PaperKind { presets.first { $0.id == id } ?? presets[0] }
}

struct PaperSize: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var widthCM: Double
    var heightCM: Double

    var localizedName: String { localized(name) }

    static let presets: [PaperSize] = [
        PaperSize(name: "小品", widthCM: 33, heightCM: 33),
        PaperSize(name: "四尺六开", widthCM: 46, heightCM: 34),
        PaperSize(name: "斗方", widthCM: 50, heightCM: 50),
        PaperSize(name: "四尺三开", widthCM: 69, heightCM: 46),
        PaperSize(name: "四尺四开", widthCM: 34, heightCM: 69),
        PaperSize(name: "条幅", widthCM: 34, heightCM: 100),
        PaperSize(name: "横披", widthCM: 100, heightCM: 34),
    ]
}

enum GuideStyle: String, Codable, CaseIterable, Identifiable {
    case none, grid, tian, mi, jiugong, huigong
    var id: String { rawValue }
    var name: String {
        switch self {
        case .none: "无"
        case .grid: "方格"
        case .tian: "田字格"
        case .mi: "米字格"
        case .jiugong: "九宫格"
        case .huigong: "回宫格"
        }
    }
    var localizedName: String { localized(name) }
    var shaderIndex: Float {
        switch self {
        case .none: 0
        case .grid: 1
        case .tian: 2
        case .mi: 3
        case .jiugong: 4
        case .huigong: 5
        }
    }
}

/// How the guide cells take up the sheet.
enum GuideFit: String, Codable, CaseIterable, Identifiable {
    /// The cells are stretched to fill the space inside the margin.
    case stretch
    /// The cells stay square; what is left over is shared out round the edge.
    case square
    var id: String { rawValue }
    var name: String {
        switch self {
        case .stretch: "拉伸铺满"
        case .square: "正方格"
        }
    }
}

struct GuideConfig: Codable, Hashable {
    var style: GuideStyle = .none
    var rows: Int = 4
    var cols: Int = 3
    /// 四周留白，占短边的比例
    var margin: Double = 0.06
    var fit: GuideFit = .stretch
    /// With square cells, as many rows as fit the sheet, and `rows` is not used.
    var autoRows: Bool = false
    /// 格间距 in centimetres.
    var gap: Double = 0

    static let countRange = 1...40
    static let marginRange = 0.0...0.25
    static let gapRange = 0.0...10.0

    init(style: GuideStyle = .none, rows: Int = 4, cols: Int = 3, margin: Double = 0.06,
         fit: GuideFit = .stretch, autoRows: Bool = false, gap: Double = 0) {
        self.style = style
        self.rows = rows
        self.cols = cols
        self.margin = margin
        self.fit = fit
        self.autoRows = autoRows
        self.gap = gap
    }

    // Works saved before square cells came in have only the first four.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = (try? c.decode(GuideStyle.self, forKey: .style)) ?? .none
        rows = try c.decodeIfPresent(Int.self, forKey: .rows) ?? 4
        cols = try c.decodeIfPresent(Int.self, forKey: .cols) ?? 3
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? 0.06
        fit = (try? c.decode(GuideFit.self, forKey: .fit)) ?? .stretch
        autoRows = try c.decodeIfPresent(Bool.self, forKey: .autoRows) ?? false
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 0
    }

    /// Where the cells lie on a sheet of this size, or nil if they would be too small to see.
    func layout(widthCM: Double, heightCM: Double) -> GuideLayout? {
        guard widthCM > 0, heightCM > 0, cols > 0, widthCM.isFinite, heightCM.isFinite else { return nil }
        let m = margin * min(widthCM, heightCM)
        let iw = widthCM - 2 * m, ih = heightCM - 2 * m
        guard iw > 0.2, ih > 0.2 else { return nil }
        let g = max(0, gap)
        var rows = max(1, self.rows)
        var cw = (iw - Double(cols - 1) * g) / Double(cols)
        guard cw > 0.2 else { return nil }
        var ch: Double
        switch fit {
        case .stretch:
            ch = (ih - Double(rows - 1) * g) / Double(rows)
        case .square:
            var s = cw
            if autoRows {
                let denom = s + g
                let rawRows = denom > 0 ? ((ih + g) / denom).rounded(.down) : 1
                rows = rawRows.isFinite ? Int(min(Double(Int.max / 2), max(0, rawRows))) : 1
                if rows < 1 {
                    rows = 1
                    s = min(cw, ih)
                }
            } else {
                s = min(cw, (ih - Double(rows - 1) * g) / Double(rows))
            }
            cw = s
            ch = s
        }
        guard cw > 0.2, ch > 0.2 else { return nil }
        let gw = Double(cols) * cw + Double(cols - 1) * g, gh = Double(rows) * ch + Double(rows - 1) * g
        return GuideLayout(rows: rows, cols: cols,
                           origin: SIMD2((widthCM - gw) / 2 / widthCM, (heightCM - gh) / 2 / heightCM),
                           cell: SIMD2(cw / widthCM, ch / heightCM),
                           gap: SIMD2(g / widthCM, g / heightCM),
                           cellCM: SIMD2(cw, ch))
    }
}

/// Where a sheet's guide cells lie, as fractions of the sheet's width and height.
struct GuideLayout: Hashable {
    var rows: Int
    var cols: Int
    /// The top left of the first cell.
    var origin: SIMD2<Double>
    /// One cell's size.
    var cell: SIMD2<Double>
    /// The space between two cells.
    var gap: SIMD2<Double>
    /// One cell's size in centimetres.
    var cellCM: SIMD2<Double>

    var pitch: SIMD2<Double> { cell + gap }

    /// The frame of the cell at this column and row, as fractions of the sheet.
    func rect(col: Int, row: Int) -> CGRect {
        CGRect(x: origin.x + Double(col) * pitch.x, y: origin.y + Double(row) * pitch.y, width: cell.x, height: cell.y)
    }

    /// The cell under a point given as fractions of the sheet, nil in a margin or a gap.
    func cell(at p: SIMD2<Double>) -> (col: Int, row: Int)? {
        guard pitch.x > 0, pitch.y > 0, p.x.isFinite, p.y.isFinite else { return nil }
        let q = (p - origin) / pitch
        guard q.x.isFinite, q.y.isFinite, abs(q.x) < 1e6, abs(q.y) < 1e6 else { return nil }
        let c = Int(q.x.rounded(.down)), r = Int(q.y.rounded(.down))
        guard c >= 0, r >= 0, c < cols, r < rows else { return nil }
        let inside = p - origin - SIMD2(Double(c), Double(r)) * pitch
        guard inside.x <= cell.x, inside.y <= cell.y else { return nil }
        return (c, r)
    }
}

/// A whole sheet as it is laid: paper, size and guides. What 常用纸样 keep.
struct SheetSpec: Codable, Hashable {
    var paperID: String = "sheng"
    var widthCM: Double = 46
    var heightCM: Double = 34
    var guide = GuideConfig(style: .mi, rows: 4, cols: 6, fit: .square, autoRows: true)
    /// 装饰 printed on the paper, under the ink.
    var decor: Decor?

    static let sizeRange = 10.0...300.0

    var paper: PaperKind { PaperKind.find(paperID) }
}

/// 常用纸样: a sheet the user keeps to lay again.
struct SheetPreset: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var spec: SheetSpec
    var createdAt = Date()
    /// When it was last renamed, for syncing.
    var changedAt = Date()

    var stamp: Date { changedAt }
}

// MARK: - Brush

struct BrushKind: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var detail: String
    /// 最大笔画宽度（厘米）
    var widthCM: Double
    /// 笔头出锋长度（厘米）
    var tuftCM: Double
    /// 0 = 硬（狼毫）… 1 = 软（羊毫）
    var softness: Double
    /// 蓄墨量系数
    var capacity: Double
    var hair: RGB
    var handle: RGB

    var localizedName: String { localized(name) }
    var localizedDetail: String { localized(detail) }

    static let presets: [BrushKind] = [
        BrushKind(id: "xiaokai", name: "小楷", detail: "狼毫 · 劲挺，宜小字", widthCM: 0.5, tuftCM: 2.4,
                  softness: 0.2, capacity: 0.8, hair: RGB(0.62, 0.42, 0.24), handle: RGB(0.78, 0.63, 0.38)),
        BrushKind(id: "zhongkai", name: "中楷", detail: "兼毫 · 刚柔相济", widthCM: 1.2, tuftCM: 3.6,
                  softness: 0.5, capacity: 1.0, hair: RGB(0.86, 0.78, 0.62), handle: RGB(0.70, 0.52, 0.30)),
        BrushKind(id: "dakai", name: "大楷", detail: "羊毫 · 柔软蓄墨", widthCM: 2.3, tuftCM: 4.8,
                  softness: 0.8, capacity: 1.2, hair: RGB(0.95, 0.93, 0.87), handle: RGB(0.42, 0.26, 0.15)),
        BrushKind(id: "dou", name: "斗笔", detail: "羊毫 · 榜书大字", widthCM: 4.5, tuftCM: 6.5,
                  softness: 0.9, capacity: 1.4, hair: RGB(0.96, 0.94, 0.88), handle: RGB(0.25, 0.16, 0.11)),
    ]
}

// MARK: - Copybook

/// 字帖: a picture laid on the sheet under the ink, to write over. The picture itself is kept
/// beside the work; this says where it lies. Keep in step with `Copybook` in packages/core.
struct Copybook: Codable, Hashable {
    /// Its centre on the sheet, as fractions of the sheet's width and height.
    var cx = 0.5
    var cy = 0.5
    /// Its width, as a fraction of the sheet's width.
    var width = 1.0
    /// The picture's height over its width.
    var aspect = 1.0
    /// Radians, clockwise as seen on the sheet.
    var rotation = 0.0
    /// 0 = cannot be seen … 1 = covers the paper.
    var opacity = 0.5
    var hidden: Bool?
    /// Changes whenever the picture does, so syncing knows whether to send it.
    var rev: String?

    static let widthRange = 0.05...8.0

    var isHidden: Bool { hidden ?? false }

    /// The width at which a picture of this shape lies whole on the sheet.
    static func fittingWidth(aspect: Double, sheetWidthCM: Double, sheetHeightCM: Double) -> Double {
        min(1, sheetHeightCM / sheetWidthCM / max(aspect, 1e-6))
    }

    /// A picture of the given pixel size laid whole on the middle of the sheet, as large as fits.
    static func fit(pixelWidth: Int, pixelHeight: Int, sheetWidthCM: Double, sheetHeightCM: Double) -> Copybook {
        let aspect = Double(pixelHeight) / Double(max(1, pixelWidth))
        return Copybook(width: fittingWidth(aspect: aspect, sheetWidthCM: sheetWidthCM, sheetHeightCM: sheetHeightCM),
                        aspect: aspect, rev: UUID().uuidString)
    }

    /// Kept where it can still be seen and got hold of.
    func clamped() -> Copybook {
        var c = self
        c.cx = min(1, max(0, cx))
        c.cy = min(1, max(0, cy))
        c.width = min(Self.widthRange.upperBound, max(Self.widthRange.lowerBound, width))
        // Within half a turn either way.
        let turn = 2 * Double.pi
        c.rotation = (rotation + .pi).truncatingRemainder(dividingBy: turn)
        if c.rotation < 0 { c.rotation += turn }
        c.rotation -= .pi
        c.opacity = min(1, max(0, opacity))
        return c
    }
}

/// 特效：雪, on a work: how big it falls (0…1) and how full the drifts had grown (0…1) when
/// the work was last put away, so that it is found again as it was left. The snow itself is
/// not kept: it lies where the strokes are, and is laid again from them.
struct SnowEffect: Codable, Hashable {
    var size = 0.45
    var fill: Double?
}

// MARK: - Artwork

struct Artwork: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var updatedAt = Date()
    var paperID: String = "sheng"
    var widthCM: Double = 46
    var heightCM: Double = 34
    var guide = GuideConfig()
    /// Simulation texture size the saved ink layer was written at.
    var inkWidth: Int = 0
    var inkHeight: Int = 0
    /// The folder this work is filed in; nil on the top level.
    var folderID: UUID?
    /// When anything about the work last changed, for deciding which copy is newer when the
    /// library is synced. Unlike `updatedAt` it also moves on a rename or a change of folder.
    var changedAt: Date? = Date()
    /// Changes whenever the ink is saved, so syncing knows whether the heavy files differ.
    var inkRev: String?
    /// Changes whenever `thumb.jpg` is saved (including snow or metadata-only thumbnail updates).
    var thumbRev: String?
    /// SHA-256 hex digests of companion files belonging to this metadata revision.
    var fileHashes: [String: String]?
    /// How the ink was written is on disk and can be played back from a blank sheet.
    var replayable: Bool?
    /// 字帖: where the picture to write over lies, if the work has one.
    var copybook: Copybook?
    /// 特效：雪 falls on the sheet. It shows in the work's thumbnail too.
    var snow: SnowEffect?
    /// 对联: this sheet is one of three that make one work.
    var couplet: CoupletPart?
    /// 装饰 of a sheet on its own; a couplet's is its spec's, the same on all its sheets.
    var decor: Decor?

    var paper: PaperKind { PaperKind.find(paperID) }
    /// The decoration printed on this sheet.
    var printedDecor: Decor? { couplet.map { $0.spec.decor } ?? decor }
    var stamp: Date { changedAt ?? updatedAt }
}

// MARK: - 对联

/// Which of a couplet's three sheets.
enum CoupletRole: String, Codable, CaseIterable, Identifiable {
    /// 横批, across the top.
    case banner
    /// 上联.
    case upper
    /// 下联.
    case lower
    var id: String { rawValue }
    var name: String {
        switch self {
        case .banner: "横批"
        case .upper: "上联"
        case .lower: "下联"
        }
    }
    var localizedName: String { localized(name) }
    /// The order they are written in and listed: 上联, 下联, 横批.
    var order: Int {
        switch self {
        case .upper: 0
        case .lower: 1
        case .banner: 2
        }
    }
}

/// How a couplet is made: how many characters, how large, and on what paper. Each sheet is laid
/// from it with one guide cell per character.
struct CoupletSpec: Codable, Hashable {
    /// Characters in each of 上联 and 下联.
    var chars = 7
    /// Characters in 横批.
    var bannerChars = 4
    /// The side of one character's cell.
    var cellCM = 22.0
    /// Between two characters.
    var gapCM = 2.0
    /// 横批 read from the right, with 上联 hung on the right (the old way); otherwise from the left,
    /// with 上联 on the left.
    var rightToLeft = true
    var paperID = "sajin"
    /// The guide drawn in each cell.
    var style: GuideStyle = .none
    /// 底纹、字底、边框、角花, printed on all three sheets.
    var decor: Decor? = .couplet
    /// 斗方: one character (a 福) on a square of this side stood on its corner, instead of the
    /// three sheets. Its size is all there is to choose.
    var squareCM: Double?

    var single: Bool { squareCM != nil }
    static let squareSizes: [Double] = [33, 40, 50, 60, 70]

    static let charsRange = 3...15
    static let bannerRange = 2...8
    static let cellRange = 6.0...40.0
    static let gapRange = 0.0...10.0

    /// Paper beside the characters, across a sheet.
    var sideCM: Double { cellCM * 0.22 }
    /// Paper above the first character and below the last.
    var endCM: Double { cellCM * 0.45 }

    /// The roles there are sheets for: a 斗方 has only one, kept as 上联.
    var roles: [CoupletRole] { single ? [.upper] : [.banner, .upper, .lower] }

    /// The sheet for one of the three.
    func sheet(_ role: CoupletRole) -> SheetSpec {
        if let side = squareCM {
            // The character upright in the middle of the diamond, in the square that fits inside it.
            let guide = GuideConfig(style: style, rows: 1, cols: 1, margin: 0.27, fit: .square, autoRows: false)
            return SheetSpec(paperID: paperID, widthCM: side, heightCM: side, guide: guide)
        }
        let n = role == .banner ? bannerChars : chars
        let long = Double(n) * cellCM + Double(n - 1) * gapCM + 2 * endCM
        let short = cellCM + 2 * sideCM
        let w = role == .banner ? long : short, h = role == .banner ? short : long
        // Square cells, centred: the margin sets the space either side, and the ends take the rest.
        let guide = GuideConfig(style: style, rows: role == .banner ? 1 : n, cols: role == .banner ? n : 1,
                                margin: sideCM / short, fit: .square, autoRows: false, gap: gapCM)
        return SheetSpec(paperID: paperID, widthCM: (w * 10).rounded() / 10, heightCM: (h * 10).rounded() / 10, guide: guide)
    }
}

/// One sheet of a couplet, as the work holding it knows it.
struct CoupletPart: Codable, Hashable {
    /// The same for all three sheets.
    var setID: UUID
    var role: CoupletRole
    var spec: CoupletSpec
}

/// Where a couplet's three sheets hang, in centimetres: 横批 across the top over the door, and
/// the two lines either side of it.
struct CoupletHanging {
    struct Place {
        var role: CoupletRole
        var rect: CGRect
    }
    var size: CGSize
    var places: [Place]
    /// The door between the two lines.
    var door: CGRect

    init(banner: CGSize, line: CGSize, rightToLeft: Bool) {
        // The banner spans the doorway from the outer edge of one line to that of the other. A
        // banner too short for that leaves the lines a narrow doorway, with the banner centred.
        let doorWidth = max(banner.width - 2 * line.width, line.width * 0.6)
        let width = max(2 * line.width + doorWidth, banner.width)
        let top = banner.height + line.width * 0.15
        let left = (width - 2 * line.width - doorWidth) / 2
        let leftRole: CoupletRole = rightToLeft ? .lower : .upper
        let rightRole: CoupletRole = rightToLeft ? .upper : .lower
        size = CGSize(width: width, height: top + line.height)
        door = CGRect(x: left + line.width, y: top, width: doorWidth, height: line.height)
        places = [
            Place(role: .banner, rect: CGRect(x: (width - banner.width) / 2, y: 0, width: banner.width, height: banner.height)),
            Place(role: leftRole, rect: CGRect(x: left, y: top, width: line.width, height: line.height)),
            Place(role: rightRole, rect: CGRect(x: left + line.width + doorWidth, y: top, width: line.width, height: line.height)),
        ]
    }

    init(_ spec: CoupletSpec) {
        let b = spec.sheet(.banner), l = spec.sheet(.upper)
        self.init(banner: CGSize(width: b.widthCM, height: b.heightCM), line: CGSize(width: l.widthCM, height: l.heightCM),
                  rightToLeft: spec.rightToLeft)
    }
}

/// A folder of works on the gallery's top level.
struct WorkFolder: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    /// When the folder was last renamed, for syncing.
    var changedAt: Date? = Date()

    var stamp: Date { changedAt ?? createdAt }
}

/// Simulation resolution for a sheet of the given physical size.
func simulationSize(widthCM: Double, heightCM: Double) -> (width: Int, height: Int, pxPerCM: Double) {
    let maxPixels = 4_200_000.0
    // A long, narrow sheet also keeps each side within what a texture may be.
    #if targetEnvironment(simulator)
    let maxSide = 8000.0
    #else
    let maxSide = 16000.0
    #endif
    let ppc = min(40, (maxPixels / (widthCM * heightCM)).squareRoot(), maxSide / max(widthCM, heightCM))
    return (Int((widthCM * ppc).rounded()), Int((heightCM * ppc).rounded()), ppc)
}

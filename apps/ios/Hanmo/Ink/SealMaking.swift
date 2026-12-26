import CoreText
import SwiftUI
import UIKit

// 制印: seals the hand has had cut for itself. The letters are set in seal script and cut into
// a face here on the device, the same way design/seal/make_faces.py cuts the ones the app
// comes with; what is kept is the face as a picture, so nothing that shows a seal afterward
// needs the font.

// MARK: - The seals that have been made

/// The seals the hand has made, kept from one sitting to the next.
@MainActor
final class SealShelf: ObservableObject {
    static let shared = SealShelf()

    @Published private(set) var made: [Seal] = []

    /// Where their faces are kept, and the list of them.
    nonisolated static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Seals", isDirectory: true)
    }
    private static var list: URL { folder.appendingPathComponent("seals.json") }

    private init() {
        guard let data = try? Data(contentsOf: Self.list),
              let kept = try? JSONDecoder().decode([Seal].self, from: data) else { return }
        // A seal whose face has gone is no seal.
        made = kept.filter { FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent("\($0.id).png").path) }
    }

    /// Keeps a face that has just been cut, and gives back the seal it makes: nil if it could
    /// not be kept, and then nothing of it is left behind.
    func add(text: String, white: Bool, cut: SealCarver.Cut) -> Seal? {
        guard let png = SealPrint(width: cut.width, height: cut.height, cover: cut.mask).png else { return nil }
        let seal = Seal(id: "made-" + UUID().uuidString.lowercased(), text: text, white: white, made: true)
        let face = Self.folder.appendingPathComponent("\(seal.id).png")
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try png.write(to: face, options: .atomic)
            // The list first: a seal is on the shelf only once the list that names it is written.
            try write(made + [seal])
        } catch {
            try? FileManager.default.removeItem(at: face)
            return nil
        }
        made.append(seal)
        return seal
    }

    func remove(_ seal: Seal) {
        guard seal.made else { return }
        let left = made.filter { $0.id != seal.id }
        // If the list cannot be written the seal stays, face and all.
        guard (try? write(left)) != nil else { return }
        made = left
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent("\(seal.id).png"))
        SealFaces.forget(seal)
    }

    private func write(_ seals: [Seal]) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(seals).write(to: Self.list, options: .atomic)
    }
}

// MARK: - The script

/// A font to hand from one task to another: it is never changed once it is made.
struct SealFontBox: @unchecked Sendable {
    let font: CTFont
}

struct SealFontMissing: LocalizedError {
    var errorDescription: String? { String(localized: "没有取到这种字体。") }
}

/// Where a font for cutting seals comes from. The app does not carry them: each is fetched
/// the first time a seal is to be cut in it. What fetches it stands behind this, so it can be
/// changed for another way of fetching, or another font.
protocol SealFontSource: Sendable {
    /// The font, at any size; fetching it first if it is not yet here. `progress` is told how
    /// far the fetching has got, 0…1. Asked again while it is being fetched, it waits for the
    /// same fetching.
    func font(progress: @escaping @Sendable (Double) -> Void) async throws -> SealFontBox
}

/// A font that is one of the app's on-demand resources, which the store keeps and hands over
/// when asked.
actor OnDemandSealFont: SealFontSource {
    let tag: String
    let file: String
    let kind: String
    /// Held for as long as the font is in use: the system may take the file back once it is let go.
    private var request: NSBundleResourceRequest?
    /// The fetching, under way or done.
    private var fetching: Task<SealFontBox, Error>?

    init(tag: String, file: String, kind: String) {
        self.tag = tag
        self.file = file
        self.kind = kind
    }

    func font(progress: @escaping @Sendable (Double) -> Void) async throws -> SealFontBox {
        if let fetching { return try await fetching.value }
        let task = Task { try await load(progress: progress) }
        fetching = task
        do {
            return try await task.value
        } catch {
            // It may be asked for again.
            if fetching == task { fetching = nil }
            throw error
        }
    }

    private func load(progress: @escaping @Sendable (Double) -> Void) async throws -> SealFontBox {
        let request = NSBundleResourceRequest(tags: [tag])
        request.loadingPriority = NSBundleResourceRequestLoadingPriorityUrgent
        let watch = request.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.beginAccessingResources()
        guard let url = request.bundle.url(forResource: file, withExtension: kind),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let first = descriptors.first else {
            request.endAccessingResources()
            throw SealFontMissing()
        }
        self.request = request
        return SealFontBox(font: CTFontCreateWithFontDescriptor(first, 400, nil))
    }
}

/// One of the system's own fonts. Some of them are not on the device until they are asked
/// for, and then the system fetches them from Apple.
actor SystemSealFont: SealFontSource {
    /// Its PostScript name.
    let name: String
    private var fetching: Task<SealFontBox, Error>?

    init(name: String) { self.name = name }

    func font(progress: @escaping @Sendable (Double) -> Void) async throws -> SealFontBox {
        if let fetching { return try await fetching.value }
        let name = name
        let task = Task<SealFontBox, Error> {
            if Self.present(name) == nil { try await Self.fetch(name, progress: progress) }
            guard let font = Self.present(name) else { throw SealFontMissing() }
            return SealFontBox(font: font)
        }
        fetching = task
        do {
            return try await task.value
        } catch {
            if fetching == task { fetching = nil }
            throw error
        }
    }

    /// The font, if it is on the device: asked for by a name it does not have, the system
    /// hands over another.
    private static func present(_ name: String) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, 400, nil)
        return (CTFontCopyPostScriptName(font) as String) == name ? font : nil
    }

    /// Answers once, whichever of the ways the fetching can end comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var resume: CheckedContinuation<Void, Error>?
        init(_ resume: CheckedContinuation<Void, Error>) { self.resume = resume }
        func end(_ result: Result<Void, Error>) {
            lock.lock()
            let resume = resume
            self.resume = nil
            lock.unlock()
            resume?.resume(with: result)
        }
    }

    private static func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let wanted = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name] as CFDictionary)
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            let once = Once(resume)
            let began = CTFontDescriptorMatchFontDescriptorsWithProgressHandler([wanted] as CFArray, nil) { state, info in
                switch state {
                case .downloading:
                    if let share = (info as NSDictionary)[kCTFontDescriptorMatchingPercentage] as? Double { progress(share / 100) }
                case .didFailWithError:
                    once.end(.failure(SealFontMissing()))
                case .didFinish:
                    once.end(.success(()))
                default:
                    break
                }
                return true
            }
            // It could not so much as begin: nothing will be heard from it.
            if !began { once.end(.failure(SealFontMissing())) }
        }
    }
}

/// The scripts a seal can be cut in.
enum SealScript: String, CaseIterable, Identifiable {
    /// 小篆, in 崇羲篆體.
    case small
    /// 隶书, 楷书, 宋体 and 行楷, in the system's own fonts.
    case clerical, regular, song, running
    var id: String { rawValue }

    private static let sources: [SealScript: any SealFontSource] = [
        .small: OnDemandSealFont(tag: "seal-font-chongxi", file: "chongxi_seal", kind: "otf"),
        .clerical: SystemSealFont(name: "STLibianSC-Regular"),
        .regular: SystemSealFont(name: "STKaitiSC-Bold"),
        .song: SystemSealFont(name: "STSongti-SC-Bold"),
        .running: SystemSealFont(name: "STXingkaiSC-Bold"),
    ]
    var source: any SealFontSource { Self.sources[self]! }

    /// Where 崇羲篆體 says whose it is and on what terms it may be used.
    static let creditURL = URL(string: "https://xiaoxue.iis.sinica.edu.tw/chongxi/copyright.htm")!

    var name: LocalizedStringKey {
        switch self {
        case .small: "篆书"
        case .clerical: "隶书"
        case .regular: "楷书"
        case .song: "宋体"
        case .running: "行楷"
        }
    }

    /// It has only the full forms of the letters, so the short forms are turned to them.
    var fullFormsOnly: Bool { self == .small }

    /// How far a letter may be pulled out of its own shape to fill its place on the stone.
    /// Seal script is fitted to the stone; a written hand is left much as it was written.
    var stretch: CGFloat { self == .small ? 1.6 : 1.12 }
}

// MARK: - Cutting a face

enum SealCarver {
    /// The long side of a face, in pixels.
    static let side = 512
    /// The most letters a face takes.
    static let most = 4

    struct Cut {
        let width: Int
        let height: Int
        /// 255 where the stone stands.
        let mask: [UInt8]

        /// The same as a picture, white where the stone stands.
        var image: UIImage? {
            guard let provider = CGDataProvider(data: Data(mask) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
            return UIImage(cgImage: image)
        }
    }

    /// What was typed, without its spaces.
    static func plain(_ typed: String) -> String {
        typed.filter { !$0.isWhitespace && !$0.isNewline }
    }

    /// The letters as a seal has them. A script that has only the full forms has the short
    /// forms turned to them, unless told to leave them: turning them also changes letters that
    /// were meant as typed (范 the surname is not 範).
    static func letters(_ typed: String, in script: SealScript, turning: Bool = true) -> [Character] {
        // One letter, one character: an accent typed apart is joined to its letter.
        let plain = plain(typed).precomposedStringWithCanonicalMapping
        guard script.fullFormsOnly, turning else { return Array(plain.prefix(most)) }
        let full = plain.applyingTransform(StringTransform(rawValue: "Hans-Hant"), reverse: false) ?? plain
        return Array(full.prefix(most))
    }

    /// Those of the letters the font has no form for.
    static func missing(_ letters: [Character], in font: CTFont) -> [Character] {
        letters.filter { glyph($0, in: font) == nil }
    }

    private static func glyph(_ letter: Character, in font: CTFont) -> CGGlyph? {
        // A letter made of several marks would take several forms, and only one is cut.
        guard letter.unicodeScalars.count == 1 else { return nil }
        let units = Array(String(letter).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), glyphs[0] != 0 else { return nil }
        return glyphs[0]
    }

    /// How many letters stand in each column, the columns from right to left as they are read.
    static func columns(of count: Int, tall: Bool) -> [Int] {
        if tall { return [count] }
        switch count {
        case 1: return [1]
        case 2: return [1, 1]
        case 3: return [1, 2]
        default: return [2, 2]
        }
    }

    /// Cuts the letters into a face: square, or twice as high as it is wide. 白文 has the
    /// letters cut in, so they print white in a red field; otherwise the field is cut away and
    /// the letters stand, inside a rim.
    static func carve(_ letters: [Character], white: Bool, tall: Bool, font: CTFont, stretch: CGFloat = 1.6) -> Cut? {
        guard !letters.isEmpty, letters.count <= most else { return nil }
        let S = CGFloat(side)
        let w = tall ? side / 2 : side, h = side
        var bytes = [UInt8](repeating: 0, count: w * h)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // From the top left, as the face is read.
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            let pad = S * (white ? 0.085 : 0.075), gap = S * 0.022
            let cols = columns(of: letters.count, tall: tall)
            let cw = (CGFloat(w) - 2 * pad) / CGFloat(cols.count)
            var next = 0
            for (c, rows) in cols.enumerated() {
                let ch = (CGFloat(h) - 2 * pad) / CGFloat(rows)
                for r in 0..<rows where next < letters.count {
                    defer { next += 1 }
                    guard let g = glyph(letters[next], in: font), let path = CTFontCreatePathForGlyph(font, g, nil) else { continue }
                    let box = path.boundingBoxOfPath
                    guard box.width > 0, box.height > 0 else { continue }
                    // It fills its cell, as a carver fits a letter to the stone, but is never
                    // pulled further out of its own shape than the script bears.
                    var sx = (cw - 2 * gap) / box.width, sy = (ch - 2 * gap) / box.height
                    if sx > sy * stretch { sx = sy * stretch } else if sy > sx * stretch { sy = sx * stretch }
                    let gw = box.width * sx, gh = box.height * sy
                    let x = pad + CGFloat(cols.count - 1 - c) * cw + (cw - gw) / 2
                    let y = pad + CGFloat(r) * ch + (ch - gh) / 2
                    var t = CGAffineTransform(a: sx, b: 0, c: 0, d: -sy, tx: x - box.minX * sx, ty: y + box.maxY * sy)
                    if let placed = path.copy(using: &t) {
                        ctx.addPath(placed)
                        ctx.fillPath()
                    }
                }
            }
            if !white {
                let rim = (S * 0.035).rounded()
                ctx.setStrokeColor(gray: 1, alpha: 1)
                ctx.setLineWidth(rim)
                ctx.stroke(CGRect(x: rim / 2, y: rim / 2, width: CGFloat(w) - rim, height: CGFloat(h) - rim))
            }
            return true
        }
        guard drawn else { return nil }
        if white { for i in bytes.indices { bytes[i] = 255 - bytes[i] } }
        // The knife leaves nothing square: every corner is rounded a little.
        bytes = SealFace.blurred(bytes, width: w, height: h, radius: max(1, side / 256)).map { $0 > 118 ? 255 : 0 }
        // And the edge is chipped, the same way for the same letters.
        var rnd = Chance(seed: letters.reduce(UInt64(white ? 7 : 11)) { $0 &* 1_000_003 &+ UInt64($1.unicodeScalars.first?.value ?? 0) })
        // As many chips to a length of edge whatever the shape.
        for _ in 0..<(26 * (w + h) / (2 * side)) {
            let edge = Int(rnd.next() * 4), along = rnd.next()
            let r = (0.006 + 0.016 * rnd.next()) * Double(side)
            let cx = [along * Double(w), along * Double(w), 0, Double(w)][min(edge, 3)]
            let cy = [0, Double(h), along * Double(h), along * Double(h)][min(edge, 3)]
            let ry = r * 0.7
            for y in max(0, Int(cy - ry))...min(h - 1, Int(cy + ry)) {
                for x in max(0, Int(cx - r))...min(w - 1, Int(cx + r)) {
                    let dx = (Double(x) - cx) / r, dy = (Double(y) - cy) / ry
                    if dx * dx + dy * dy <= 1 { bytes[y * w + x] = 0 }
                }
            }
        }
        // The stone's own corners are round.
        let corner = Int(Double(side) * 0.03)
        for y in 0..<corner {
            for x in 0..<corner {
                let dx = Double(corner - x), dy = Double(corner - y)
                guard dx * dx + dy * dy > Double(corner * corner) else { continue }
                bytes[y * w + x] = 0
                bytes[y * w + (w - 1 - x)] = 0
                bytes[(h - 1 - y) * w + x] = 0
                bytes[(h - 1 - y) * w + (w - 1 - x)] = 0
            }
        }
        return Cut(width: w, height: h, mask: SealFace.blurred(bytes, width: w, height: h, radius: 1))
    }

    /// Numbers 0…1 that come the same every time from the same seed.
    private struct Chance {
        var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) / Double(1 << 53)
        }
    }
}

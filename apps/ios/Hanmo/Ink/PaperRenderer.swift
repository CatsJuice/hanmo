import Metal
import QuartzCore
import UIKit
import simd

/// One brush footprint. Layout must match `Stamp` in Paper.metal.
struct StampInstance {
    var tipRoot: SIMD4<Float>
    var radii: SIMD4<Float>
    var pigment: SIMD4<Float>
    var misc: SIMD4<Float>
    var extra = SIMD4<Float>()
}

private struct PaperGenUniforms { var a: SIMD4<Float> }
private struct StepUniforms { var a: SIMD4<Float>; var b: SIMD4<Float> }
private struct EraseUniforms { var seg: SIMD4<Float>; var p: SIMD4<Float> }
private struct SealUniforms { var rect: SIMD4<Float>; var turn: SIMD4<Float>; var pigment: SIMD4<Float> }
private struct CompositeUniforms {
    var rect: SIMD4<Float>
    var tint: SIMD4<Float>
    var guide: SIMD4<Float>
    var guideColor: SIMD4<Float>
    var hover: SIMD4<Float>
    var misc: SIMD4<Float>
    var copy: SIMD4<Float>
    var copy2: SIMD4<Float>
    var fineBounds: SIMD4<Float>
    var strokeBounds: SIMD4<Float>
    var guideGrid: SIMD4<Float>
    var guideGap: SIMD4<Float>
    var gold: SIMD4<Float>
}

/// Owns the ink/water textures of one sheet and runs the simulation on them.
final class PaperRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue

    private let stampPSO: MTLRenderPipelineState
    private let layerPSO: MTLRenderPipelineState
    private let transferPSO: MTLRenderPipelineState
    private let wetStepPSO: MTLComputePipelineState?
    private let stepPSO: MTLRenderPipelineState
    private let genPSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let finePSO: MTLRenderPipelineState
    private let mergePSO: MTLRenderPipelineState
    private let coverPSO: MTLRenderPipelineState
    private let coverFinePSO: MTLRenderPipelineState
    private let dropAlphaPSO: MTLRenderPipelineState
    private let copyPSO: MTLRenderPipelineState
    private let erasePSO: MTLRenderPipelineState
    private let eraseFinePSO: MTLRenderPipelineState
    /// 印章: takes the ink under a seal's print off the sheet, and lays the paste in the detail layer.
    private let sealCoverPSO: MTLRenderPipelineState?
    private let sealFinePSO: MTLRenderPipelineState?
    /// Reads how much ink covers the sheet, coarsely, for whatever lies on the strokes (snow).
    private let sensePSO: MTLRenderPipelineState?
    private let sampler: MTLSamplerState
    /// For the copybook's picture, shown far smaller than it is stored more often than not.
    private let mipSampler: MTLSamplerState
    /// 字帖: where the picture to write over lies. Shown once its picture is set too.
    var copybook: Copybook?
    private var copyTex: MTLTexture?
    var hasCopybookImage: Bool { copyTex != nil }

    private(set) var width = 0
    private(set) var height = 0
    private var wet: [MTLTexture] = []
    private var dry: [MTLTexture] = []
    private var paperTex: MTLTexture?
    /// The stroke in progress (max-blended) and the part of it already put on the sheet.
    private var layer: MTLTexture?
    private var layerDone: MTLTexture?
    private var cur = 0

    typealias Box = (x0: Int, y0: Int, x1: Int, y1: Int)
    private static func union(_ a: Box?, _ b: Box) -> Box {
        guard let a else { return b }
        return (min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1))
    }

    // The simulation is too coarse to show a small brush at life size, and making it finer would
    // cost memory by the square and slow the ink's spread. So the pigment that fixes where the
    // hairs touch is kept apart, at the resolution of the screen: `fine` for finished strokes,
    // `fineStroke` (max-blended) for the one being written. Only the part that travels with the
    // water goes through the simulation, and that part is soft by nature.
    private var fine: MTLTexture?
    private var fineStroke: MTLTexture?
    private(set) var fineWidth = 0
    private(set) var fineHeight = 0
    /// Detail px per sim px.
    private var fineScale: Float = 1
    /// Share of the pigment that fixes where it lands.
    private let fixedShare: Float = 0.72
    /// Part of `fineStroke` written to since it was last folded into `fine`.
    private var fineBox: Box?
    /// Part of `fine` that may hold ink.
    private var fineContent: Box?
    /// `fine` as it was before a whole-sheet step, kept until that step is filed.
    private var pendingFine: (box: Box, tex: MTLTexture)?
    /// 泥金: there may be gold on the sheet, and the stroke not yet folded in has some.
    private var hasGold = false
    private var strokeGold = false

    /// What one history step puts back: the sheet as it was, inside the area the step touched.
    private struct UndoEntry {
        var x: Int, y: Int, w: Int, h: Int
        var wet: MTLTexture, dry: MTLTexture
        var fineBox: Box?
        var fine: MTLTexture?
        /// The caller's name for the step, handed back when it is undone or redone.
        var tag = 0
        var bytes: Int {
            var n = w * h * 16
            if let b = fineBox { n += (b.x1 - b.x0) * (b.y1 - b.y0) * 8 }
            return n
        }
    }
    private var undoStack: [UndoEntry] = []
    private var redoStack: [UndoEntry] = []
    private var undoBytes = 0
    private let maxUndoSteps = 200
    private let undoBudget = 480 << 20
    /// The sheet as it was when the step in progress began.
    private var base: (wet: MTLTexture, dry: MTLTexture)?
    // Tiles that may differ from the previous stroke-start snapshot.
    private var baseDirtyTiles: [Bool] = []
    private var stepOpen = false
    private var stepBox: Box?
    private var stepTag = 0

    /// The sheet in tiles, each with the time until which it may still hold water (0 = dry).
    /// The simulation only runs in the wet ones, so a page of writing costs what the last few
    /// strokes cost, not the whole sheet.
    private let tileSize = 96
    private var tilesX = 0
    private var tilesY = 0
    private var tileUntil: [CFTimeInterval] = []
    // One word per 16×16 group. The GPU expands this footprint when water
    // reaches a group edge, so untouched parts of a wet tile cost no texel I/O.
    private var inkGroups: MTLBuffer?
    private var groupsWide: Int { (width + 15) / 16 }
    private var liveCount = 0
    private var simClock: Double = 0
    /// 120 steps a second: half the passes of 240 for ink that looks the same.
    private let stepDT: Double = Perf.step240 ? 1.0 / 240.0 : 1.0 / 120.0
    /// The flow per step was tuned at 240 steps a second; a longer step carries that much more.
    private var stepScale: Float { Float(stepDT * 240) }
    /// A slow frame catches up by at most a thirtieth of a second of steps.
    private var maxSteps: Int { Int((8.0 / 240.0 / stepDT).rounded()) }

    var paper = PaperKind.presets[0]
    var guide = GuideConfig()
    /// Simulation pixels to the centimetre, for guides measured in centimetres.
    var pxPerCM: Float = 40
    /// Where the guide cells lie, nil without guides.
    var guideLayout: GuideLayout? {
        guard guide.style != .none, width > 0, height > 0, pxPerCM > 0 else { return nil }
        return guide.layout(widthCM: Double(Float(width) / pxPerCM), heightCM: Double(Float(height) / pxPerCM))
    }
    /// Water evaporation per second.
    var evaporation: Float = 0.25
    /// Brush-tip hover shadow: uv.xy, height, strength.
    var hover = SIMD4<Float>(repeating: 0)

    var canUndo: Bool { (stepOpen && stepBox != nil) || !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isWet: Bool { liveCount > 0 }

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        func pipeline(_ vertex: String, _ fragment: String, _ formats: [MTLPixelFormat], additive: Bool = false, maximum: Bool = false, fading: Bool = false,
                      covering: Bool = false, droppingAlpha: Bool = false, over: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            for (i, format) in formats.enumerated() {
                let a = d.colorAttachments[i]!
                a.pixelFormat = format
                if additive || maximum {
                    a.isBlendingEnabled = true
                    if maximum {
                        a.rgbBlendOperation = .max
                        a.alphaBlendOperation = .max
                    }
                    a.sourceRGBBlendFactor = .one
                    a.destinationRGBBlendFactor = .one
                    a.sourceAlphaBlendFactor = .one
                    a.destinationAlphaBlendFactor = .one
                }
                if fading {
                    // What is there, times one minus the alpha drawn.
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .zero
                    a.sourceAlphaBlendFactor = .zero
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                if covering {
                    // The same for the colour alone: water and gold, both in alpha, are left.
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .zero
                    a.sourceAlphaBlendFactor = .zero
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.destinationAlphaBlendFactor = .one
                }
                if over {
                    // The colour drawn, over what is there less the alpha drawn; alpha only fades.
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .one
                    a.sourceAlphaBlendFactor = .zero
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                if droppingAlpha {
                    // The smaller of the two alphas; the colour as it is.
                    a.isBlendingEnabled = true
                    a.alphaBlendOperation = .min
                    a.sourceRGBBlendFactor = .one
                    a.destinationRGBBlendFactor = .one
                }
            }
            do {
                return try device.makeRenderPipelineState(descriptor: d)
            } catch {
                print("Pipeline \(fragment) failed: \(error)")
                return nil
            }
        }

        wetStepPSO = library.makeFunction(name: "wet_tile_step").flatMap {
            try? device.makeComputePipelineState(function: $0)
        }
        guard let stamp = pipeline("stamp_vert", "stamp_frag", [.rgba16Float, .rgba16Float], additive: true),
              let layerP = pipeline("stamp_vert", "stamp_layer_frag", [.rgba16Float], maximum: true),
              let transfer = pipeline("fs_vert", "transfer_frag", [.rgba16Float, .rgba16Float], additive: true),
              let step = pipeline("fs_vert", "step_frag", [.rgba16Float, .rgba16Float]),
              let gen = pipeline("fs_vert", "papergen_frag", [.rgba8Unorm]),
              let comp = pipeline("fs_vert", "composite_frag", [.bgra8Unorm]),
              let fineP = pipeline("stamp_vert", "stamp_fine_frag", [.rgba16Float], maximum: true),
              let merge = pipeline("fs_vert", "fold_frag", [.rgba16Float], additive: true),
              let cover = pipeline("fs_vert", "cover_frag", [.rgba16Float, .rgba16Float], covering: true),
              let coverFine = pipeline("fs_vert", "cover_fine_frag", [.rgba16Float], covering: true),
              let dropAlpha = pipeline("fs_vert", "nothing_frag", [.rgba16Float], droppingAlpha: true),
              let copy = pipeline("fs_vert", "copy_frag", [.rgba16Float]),
              let erase = pipeline("fs_vert", "erase_frag", [.rgba16Float, .rgba16Float], fading: true),
              let eraseFine = pipeline("fs_vert", "erase_fine_frag", [.rgba16Float], fading: true) else { return nil }
        sensePSO = pipeline("snow_fs_vert", "snow_sense_frag", [.r8Unorm])
        sealCoverPSO = pipeline("fs_vert", "seal_cover_frag", [.rgba16Float, .rgba16Float], fading: true)
        sealFinePSO = pipeline("fs_vert", "seal_fine_frag", [.rgba16Float], over: true)
        erasePSO = erase
        eraseFinePSO = eraseFine
        finePSO = fineP
        mergePSO = merge
        coverPSO = cover
        coverFinePSO = coverFine
        dropAlphaPSO = dropAlpha
        copyPSO = copy
        stampPSO = stamp
        layerPSO = layerP
        transferPSO = transfer
        stepPSO = step
        genPSO = gen
        compositePSO = comp

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
        self.sampler = sampler
        sd.mipFilter = .linear
        guard let mipSampler = device.makeSamplerState(descriptor: sd) else { return nil }
        self.mipSampler = mipSampler
    }

    // MARK: Copybook

    /// The copybook's picture, or nil to take it away. It outlives the sheet.
    func setCopybookImage(_ image: UIImage?) {
        copyTex = nil
        guard let cg = image?.cgImage else { return }
        copyTex = imageTexture(cg, maxSide: 2400)
    }

    // MARK: Decoration

    /// 装饰: printed on the paper, under the guides, the copybook and the ink. Covers the sheet.
    private var decorTex: MTLTexture?
    /// A 斗方: only the square stood on its corner inside the sheet is paper.
    var diamond = false
    func setDecorImage(_ image: UIImage?) {
        decorTex = image?.cgImage.flatMap { imageTexture($0, maxSide: 8192) }
    }

    /// A premultiplied, mipmapped texture of a picture, no more than `maxSide` along either side.
    private func imageTexture(_ cg: CGImage, maxSide: Int) -> MTLTexture? {
        let side = max(cg.width, cg.height)
        let k = min(1, Double(maxSide) / Double(max(1, side)))
        let w = max(1, Int((Double(cg.width) * k).rounded())), h = max(1, Int((Double(cg.height) * k).rounded()))
        // Premultiplied RGBA, top row first, in the screen's own colours.
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let bytes = ctx.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        d.usage = [.shaderRead, .renderTarget]
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: ctx.bytesPerRow)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
        }
        return tex
    }

    // MARK: Sheet setup

    private func makeTexture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, storage: MTLStorageMode = .shared, writable: Bool = false) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        if writable { d.usage.insert(.shaderWrite) }
        d.storageMode = storage
        return device.makeTexture(descriptor: d)!
    }

    /// Lays out a fresh, blank sheet. `detail` is how many times finer than the simulation the
    /// crisp layer should be (the screen's own resolution, memory allowing).
    func resize(width w: Int, height h: Int, detail: Float = 1) {
        width = w
        height = h
        // 16 Mpx of RGBA16F is 128 MB, and there are two such textures.
        let cap = (16_000_000 / Float(max(1, w * h))).squareRoot()
        // Nor longer on a side than a texture may be: a couplet's lines run nearly two metres.
        #if targetEnvironment(simulator)
        let maxSide: Float = 8192
        #else
        let maxSide: Float = device.supportsFamily(.apple3) ? 16384 : 8192
        #endif
        let sideCap = maxSide / Float(max(w, h))
        fineScale = max(1, min(detail, cap, sideCap))
        fineWidth = Int((Float(w) * fineScale).rounded())
        fineHeight = Int((Float(h) * fineScale).rounded())
        fine = makeTexture(.rgba16Float, fineWidth, fineHeight)
        fineStroke = makeTexture(.rgba16Float, fineWidth, fineHeight)
        fineBox = nil
        fineContent = nil
        pendingFine = nil
        redoStack = []
        wet = (0..<2).map { _ in makeTexture(.rgba16Float, w, h, storage: .private, writable: true) }
        dry = (0..<2).map { _ in makeTexture(.rgba16Float, w, h, writable: true) }
        paperTex = makeTexture(.rgba8Unorm, w, h)
        layer = makeTexture(.rgba16Float, w, h)
        layerDone = makeTexture(.rgba16Float, w, h)
        undoStack = []
        undoBytes = 0
        base = nil
        stepOpen = false
        stepBox = nil
        cur = 0
        tilesX = (w + tileSize - 1) / tileSize
        tilesY = (h + tileSize - 1) / tileSize
        tileUntil = Array(repeating: 0, count: tilesX * tilesY)
        baseDirtyTiles = Array(repeating: true, count: tileUntil.count)
        inkGroups = device.makeBuffer(length: groupsWide * ((h + 15) / 16) * 4, options: .storageModePrivate)
        liveCount = 0
        clear()
        regeneratePaper()
    }

    func clear() {
        guard let cb = queue.makeCommandBuffer() else { return }
        for i in 0..<wet.count {
            let rp = MTLRenderPassDescriptor()
            for (slot, tex) in [wet[i], dry[i]].enumerated() {
                rp.colorAttachments[slot].texture = tex
                rp.colorAttachments[slot].loadAction = .clear
                rp.colorAttachments[slot].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                rp.colorAttachments[slot].storeAction = .store
            }
            cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
        for tex in [fine, fineStroke].compactMap({ $0 }) { encodeClear(tex, into: cb) }
        if let inkGroups, let blit = cb.makeBlitCommandEncoder() {
            blit.fill(buffer: inkGroups, range: 0..<inkGroups.length, value: 0)
            blit.endEncoding()
        } else {
            inkGroups = nil
        }

        fineBox = nil
        fineContent = nil
        hasGold = false
        strokeGold = false
        cb.commit()
        cb.waitUntilCompleted()
        baseDirtyTiles = Array(repeating: true, count: tileUntil.count)
        for i in tileUntil.indices { tileUntil[i] = 0 }
        liveCount = 0
    }

    private func tileRect(_ tx0: Int, _ ty: Int, _ tx1: Int) -> Box {
        (tx0 * tileSize, ty * tileSize, min(width, tx1 * tileSize), min(height, (ty + 1) * tileSize))
    }

    /// Also wake the one-pixel perimeter: new water can cross a group boundary
    /// on the very first simulation step after a stamp or a history restore.
    private func markInkGroups(_ blit: MTLBlitCommandEncoder, _ box: Box) {
        guard let inkGroups else { return }
        let x0 = max(0, box.x0 - 1) / 16, x1 = min(width - 1, box.x1) / 16
        let y0 = max(0, box.y0 - 1) / 16, y1 = min(height - 1, box.y1) / 16
        for y in y0...y1 {
            let start = (y * groupsWide + x0) * 4
            blit.fill(buffer: inkGroups, range: start..<(start + (x1 - x0 + 1) * 4), value: 1)
        }
    }

    /// Keeps the tiles under `box` simulating until `until`.
    private func markLive(_ box: Box, until: CFTimeInterval) {
        guard tilesX > 0, box.x1 > box.x0, box.y1 > box.y0 else { return }
        if liveCount == 0 { simClock = 0 }
        let tx0 = max(0, box.x0 / tileSize), ty0 = max(0, box.y0 / tileSize)
        let tx1 = min(tilesX - 1, (box.x1 - 1) / tileSize), ty1 = min(tilesY - 1, (box.y1 - 1) / tileSize)
        guard tx1 >= tx0, ty1 >= ty0 else { return }
        for ty in ty0...ty1 {
            for tx in tx0...tx1 {
                let i = ty * tilesX + tx
                baseDirtyTiles[i] = true
                if tileUntil[i] == 0 { liveCount += 1 }
                tileUntil[i] = max(tileUntil[i], until)
            }
        }
    }

    /// The wet tiles, as one rectangle per run along each row.
    /// Tiles that dried out in the last simulation call; they want one last redraw.
    private(set) var retiredRects: [Box] = []
    var wetRects: [Box] { liveRects() }

    private func liveRects() -> [Box] {
        var rects: [Box] = []
        for ty in 0..<tilesY {
            var tx = 0
            while tx < tilesX {
                guard tileUntil[ty * tilesX + tx] > 0 else {
                    tx += 1
                    continue
                }
                let start = tx
                while tx < tilesX, tileUntil[ty * tilesX + tx] > 0 { tx += 1 }
                rects.append(tileRect(start, ty, tx))
            }
        }
        return rects
    }

    private func encodeClear(_ tex: MTLTexture, into cb: MTLCommandBuffer) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = tex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
    }

    /// Builds the fibre structure of the current paper kind.
    func regeneratePaper() {
        guard let paperTex, let cb = queue.makeCommandBuffer() else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = paperTex
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var seed: Float = 0
        for ch in paper.id.unicodeScalars { seed = (seed * 31 + Float(ch.value)).truncatingRemainder(dividingBy: 97) }
        var u = PaperGenUniforms(a: SIMD4(seed, Float(paper.fiber), 3.0, Float(paper.flecks)))
        enc.setRenderPipelineState(genPSO)
        enc.setFragmentBytes(&u, length: MemoryLayout<PaperGenUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
    }

    // MARK: Undo

    private func copyBox(_ blit: MTLBlitCommandEncoder, from: MTLTexture, at origin: (Int, Int), size: (Int, Int),
                         to: MTLTexture, at target: (Int, Int)) {
        blit.copy(from: from, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: origin.0, y: origin.1, z: 0),
                  sourceSize: MTLSize(width: size.0, height: size.1, depth: 1),
                  to: to, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: target.0, y: target.1, z: 0))
    }

    private func snapshot(_ blit: MTLBlitCommandEncoder, of tex: MTLTexture, _ box: Box) -> MTLTexture {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        let copy = makeTexture(.rgba16Float, w, h, storage: .private)
        copyBox(blit, from: tex, at: (box.x0, box.y0), size: (w, h), to: copy, at: (0, 0))
        return copy
    }

    /// Files the step in progress as a history entry (what the sheet looked like before it,
    /// inside the area it touched) and folds the finished stroke's detail into the sheet.
    /// Safe to call at any time; after it, the whole history is in the stacks.
    private func closeStep() {
        defer {
            stepOpen = false
            stepBox = nil
            pendingFine = nil
        }
        guard let cb = queue.makeCommandBuffer() else { return }
        var entry: UndoEntry?
        if let blit = cb.makeBlitCommandEncoder() {
            if stepOpen, let box = stepBox, let base, box.x1 > box.x0, box.y1 > box.y0 {
                entry = UndoEntry(x: box.x0, y: box.y0, w: box.x1 - box.x0, h: box.y1 - box.y0,
                                  wet: snapshot(blit, of: base.wet, box), dry: snapshot(blit, of: base.dry, box))
                entry?.tag = stepTag
                if let pending = pendingFine {
                    entry?.fineBox = pending.box
                    entry?.fine = pending.tex
                } else if let fb = fineBox, let fine {
                    entry?.fineBox = fb
                    entry?.fine = snapshot(blit, of: fine, fb)
                }
            }
            blit.endEncoding()
        }
        if let fb = fineBox, let fine, let fineStroke {
            if strokeGold { encodeCover(into: cb, under: fineStroke, fine: fine, fb) }
            strokeGold = false
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = fine
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                enc.setScissorRect(MTLScissorRect(x: fb.x0, y: fb.y0, width: fb.x1 - fb.x0, height: fb.y1 - fb.y0))
                enc.setRenderPipelineState(mergePSO)
                enc.setFragmentTexture(fineStroke, index: 0)
                enc.setFragmentSamplerState(sampler, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            encodeClear(fineStroke, into: cb)
            fineContent = Self.union(fineContent, fb)
            fineBox = nil
        }
        cb.commit()
        if let entry {
            undoStack.append(entry)
            undoBytes += entry.bytes
            redoStack.removeAll()
            while undoStack.count > maxUndoSteps || (undoBytes > undoBudget && undoStack.count > 1) {
                undoBytes -= undoStack.removeFirst().bytes
            }
        }
    }

    /// Takes the ink under the finished stroke's gold off the sheet, inside `fb` of the detail layer.
    private func encodeCover(into cb: MTLCommandBuffer, under stroke: MTLTexture, fine: MTLTexture, _ fb: Box) {
        func pass(_ targets: [MTLTexture], _ pso: MTLRenderPipelineState, _ box: Box) {
            let rp = MTLRenderPassDescriptor()
            for (slot, tex) in targets.enumerated() {
                rp.colorAttachments[slot].texture = tex
                rp.colorAttachments[slot].loadAction = .load
                rp.colorAttachments[slot].storeAction = .store
            }
            guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
            enc.setScissorRect(MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
            enc.setRenderPipelineState(pso)
            enc.setFragmentTexture(stroke, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        let box: Box = (Int(Float(fb.x0) / fineScale), Int(Float(fb.y0) / fineScale),
                        min(width, Int((Float(fb.x1) / fineScale).rounded(.up))), min(height, Int((Float(fb.y1) / fineScale).rounded(.up))))
        if box.x1 > box.x0, box.y1 > box.y0 {
            for i in 0..<2 { pass([wet[i], dry[i]], coverPSO, box) }
            // Written directly, so the undo base has to look at these tiles again.
            for y in (box.y0 / tileSize)...((box.y1 - 1) / tileSize) {
                for x in (box.x0 / tileSize)...((box.x1 - 1) / tileSize) { baseDirtyTiles[y * tilesX + x] = true }
            }
        }
        pass([fine], coverFinePSO, fb)
    }

    /// All pixels outside these tiles are already correct in the reusable base.
    /// Coalesce neighbouring tiles so a local stroke is only two short blits.
    private func refreshUndoBase(_ blit: MTLBlitCommandEncoder, wetBase: MTLTexture, dryBase: MTLTexture) {
        let dirtyCount = baseDirtyTiles.reduce(0) { $0 + ($1 ? 1 : 0) }
        if dirtyCount * 2 >= baseDirtyTiles.count {
            blit.copy(from: wet[cur], to: wetBase)
            blit.copy(from: dry[cur], to: dryBase)
        } else if dirtyCount > 0 {
            for i in baseDirtyTiles.indices where baseDirtyTiles[i] {
                let x = i % tilesX, y = i / tilesX
                var xEnd = x + 1, yEnd = y + 1
                while xEnd < tilesX, baseDirtyTiles[y * tilesX + xEnd] { xEnd += 1 }
                while yEnd < tilesY, (x..<xEnd).allSatisfy({ baseDirtyTiles[yEnd * tilesX + $0] }) {
                    yEnd += 1
                }
                for row in y..<yEnd {
                    for col in x..<xEnd { baseDirtyTiles[row * tilesX + col] = false }
                }
                let origin = (x * tileSize, y * tileSize)
                let size = (min(width, xEnd * tileSize) - origin.0, min(height, yEnd * tileSize) - origin.1)
                copyBox(blit, from: wet[cur], at: origin, size: size, to: wetBase, at: origin)
                copyBox(blit, from: dry[cur], at: origin, size: size, to: dryBase, at: origin)
            }
        }
        // Older wet tiles may continue diffusing while the new stroke is elsewhere.
        for i in tileUntil.indices { baseDirtyTiles[i] = tileUntil[i] > 0 }
    }

    /// Call before anything that should be undoable as one step (a stroke, clearing the sheet).
    /// `tag` names the step; `undo` and `redo` hand it back.
    func beginUndoStep(wholeSheet: Bool = false, tag: Int = 0) {
        guard !wet.isEmpty else { return }
        closeStep()
        redoStack.removeAll()
        guard let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return }
        if base == nil {
            base = (makeTexture(.rgba16Float, width, height, storage: .private), makeTexture(.rgba16Float, width, height, storage: .private))
        }
        if let base { refreshUndoBase(blit, wetBase: base.wet, dryBase: base.dry) }
        if wholeSheet, let fine, let content = fineContent {
            pendingFine = (content, snapshot(blit, of: fine, content))
        }
        blit.endEncoding()
        cb.commit()
        stepOpen = true
        stepTag = tag
        stepBox = wholeSheet ? (0, 0, width, height) : nil
    }

    /// Takes back the step in progress (a cancelled stroke) without touching older ones.
    func abandonStep(now: CFTimeInterval) {
        guard stepOpen else { return }
        let marked = stepBox != nil
        closeStep()
        if marked {
            undo(now: now)
            if !redoStack.isEmpty { redoStack.removeLast() }
        }
    }

    /// Puts an entry's contents on the sheet and returns the entry that would put back what was
    /// there, so undo and redo are the same move in opposite directions.
    private func exchange(_ entry: UndoEntry, now: CFTimeInterval) -> UndoEntry? {
        guard let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        let box: Box = (entry.x, entry.y, entry.x + entry.w, entry.y + entry.h)
        var inverse = UndoEntry(x: entry.x, y: entry.y, w: entry.w, h: entry.h,
                                wet: snapshot(blit, of: wet[cur], box), dry: snapshot(blit, of: dry[cur], box))
        inverse.tag = entry.tag
        markInkGroups(blit, box)
        for i in 0..<2 {
            copyBox(blit, from: entry.wet, at: (0, 0), size: (entry.w, entry.h), to: wet[i], at: (entry.x, entry.y))
            copyBox(blit, from: entry.dry, at: (0, 0), size: (entry.w, entry.h), to: dry[i], at: (entry.x, entry.y))
        }
        if let fb = entry.fineBox, let saved = entry.fine, let fine {
            inverse.fineBox = fb
            inverse.fine = snapshot(blit, of: fine, fb)
            copyBox(blit, from: saved, at: (0, 0), size: (fb.x1 - fb.x0, fb.y1 - fb.y0), to: fine, at: (fb.x0, fb.y0))
            fineContent = Self.union(fineContent, fb)
        }
        blit.endEncoding()
        cb.commit()
        // The restored area may still have been wet.
        markLive(box, until: now + dryingTime)
        return inverse
    }

    /// Returns the tag of the step taken back.
    @discardableResult
    func undo(now: CFTimeInterval) -> Int? {
        closeStep()
        guard let entry = undoStack.popLast() else { return nil }
        undoBytes -= entry.bytes
        if let inverse = exchange(entry, now: now) { redoStack.append(inverse) }
        return entry.tag
    }

    /// Returns the tag of the step brought back.
    @discardableResult
    func redo(now: CFTimeInterval) -> Int? {
        guard let entry = redoStack.popLast() else { return nil }
        if let inverse = exchange(entry, now: now) {
            undoStack.append(inverse)
            undoBytes += inverse.bytes
        }
        return entry.tag
    }

    // MARK: Rubbing out

    /// Sheet pixels of the guide cell under `point`, or nil off the grid or without guides.
    func guideCell(at point: SIMD2<Float>) -> Box? {
        guard let layout = guideLayout else { return nil }
        // The same arithmetic as the guides in the composite shader.
        let size = SIMD2(Double(width), Double(height))
        guard let c = layout.cell(at: SIMD2<Double>(point) / size) else { return nil }
        let r = layout.rect(col: c.col, row: c.row)
        return (Int((r.minX * size.x).rounded()), Int((r.minY * size.y).rounded()),
                Int((r.maxX * size.x).rounded()), Int((r.maxY * size.y).rounded()))
    }

    /// Rubs out along the path from `a` to `b` (sheet pixels). Returns the area that changed.
    /// Wants an undo step open; a whole drag of the rubber is one step.
    @discardableResult
    func erase(from a: SIMD2<Float>, to b: SIMD2<Float>, radius: Float) -> Box? {
        let lo = simd_min(a, b) - radius - 1, hi = simd_max(a, b) + radius + 1
        let box: Box = (max(0, Int(lo.x.rounded(.down))), max(0, Int(lo.y.rounded(.down))),
                        min(width, Int(hi.x.rounded(.up))), min(height, Int(hi.y.rounded(.up))))
        return wipe(box) { scale in
            EraseUniforms(seg: SIMD4(a.x, a.y, b.x, b.y) * scale, p: SIMD4(radius * scale, max(1.2, min(radius * 0.25, 2.5) * scale), 0, 0))
        }
    }

    /// Rubs out everything inside `box` (sheet pixels).
    @discardableResult
    func erase(box: Box) -> Box? {
        wipe((max(0, box.x0), max(0, box.y0), min(width, box.x1), min(height, box.y1))) { _ in
            EraseUniforms(seg: .zero, p: SIMD4(0, 0, 1, 0))
        }
    }

    private func wipe(_ box: Box, uniforms: (Float) -> EraseUniforms) -> Box? {
        guard !wet.isEmpty, box.x1 > box.x0, box.y1 > box.y0, let cb = queue.makeCommandBuffer() else { return nil }
        // The detail layer changes under the rubber, so what it held is kept first; the kept
        // area grows with the rubbed one.
        let fb: Box = (max(0, Int(Float(box.x0) * fineScale)), max(0, Int(Float(box.y0) * fineScale)),
                       min(fineWidth, Int((Float(box.x1) * fineScale).rounded(.up))), min(fineHeight, Int((Float(box.y1) * fineScale).rounded(.up))))
        if stepOpen, let fine, fb.x1 > fb.x0, fb.y1 > fb.y0 {
            let kept = pendingFine
            let all = Self.union(kept?.box, fb)
            if kept == nil || all != kept!.box, let blit = cb.makeBlitCommandEncoder() {
                let tex = snapshot(blit, of: fine, all)
                if let kept {
                    copyBox(blit, from: kept.tex, at: (0, 0), size: (kept.box.x1 - kept.box.x0, kept.box.y1 - kept.box.y0),
                            to: tex, at: (kept.box.x0 - all.x0, kept.box.y0 - all.y0))
                }
                blit.endEncoding()
                pendingFine = (all, tex)
            }
        }
        for i in 0..<2 {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = wet[i]
            rp.colorAttachments[1].texture = dry[i]
            for slot in 0..<2 {
                rp.colorAttachments[slot].loadAction = .load
                rp.colorAttachments[slot].storeAction = .store
            }
            guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { continue }
            var u = uniforms(1)
            enc.setRenderPipelineState(erasePSO)
            enc.setScissorRect(MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
            enc.setFragmentBytes(&u, length: MemoryLayout<EraseUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        if let fine, fb.x1 > fb.x0, fb.y1 > fb.y0 {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = fine
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                var u = uniforms(fineScale)
                enc.setRenderPipelineState(eraseFinePSO)
                enc.setScissorRect(MTLScissorRect(x: fb.x0, y: fb.y0, width: fb.x1 - fb.x0, height: fb.y1 - fb.y0))
                enc.setFragmentBytes(&u, length: MemoryLayout<EraseUniforms>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
        cb.commit()
        // Rubbing writes both pairs directly, including tiles that have already dried.
        for y in (box.y0 / tileSize)...((box.y1 - 1) / tileSize) {
            for x in (box.x0 / tileSize)...((box.x1 - 1) / tileSize) { baseDirtyTiles[y * tilesX + x] = true }
        }
        if stepOpen { stepBox = Self.union(stepBox, box) }
        return box
    }

    // MARK: Seals

    /// Lays a seal's print on the sheet: `cover` is how thick the paste lies over the seal's
    /// face, 0…255, `center` and `size` where the face came down in sheet pixels, turned by
    /// `rotation`. Returns the area that changed. Wants an undo step open to be undoable.
    @discardableResult
    func printSeal(cover: [UInt8], width cw: Int, height ch: Int, center: SIMD2<Float>, size: SIMD2<Float>,
                   rotation: Float = 0, pigment: SIMD3<Float>) -> Box? {
        guard !wet.isEmpty, let sealCoverPSO, let sealFinePSO, cw > 0, ch > 0, cover.count == cw * ch,
              let cb = queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cw, height: ch, mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        cover.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, cw, ch), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cw) }

        // Turned, its corners reach further out.
        let c = abs(cos(rotation)), s = abs(sin(rotation))
        let reach = SIMD2(size.x * c + size.y * s, size.x * s + size.y * c) / 2 + 1
        let box: Box = (max(0, Int((center.x - reach.x).rounded(.down))), max(0, Int((center.y - reach.y).rounded(.down))),
                        min(width, Int((center.x + reach.x).rounded(.up))), min(height, Int((center.y + reach.y).rounded(.up))))
        guard box.x1 > box.x0, box.y1 > box.y0 else { return nil }
        let fb: Box = (max(0, Int(Float(box.x0) * fineScale)), max(0, Int(Float(box.y0) * fineScale)),
                       min(fineWidth, Int((Float(box.x1) * fineScale).rounded(.up))), min(fineHeight, Int((Float(box.y1) * fineScale).rounded(.up))))
        // The detail layer is written directly, so what it held is kept first, as for the rubber.
        if stepOpen, let fine, fb.x1 > fb.x0, fb.y1 > fb.y0 {
            let kept = pendingFine
            let all = Self.union(kept?.box, fb)
            if kept == nil || all != kept!.box, let blit = cb.makeBlitCommandEncoder() {
                let snap = snapshot(blit, of: fine, all)
                if let kept {
                    copyBox(blit, from: kept.tex, at: (0, 0), size: (kept.box.x1 - kept.box.x0, kept.box.y1 - kept.box.y0),
                            to: snap, at: (kept.box.x0 - all.x0, kept.box.y0 - all.y0))
                }
                blit.endEncoding()
                pendingFine = (all, snap)
            }
        }
        func uniforms(_ scale: Float) -> SealUniforms {
            SealUniforms(rect: SIMD4(center.x, center.y, size.x / 2, size.y / 2) * scale,
                         turn: SIMD4(cos(rotation), sin(rotation), 0, 0), pigment: SIMD4(pigment, 0))
        }
        func draw(_ enc: MTLRenderCommandEncoder, _ pso: MTLRenderPipelineState, _ area: Box, scale: Float) {
            var u = uniforms(scale)
            enc.setRenderPipelineState(pso)
            enc.setScissorRect(MTLScissorRect(x: area.x0, y: area.y0, width: area.x1 - area.x0, height: area.y1 - area.y0))
            enc.setFragmentBytes(&u, length: MemoryLayout<SealUniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        for i in 0..<2 {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = wet[i]
            rp.colorAttachments[1].texture = dry[i]
            for slot in 0..<2 {
                rp.colorAttachments[slot].loadAction = .load
                rp.colorAttachments[slot].storeAction = .store
            }
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) { draw(enc, sealCoverPSO, box, scale: 1) }
        }
        if let fine, fb.x1 > fb.x0, fb.y1 > fb.y0 {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = fine
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) { draw(enc, sealFinePSO, fb, scale: fineScale) }
            fineContent = Self.union(fineContent, fb)
        }
        cb.commit()
        for y in (box.y0 / tileSize)...((box.y1 - 1) / tileSize) {
            for x in (box.x0 / tileSize)...((box.x1 - 1) / tileSize) { baseDirtyTiles[y * tilesX + x] = true }
        }
        if stepOpen { stepBox = Self.union(stepBox, box) }
        return box
    }

    // MARK: Per-frame encoding

    /// Starts a fresh stroke layer.
    func beginStroke() {
        // Without an undo step open (the demo), the last stroke's detail still has to be folded in.
        if !stepOpen { closeStep() }
        guard let layer, let layerDone, let cb = queue.makeCommandBuffer() else { return }
        for tex in [layer, layerDone] {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = tex
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            rp.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
        cb.commit()
    }

    private func drawStamps(_ enc: MTLRenderCommandEncoder, _ stamps: [StampInstance], pso: MTLRenderPipelineState) {
        guard let paperTex, let buffer = device.makeBuffer(bytes: stamps, length: MemoryLayout<StampInstance>.stride * stamps.count, options: .storageModeShared) else { return }
        var size = SIMD4<Float>(Float(width), Float(height), 0, 0)
        enc.setRenderPipelineState(pso)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.setVertexBytes(&size, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        enc.setFragmentBuffer(buffer, offset: 0, index: 0)
        enc.setFragmentTexture(paperTex, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: stamps.count)
    }

    private var dryingTime: Double { min(90, Double(3.0 / max(evaporation, 0.01))) + 0.5 }

    /// `contact` are footprints of the moving brush (coverage), `seep` is ink soaking out of a
    /// resting one (accumulates).
    func encodeStamps(contact: [StampInstance], seep: [StampInstance], bounds: (min: SIMD2<Float>, max: SIMD2<Float>),
                      into cb: MTLCommandBuffer, now: CFTimeInterval) {
        guard !(contact.isEmpty && seep.isEmpty), let layer, let layerDone else { return }
        let bx0 = max(0, Int(bounds.min.x) - 2), by0 = max(0, Int(bounds.min.y) - 2)
        let bx1 = min(width, Int(bounds.max.x) + 3), by1 = min(height, Int(bounds.max.y) + 3)
        guard bx1 > bx0, by1 > by0 else { return }

        if !contact.isEmpty {
            if contact.contains(where: { $0.extra.y > 0 }) {
                hasGold = true
                strokeGold = true
            }
            let lp = MTLRenderPassDescriptor()
            lp.colorAttachments[0].texture = layer
            lp.colorAttachments[0].loadAction = .load
            lp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: lp) {
                drawStamps(enc, contact, pso: layerPSO)
                enc.endEncoding()
            }
            if let fineStroke, !Perf.noFine {
                let fp = MTLRenderPassDescriptor()
                fp.colorAttachments[0].texture = fineStroke
                fp.colorAttachments[0].loadAction = .load
                fp.colorAttachments[0].storeAction = .store
                if let enc = cb.makeRenderCommandEncoder(descriptor: fp) {
                    var u = SIMD4<Float>(fineScale, fixedShare, Float(width), Float(height))
                    enc.setFragmentBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
                    enc.setFragmentSamplerState(sampler, index: 0)
                    drawStamps(enc, contact, pso: finePSO)
                    enc.endEncoding()
                }
                // The footprints reach a little past the path the engine reports.
                let pad: Float = 12
                let fx0 = max(0, Int((bounds.min.x - pad) * fineScale)), fy0 = max(0, Int((bounds.min.y - pad) * fineScale))
                let fx1 = min(fineWidth, Int((bounds.max.x + pad) * fineScale) + 1), fy1 = min(fineHeight, Int((bounds.max.y + pad) * fineScale) + 1)
                if fx1 > fx0, fy1 > fy0 { fineBox = Self.union(fineBox, (fx0, fy0, fx1, fy1)) }
            }
        }

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = wet[cur]
        rp.colorAttachments[1].texture = dry[cur]
        for i in 0..<2 {
            rp.colorAttachments[i].loadAction = .load
            rp.colorAttachments[i].storeAction = .store
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        if !contact.isEmpty {
            var u = SIMD4<Float>(fineStroke == nil ? fixedShare : 0, 1 - fixedShare, 0, 0)
            enc.setScissorRect(MTLScissorRect(x: bx0, y: by0, width: bx1 - bx0, height: by1 - by0))
            enc.setRenderPipelineState(transferPSO)
            enc.setFragmentTexture(layer, index: 0)
            enc.setFragmentTexture(layerDone, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: height))
        }
        if !seep.isEmpty { drawStamps(enc, seep, pso: stampPSO) }
        enc.endEncoding()

        if let blit = cb.makeBlitCommandEncoder() {
            if !contact.isEmpty {
                blit.copy(from: layer, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: bx0, y: by0, z: 0),
                          sourceSize: MTLSize(width: bx1 - bx0, height: by1 - by0, depth: 1),
                          to: layerDone, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: bx0, y: by0, z: 0))
            }
            // Direct seep stamps can feather outside the contact transfer box.
            markInkGroups(blit, (bx0 - 12, by0 - 12, bx1 + 12, by1 + 12))
            blit.endEncoding()
        } else {
            inkGroups = nil
        }

        // Leave room for the ink to creep outwards.
        let pad: Float = 110
        let x0 = max(0, Int(bounds.min.x - pad)), y0 = max(0, Int(bounds.min.y - pad))
        let x1 = min(width, Int(bounds.max.x + pad)), y1 = min(height, Int(bounds.max.y + pad))
        guard x1 > x0, y1 > y0 else { return }
        markLive((x0, y0, x1, y1), until: now + dryingTime)
        if stepOpen { stepBox = Self.union(stepBox, (x0, y0, x1, y1)) }
    }

    private func stepUniforms(settle: Bool) -> StepUniforms {
        let absorb = Float(paper.absorbency)
        let dt = Float(stepDT)
        return StepUniforms(
            a: SIMD4(0.085 * pow(absorb, 1.15) * stepScale, 0.8, 0.28, evaporation * dt),
            b: SIMD4((0.2 + 1.4 * evaporation) * dt, settle ? 1 : 0, 3.0, 0))
    }

    private func encodeStep(_ cb: MTLCommandBuffer, settle: Bool, rects: [Box]?) {
        guard let paperTex else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = wet[1 - cur]
        rp.colorAttachments[1].texture = dry[1 - cur]
        for i in 0..<2 {
            rp.colorAttachments[i].loadAction = rects == nil ? .dontCare : .load
            rp.colorAttachments[i].storeAction = .store
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = stepUniforms(settle: settle)
        enc.setRenderPipelineState(stepPSO)
        enc.setFragmentTexture(wet[cur], index: 0)
        enc.setFragmentTexture(dry[cur], index: 1)
        enc.setFragmentTexture(paperTex, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<StepUniforms>.stride, index: 0)
        if let rects {
            for box in rects {
                enc.setScissorRect(MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        } else {
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
    }

    /// Advances capillary flow and drying by `dt` seconds of wall time.
    func encodeSimulation(into cb: MTLCommandBuffer, dt: Double, now: CFTimeInterval) {
        retiredRects = []
        guard liveCount > 0 else { return }
        // Tiles that have dried drop out. Both copies of the sheet are made to agree there, so
        // a retired tile cannot flicker while its neighbours go on stepping.
        var retired: [Box] = []
        for ty in 0..<tilesY {
            for tx in 0..<tilesX {
                let i = ty * tilesX + tx
                if tileUntil[i] > 0, now > tileUntil[i] {
                    tileUntil[i] = 0
                    liveCount -= 1
                    retired.append(tileRect(tx, ty, tx + 1))
                }
            }
        }
        if !retired.isEmpty, let blit = cb.makeBlitCommandEncoder() {
            for b in retired {
                let size = (b.x1 - b.x0, b.y1 - b.y0)
                copyBox(blit, from: wet[cur], at: (b.x0, b.y0), size: size, to: wet[1 - cur], at: (b.x0, b.y0))
                copyBox(blit, from: dry[cur], at: (b.x0, b.y0), size: size, to: dry[1 - cur], at: (b.x0, b.y0))
            }
            blit.endEncoding()
        }
        retiredRects = retired
        guard liveCount > 0 else { return }
        simClock += min(dt, 0.05)
        var steps = 0
        while simClock >= stepDT, steps < maxSteps {
            simClock -= stepDT
            steps += 1
        }
        if steps == maxSteps { simClock = 0 }
        guard steps > 0 else { return }
        if !encodeWetTiles(into: cb, steps: steps) {
            // Raster steps do not grow the group mask. Keep using this path
            // until resize creates a fresh mask for a blank sheet.
            inkGroups = nil
            let rects = liveRects()
            for _ in 0..<steps {
                encodeStep(cb, settle: false, rects: rects)
                cur = 1 - cur
            }
        }
    }

    private func encodeWetTiles(into cb: MTLCommandBuffer, steps: Int) -> Bool {
        guard let wetStepPSO, let inkGroups else { return false }
        var origins: [SIMD2<UInt16>] = []
        origins.reserveCapacity(liveCount)
        for i in tileUntil.indices where tileUntil[i] > 0 {
            origins.append(SIMD2(UInt16((i % tilesX) * tileSize), UInt16((i / tilesX) * tileSize)))
        }
        // Each 96×96 wet tile is dispatched as 6×6 groups. Group Z indexes
        // the tile list, so distant wet islands share a single dispatch.
        guard let enc = cb.makeComputeCommandEncoder(dispatchType: .serial) else { return false }
        defer { enc.endEncoding() }
        enc.setComputePipelineState(wetStepPSO)
        enc.setBuffer(inkGroups, offset: 0, index: 2)
        let length = origins.count * MemoryLayout<SIMD2<UInt16>>.stride
        if length <= 4096 {
            enc.setBytes(origins, length: length, index: 1)
        } else {
            guard let buffer = device.makeBuffer(bytes: origins, length: length) else { return false }
            enc.setBuffer(buffer, offset: 0, index: 1)
        }
        var u = stepUniforms(settle: false)
        enc.setBytes(&u, length: MemoryLayout<StepUniforms>.stride, index: 0)
        enc.setTexture(paperTex, index: 2)
        let groups = MTLSize(width: tileSize / 16, height: tileSize / 16, depth: origins.count)
        let threads = MTLSize(width: 16, height: 16, depth: 1)
        for _ in 0..<steps {
            enc.setTexture(wet[cur], index: 0)
            enc.setTexture(dry[cur], index: 1)
            enc.setTexture(wet[1 - cur], index: 3)
            enc.setTexture(dry[1 - cur], index: 4)
            enc.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
            cur = 1 - cur
        }
        return true
    }

    func encodeComposite(into cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, rect: SIMD4<Float>, shadow: Bool, guides: Bool = true,
                         bare: Bool = false, copybook showCopybook: Bool = true, scissors: [MTLScissorRect]? = nil) {
        guard let paperTex, let fine, let fineStroke, let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let gold = paper.flecks > 0
        let layout = guideLayout
        let shown: Copybook? = showCopybook && copyTex != nil && copybook?.isHidden == false ? copybook : nil
        // Include every tap of the minification filter and the adjacent texel
        // used by bilinear interpolation. Outside this box the layer is zero.
        func sampleBounds(_ box: Box?) -> SIMD4<Float> {
            guard let b = box else { return SIMD4(1, 1, -1, -1) }
            let w = Float(fineWidth), h = Float(fineHeight)
            let dx = 1 / w + 0.5 / rect.z, dy = 1 / h + 0.5 / rect.w
            return SIMD4(Float(b.x0) / w - dx, Float(b.y0) / h - dy,
                         Float(b.x1) / w + dx, Float(b.y1) / h + dy)
        }
        var u = CompositeUniforms(
            rect: rect,
            tint: SIMD4(paper.tint.vec, Float(paper.fiber)),
            guide: SIMD4(layout == nil ? 0 : guide.style.shaderIndex, Float(layout?.rows ?? 1), Float(layout?.cols ?? 1), 0),
            guideColor: SIMD4(paper.guide.vec, gold ? 0.75 : 0.55),
            hover: hover,
            misc: SIMD4(Float(paper.flecks), bare ? 2 : (shadow ? 1 : 0), Float(width) / Float(max(height, 1)), guides ? 1 : 0),
            copy: shown.map { SIMD4(Float($0.cx), Float($0.cy), Float($0.width), Float($0.width * $0.aspect)) } ?? SIMD4(0, 0, 1, 1),
            copy2: shown.map { SIMD4(Float(cos($0.rotation)), Float(sin($0.rotation)), Float($0.opacity), 0) } ?? SIMD4(1, 0, 0, 0),
            fineBounds: sampleBounds(fineContent), strokeBounds: sampleBounds(fineBox),
            guideGrid: layout.map { SIMD4(Float($0.origin.x), Float($0.origin.y), Float($0.cell.x), Float($0.cell.y)) } ?? SIMD4(0, 0, 1, 1),
            guideGap: SIMD4(Float(layout?.gap.x ?? 0), Float(layout?.gap.y ?? 0), decorTex == nil ? 0 : 1, diamond ? 1 : 0),
            gold: SIMD4(hasGold ? 1 : 0, Float(width) / max(pxPerCM, 1), Float(height) / max(pxPerCM, 1), 0))
        enc.setRenderPipelineState(compositePSO)
        enc.setFragmentTexture(wet[cur], index: 0)
        enc.setFragmentTexture(dry[cur], index: 1)
        enc.setFragmentTexture(paperTex, index: 2)
        enc.setFragmentTexture(fine, index: 3)
        enc.setFragmentTexture(fineStroke, index: 4)
        enc.setFragmentTexture(shown != nil ? copyTex : paperTex, index: 5)
        enc.setFragmentTexture(decorTex ?? paperTex, index: 6)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentSamplerState(mipSampler, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        if let scissors {
            // Only these parts of the picture have changed.
            for scissor in scissors {
                enc.setScissorRect(scissor)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        } else {
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
    }

    /// Draws the ink's cover into `target`, a coarse grid laid over the whole sheet, inside
    /// `scissor` (grid cells). Nothing on the sheet changes.
    func encodeInkCover(into cb: MTLCommandBuffer, target: MTLTexture, scissor: MTLScissorRect) {
        guard let sensePSO, !wet.isEmpty, let fine, let fineStroke else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var grid = SIMD4(Float(target.width), Float(target.height), 0, 0)
        enc.setRenderPipelineState(sensePSO)
        enc.setScissorRect(scissor)
        enc.setFragmentTexture(wet[cur], index: 0)
        enc.setFragmentTexture(dry[cur], index: 1)
        enc.setFragmentTexture(fine, index: 2)
        enc.setFragmentTexture(fineStroke, index: 3)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&grid, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // MARK: Saving & loading

    /// The whole ink layer with everything settled, as raw RGBA16F. Does not disturb the live sheet.
    func inkData() -> Data? {
        // Gold takes the ink under it off as its stroke is folded in.
        closeStep()
        guard !wet.isEmpty, let cb = queue.makeCommandBuffer() else { return nil }
        // Settle into the spare pair; the next simulation step overwrites it anyway.
        encodeStep(cb, settle: true, rects: nil)
        cb.commit()
        cb.waitUntilCompleted()
        let rowBytes = width * 8
        var data = Data(count: rowBytes * height)
        data.withUnsafeMutableBytes { raw in
            dry[1 - cur].getBytes(raw.baseAddress!, bytesPerRow: rowBytes,
                                  from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        // Outside the live box both pairs must stay identical: put the spare pair back.
        if let cb2 = queue.makeCommandBuffer(), let blit = cb2.makeBlitCommandEncoder() {
            blit.copy(from: wet[cur], to: wet[1 - cur])
            blit.copy(from: dry[cur], to: dry[1 - cur])
            blit.endEncoding()
            cb2.commit()
        }
        return data
    }

    func loadInk(_ data: Data) {
        guard data.count == width * height * 8 else { return }
        baseDirtyTiles = Array(repeating: true, count: tileUntil.count)
        data.withUnsafeBytes { raw in
            for tex in dry {
                tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * 8)
            }
        }
    }

    private static let fineMagic: Int32 = 0x31464D48 // "HMF1"

    /// The detail layer: a header (magic, full size, box) and the raw RGBA16F inside the box that
    /// holds ink. Most of a sheet is blank, so the box keeps this far smaller than the texture.
    func fineData() -> Data? {
        closeStep()
        guard let fine, let cb = queue.makeCommandBuffer() else { return nil }
        cb.commit()
        cb.waitUntilCompleted()
        let box = fineContent ?? (0, 0, 0, 0)
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        let header: [Int32] = [Self.fineMagic, Int32(fineWidth), Int32(fineHeight), Int32(box.x0), Int32(box.y0), Int32(w), Int32(h)]
        var data = header.withUnsafeBufferPointer { Data(buffer: $0) }
        guard w > 0, h > 0 else { return data }
        let offset = data.count
        data.count += w * h * 8
        data.withUnsafeMutableBytes { raw in
            fine.getBytes(raw.baseAddress! + offset, bytesPerRow: w * 8, from: MTLRegionMake2D(box.x0, box.y0, w, h), mipmapLevel: 0)
        }
        return data
    }

    func loadFine(_ data: Data) {
        let headerBytes = 7 * MemoryLayout<Int32>.size
        guard let fine, data.count >= headerBytes else { return }
        let header = data.withUnsafeBytes { raw in (0..<7).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self) } }
        let fullW = Int(header[1]), fullH = Int(header[2]), x = Int(header[3]), y = Int(header[4]), w = Int(header[5]), h = Int(header[6])
        guard header[0] == Self.fineMagic, w > 0, h > 0, fullW > 0, fullH > 0, x >= 0, y >= 0, x + w <= fullW, y + h <= fullH,
              data.count == headerBytes + w * h * 8 else { return }
        defer { dropOldAlpha() }
        data.withUnsafeBytes { raw in
            let pixels = raw.baseAddress! + headerBytes
            // Gold is a number below zero in alpha: as a half float, one with its sign bit set.
            hasGold = (0..<(w * h)).contains { pixels.loadUnaligned(fromByteOffset: $0 * 8 + 6, as: UInt16.self) > 0x8000 }
            if fullW == fineWidth, fullH == fineHeight {
                fine.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 8)
                fineContent = (x, y, x + w, y + h)
                return
            }
            // Saved on a screen of another resolution: rescale into this one's.
            let source = makeTexture(.rgba16Float, w, h)
            source.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w * 8)
            let sx = Double(fineWidth) / Double(fullW), sy = Double(fineHeight) / Double(fullH)
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = fine
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
            enc.setViewport(MTLViewport(originX: Double(x) * sx, originY: Double(y) * sy, width: Double(w) * sx, height: Double(h) * sy, znear: 0, zfar: 1))
            enc.setRenderPipelineState(copyPSO)
            enc.setFragmentTexture(source, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            fineContent = (max(0, Int(Double(x) * sx)), max(0, Int(Double(y) * sy)),
                           min(fineWidth, Int((Double(x + w) * sx).rounded(.up))), min(fineHeight, Int((Double(y + h) * sy).rounded(.up))))
        }
    }

    /// Files from before there was gold hold the strokes' cover, above zero, where gold now goes.
    private func dropOldAlpha() {
        guard let fine, let cb = queue.makeCommandBuffer() else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = fine
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(dropAlphaPSO)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cb.commit()
    }

    /// Renders the sheet (paper, guides and ink) to an image, at most `maxSide` on its long side
    /// and never larger than the detail it holds. `bare` leaves the paper out: ink (and guides,
    /// if asked for) on a transparent ground.
    func image(maxSide: Int, guides: Bool = true, bare: Bool = false, copybook: Bool = true) -> UIImage? {
        guard !wet.isEmpty, let cb = queue.makeCommandBuffer() else { return nil }
        let scale = min(1, Double(maxSide) / Double(max(fineWidth, fineHeight)))
        let w = max(1, Int(Double(fineWidth) * scale)), h = max(1, Int(Double(fineHeight) * scale))
        let target = makeTexture(.bgra8Unorm, w, h)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let savedHover = hover
        hover = .zero
        encodeComposite(into: cb, pass: rp, rect: SIMD4(0, 0, Float(w), Float(h)), shadow: false, guides: guides, bare: bare, copybook: copybook)
        hover = savedHover
        cb.commit()
        cb.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        target.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | (bare || diamond ? CGImageAlphaInfo.first : CGImageAlphaInfo.noneSkipFirst).rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

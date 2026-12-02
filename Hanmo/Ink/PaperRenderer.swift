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
private struct CompositeUniforms {
    var rect: SIMD4<Float>
    var tint: SIMD4<Float>
    var guide: SIMD4<Float>
    var guideColor: SIMD4<Float>
    var hover: SIMD4<Float>
    var misc: SIMD4<Float>
}

/// Owns the ink/water textures of one sheet and runs the simulation on them.
final class PaperRenderer {
    let device: MTLDevice
    let queue: MTLCommandQueue

    private let stampPSO: MTLRenderPipelineState
    private let layerPSO: MTLRenderPipelineState
    private let transferPSO: MTLRenderPipelineState
    private let stepPSO: MTLRenderPipelineState
    private let genPSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    private(set) var width = 0
    private(set) var height = 0
    private var wet: [MTLTexture] = []
    private var dry: [MTLTexture] = []
    private var paperTex: MTLTexture?
    /// The stroke in progress (max-blended) and the part of it already put on the sheet.
    private var layer: MTLTexture?
    private var layerDone: MTLTexture?
    private var cur = 0

    /// What one undo step puts back: the sheet as it was before, inside the area the step touched.
    private struct UndoEntry {
        var x: Int, y: Int, w: Int, h: Int
        var wet: MTLTexture, dry: MTLTexture
        var bytes: Int { w * h * 16 }
    }
    private var undoStack: [UndoEntry] = []
    private var undoBytes = 0
    private let maxUndoSteps = 200
    private let undoBudget = 320 << 20
    /// The sheet as it was when the step in progress began.
    private var base: (wet: MTLTexture, dry: MTLTexture)?
    private var stepOpen = false
    private var stepBox: (x0: Int, y0: Int, x1: Int, y1: Int)?

    /// Region that may still contain water, in sim px. The simulation only runs inside it.
    private var liveBox: (x0: Int, y0: Int, x1: Int, y1: Int)?
    private var liveUntil: CFTimeInterval = 0
    private var simClock: Double = 0
    private let stepDT: Double = 1.0 / 240.0

    var paper = PaperKind.presets[0]
    var guide = GuideConfig()
    /// Water evaporation per second.
    var evaporation: Float = 0.25
    /// Brush-tip hover shadow: uv.xy, height, strength.
    var hover = SIMD4<Float>(repeating: 0)

    var canUndo: Bool { (stepOpen && stepBox != nil) || !undoStack.isEmpty }
    var isWet: Bool { liveBox != nil }

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.queue = queue

        func pipeline(_ vertex: String, _ fragment: String, _ formats: [MTLPixelFormat], additive: Bool = false, maximum: Bool = false) -> MTLRenderPipelineState? {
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
            }
            do {
                return try device.makeRenderPipelineState(descriptor: d)
            } catch {
                print("Pipeline \(fragment) failed: \(error)")
                return nil
            }
        }

        guard let stamp = pipeline("stamp_vert", "stamp_frag", [.rgba16Float, .rgba16Float], additive: true),
              let layerP = pipeline("stamp_vert", "stamp_layer_frag", [.rgba16Float], maximum: true),
              let transfer = pipeline("fs_vert", "transfer_frag", [.rgba16Float, .rgba16Float], additive: true),
              let step = pipeline("fs_vert", "step_frag", [.rgba16Float, .rgba16Float]),
              let gen = pipeline("fs_vert", "papergen_frag", [.rgba8Unorm]),
              let comp = pipeline("fs_vert", "composite_frag", [.bgra8Unorm]) else { return nil }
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
    }

    // MARK: Sheet setup

    private func makeTexture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, storage: MTLStorageMode = .shared) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = storage
        return device.makeTexture(descriptor: d)!
    }

    /// Lays out a fresh, blank sheet.
    func resize(width w: Int, height h: Int) {
        width = w
        height = h
        wet = (0..<2).map { _ in makeTexture(.rgba16Float, w, h) }
        dry = (0..<2).map { _ in makeTexture(.rgba16Float, w, h) }
        paperTex = makeTexture(.rgba8Unorm, w, h)
        layer = makeTexture(.rgba16Float, w, h)
        layerDone = makeTexture(.rgba16Float, w, h)
        undoStack = []
        undoBytes = 0
        base = nil
        stepOpen = false
        stepBox = nil
        cur = 0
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
        cb.commit()
        cb.waitUntilCompleted()
        liveBox = nil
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

    /// Files the step in progress: keeps what the sheet looked like before it, but only inside
    /// the area it touched.
    private func fileStep(_ blit: MTLBlitCommandEncoder) {
        defer {
            stepOpen = false
            stepBox = nil
        }
        guard stepOpen, let box = stepBox, let base else { return }
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0 else { return }
        let entry = UndoEntry(x: box.x0, y: box.y0, w: w, h: h,
                              wet: makeTexture(.rgba16Float, w, h, storage: .private),
                              dry: makeTexture(.rgba16Float, w, h, storage: .private))
        copyBox(blit, from: base.wet, at: (box.x0, box.y0), size: (w, h), to: entry.wet, at: (0, 0))
        copyBox(blit, from: base.dry, at: (box.x0, box.y0), size: (w, h), to: entry.dry, at: (0, 0))
        undoStack.append(entry)
        undoBytes += entry.bytes
        while undoStack.count > maxUndoSteps || (undoBytes > undoBudget && undoStack.count > 1) {
            undoBytes -= undoStack.removeFirst().bytes
        }
    }

    /// Call before anything that should be undoable as one step (a stroke, clearing the sheet).
    func beginUndoStep(wholeSheet: Bool = false) {
        guard !wet.isEmpty, let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return }
        fileStep(blit)
        if base == nil {
            base = (makeTexture(.rgba16Float, width, height, storage: .private), makeTexture(.rgba16Float, width, height, storage: .private))
        }
        if let base {
            blit.copy(from: wet[cur], to: base.wet)
            blit.copy(from: dry[cur], to: base.dry)
        }
        blit.endEncoding()
        cb.commit()
        stepOpen = true
        stepBox = wholeSheet ? (0, 0, width, height) : nil
    }

    /// Takes back the step in progress (a cancelled stroke) without touching older ones.
    func abandonStep(now: CFTimeInterval) {
        guard stepOpen else { return }
        if stepBox != nil {
            undo(now: now)
        } else {
            stepOpen = false
        }
    }

    func undo(now: CFTimeInterval) {
        guard let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return }
        var restored: (x0: Int, y0: Int, x1: Int, y1: Int)?
        if stepOpen, let box = stepBox, let base {
            // The newest step is still only in `base`.
            let size = (box.x1 - box.x0, box.y1 - box.y0)
            for i in 0..<2 {
                copyBox(blit, from: base.wet, at: (box.x0, box.y0), size: size, to: wet[i], at: (box.x0, box.y0))
                copyBox(blit, from: base.dry, at: (box.x0, box.y0), size: size, to: dry[i], at: (box.x0, box.y0))
            }
            restored = box
        } else if let entry = undoStack.popLast() {
            undoBytes -= entry.bytes
            for i in 0..<2 {
                copyBox(blit, from: entry.wet, at: (0, 0), size: (entry.w, entry.h), to: wet[i], at: (entry.x, entry.y))
                copyBox(blit, from: entry.dry, at: (0, 0), size: (entry.w, entry.h), to: dry[i], at: (entry.x, entry.y))
            }
            restored = (entry.x, entry.y, entry.x + entry.w, entry.y + entry.h)
        }
        stepOpen = false
        stepBox = nil
        blit.endEncoding()
        cb.commit()
        guard let r = restored else { return }
        // The restored area may still have been wet.
        if let box = liveBox {
            liveBox = (min(box.x0, r.x0), min(box.y0, r.y0), max(box.x1, r.x1), max(box.y1, r.y1))
        } else {
            liveBox = r
            simClock = 0
        }
        liveUntil = now + dryingTime
    }

    // MARK: Per-frame encoding

    /// Starts a fresh stroke layer.
    func beginStroke() {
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
            let lp = MTLRenderPassDescriptor()
            lp.colorAttachments[0].texture = layer
            lp.colorAttachments[0].loadAction = .load
            lp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: lp) {
                drawStamps(enc, contact, pso: layerPSO)
                enc.endEncoding()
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
            var u = SIMD4<Float>(0.72, 0, 0, 0)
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

        if !contact.isEmpty, let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: layer, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: bx0, y: by0, z: 0),
                      sourceSize: MTLSize(width: bx1 - bx0, height: by1 - by0, depth: 1),
                      to: layerDone, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: bx0, y: by0, z: 0))
            blit.endEncoding()
        }

        // Leave room for the ink to creep outwards.
        let pad: Float = 110
        let x0 = max(0, Int(bounds.min.x - pad)), y0 = max(0, Int(bounds.min.y - pad))
        let x1 = min(width, Int(bounds.max.x + pad)), y1 = min(height, Int(bounds.max.y + pad))
        guard x1 > x0, y1 > y0 else { return }
        if let box = liveBox {
            liveBox = (min(box.x0, x0), min(box.y0, y0), max(box.x1, x1), max(box.y1, y1))
        } else {
            liveBox = (x0, y0, x1, y1)
            simClock = 0
        }
        liveUntil = now + dryingTime
        if stepOpen {
            if let box = stepBox {
                stepBox = (min(box.x0, x0), min(box.y0, y0), max(box.x1, x1), max(box.y1, y1))
            } else {
                stepBox = (x0, y0, x1, y1)
            }
        }
    }

    private func stepUniforms(settle: Bool) -> StepUniforms {
        let absorb = Float(paper.absorbency)
        let dt = Float(stepDT)
        return StepUniforms(
            a: SIMD4(0.085 * pow(absorb, 1.15), 0.8, 0.28, evaporation * dt),
            b: SIMD4((0.2 + 1.4 * evaporation) * dt, settle ? 1 : 0, 3.0, 0))
    }

    private func encodeStep(_ cb: MTLCommandBuffer, settle: Bool, box: (x0: Int, y0: Int, x1: Int, y1: Int)?) {
        guard let paperTex else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = wet[1 - cur]
        rp.colorAttachments[1].texture = dry[1 - cur]
        for i in 0..<2 {
            rp.colorAttachments[i].loadAction = box == nil ? .dontCare : .load
            rp.colorAttachments[i].storeAction = .store
        }
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = stepUniforms(settle: settle)
        enc.setRenderPipelineState(stepPSO)
        if let box {
            enc.setScissorRect(MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
        }
        enc.setFragmentTexture(wet[cur], index: 0)
        enc.setFragmentTexture(dry[cur], index: 1)
        enc.setFragmentTexture(paperTex, index: 2)
        enc.setFragmentBytes(&u, length: MemoryLayout<StepUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Advances capillary flow and drying by `dt` seconds of wall time.
    func encodeSimulation(into cb: MTLCommandBuffer, dt: Double, now: CFTimeInterval) {
        guard let box = liveBox else { return }
        if now > liveUntil {
            liveBox = nil
            return
        }
        simClock += min(dt, 0.05)
        var steps = 0
        while simClock >= stepDT, steps < 6 {
            simClock -= stepDT
            steps += 1
            encodeStep(cb, settle: false, box: box)
            cur = 1 - cur
        }
        if steps == 6 { simClock = 0 }
    }

    func encodeComposite(into cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, rect: SIMD4<Float>, shadow: Bool) {
        guard let paperTex, let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let gold = paper.flecks > 0
        var u = CompositeUniforms(
            rect: rect,
            tint: SIMD4(paper.tint.vec, Float(paper.fiber)),
            guide: SIMD4(guide.style.shaderIndex, Float(guide.rows), Float(guide.cols), Float(guide.margin)),
            guideColor: SIMD4(paper.guide.vec, gold ? 0.75 : 0.55),
            hover: hover,
            misc: SIMD4(Float(paper.flecks), shadow ? 1 : 0, Float(width) / Float(max(height, 1)), 0))
        enc.setRenderPipelineState(compositePSO)
        enc.setFragmentTexture(wet[cur], index: 0)
        enc.setFragmentTexture(dry[cur], index: 1)
        enc.setFragmentTexture(paperTex, index: 2)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    // MARK: Saving & loading

    /// The whole ink layer with everything settled, as raw RGBA16F. Does not disturb the live sheet.
    func inkData() -> Data? {
        guard !wet.isEmpty, let cb = queue.makeCommandBuffer() else { return nil }
        // Settle into the spare pair; the next simulation step overwrites it anyway.
        encodeStep(cb, settle: true, box: nil)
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
        data.withUnsafeBytes { raw in
            for tex in dry {
                tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * 8)
            }
        }
    }

    /// Renders the sheet (paper, guides and ink) to an image.
    func image(maxSide: Int) -> UIImage? {
        guard !wet.isEmpty, let cb = queue.makeCommandBuffer() else { return nil }
        let scale = min(1, Double(maxSide) / Double(max(width, height)))
        let w = max(1, Int(Double(width) * scale)), h = max(1, Int(Double(height) * scale))
        let target = makeTexture(.bgra8Unorm, w, h)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        let savedHover = hover
        hover = .zero
        encodeComposite(into: cb, pass: rp, rect: SIMD4(0, 0, Float(w), Float(h)), shadow: false)
        hover = savedHover
        cb.commit()
        cb.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        target.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

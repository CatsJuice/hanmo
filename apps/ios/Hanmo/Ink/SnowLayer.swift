import Metal
import QuartzCore
import UIKit
import simd

/// 特效：雪. Flakes fall down the sheet and settle on the upper edges of whatever is written
/// there, piling up into drifts that lap a little way over the ink. The snow is a layer of its
/// own, drawn over the finished picture: the sheet's ink never knows about it, so it can be
/// switched off, left out of a shared picture, and is not saved with the work.
///
/// The sheet is divided into a coarse grid, a few cells to the depth of the deepest drift.
/// `ink` says which cells are written on (read back from the sheet when it changes), `snow`
/// how deep the snow lies on each cell that is the top of a stroke, and `mask` is the picture
/// of all that snow which the shader smooths, cuts out and lights. Only the handful of cells a
/// flake lands on are repainted and sent to the GPU, so a snowed-in page costs no more per
/// frame than a bare one.
final class SnowLayer {
    typealias Box = PaperRenderer.Box

    /// Layout must match `Speck` in Snow.metal.
    private struct Speck {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
    }

    private struct Uniforms {
        var rect: SIMD4<Float>
        var view: SIMD4<Float>
        var grid: SIMD4<Float>
    }

    private struct Flake {
        var x: Float, y: Float
        var radius: Float
        var fall: Float
        var phase: Float, swing: Float, reach: Float
        var alpha: Float
        var seed: Float
        /// Over ink or snow it could not settle on: it falls on past.
        var passing = false
    }

    /// A flake between the lens and the sheet, out of focus: the sheet is what is in focus, so
    /// the nearer one comes the bigger, softer and fainter it is, and the faster it crosses the
    /// view. They never reach the sheet. Measured in view units (the short side of the view),
    /// from its top left, so they stay with the screen while the sheet is slid or zoomed.
    private struct Drift {
        var u: Float, v: Float
        /// 0 at the sheet, 1 at the lens.
        var z: Float
        var radius: Float
        var fall: Float
        var phase: Float, swing: Float, reach: Float
        var alpha: Float
        var soft: Float
        var defocus: Float
        var seed: Float
    }

    private let device: MTLDevice
    private let capPSO: MTLRenderPipelineState
    private let speckPSO: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var speckBuffers: [MTLBuffer] = []
    private var speckTurn = 0
    private static let maxSpecks = 2048
    /// Grids are laid out here, off the main thread: reading a whole sheet's ink and heaping
    /// the snow on it again is too much to do between two frames.
    private static let builder = DispatchQueue(label: "so.oooo.hanmo.snow", qos: .userInitiated)

    /// 0…1: how big the flakes are and how deep the snow can lie.
    var size: Double {
        didSet {
            // Laid out again on a coming frame, not at every step of a slider.
            if size != oldValue, sheetW > 0 { resizing = true }
        }
    }
    /// Snowing, or stopped and melting away.
    var on = true
    private var opacity: Float = 0
    /// Still to be drawn: snowing, or not yet melted.
    var isLive: Bool { on || opacity > 0 }

    private var sheetW: Float = 0, sheetH: Float = 0
    /// The deepest the snow lies, in sheet pixels.
    private var depthPx: Float = 0
    /// The snow as it lies, and the one drawn. While it is laid out again at another size
    /// this is still the old one, and goes on gathering snow, until the new one is ready:
    /// the drifts change depth without going away in between.
    private var grid: SnowGrid?
    /// A sheet was laid out and has no grid yet: how full its drifts are to start.
    private var awaiting: Float?
    /// The size was changed and the grid is still the old size's.
    private var resizing = false
    private var lastResize: CFTimeInterval = 0
    /// A grid is being laid out, this full.
    private var building = false
    private var settling: Float = 0
    /// The ink changed while it was.
    private var stale = false
    /// Goes up when the sheet is laid out again; a grid for the old one is thrown away.
    private var generation = 0

    private var flakes: [Flake] = []
    /// Nearest last, so that they are drawn over the ones behind them.
    private var drifts: [Drift] = []
    /// The whole view, in sheet pixels, as of the last step: where the drifts are drawn.
    private var view: (min: SIMD2<Float>, max: SIMD2<Float>) = (.zero, .zero)
    private var clumps: [SnowClump] = []
    private var needsFlakes = true
    /// Fine snow too small to see falling, owed to the sheet.
    private var dust: Float = 0

    /// Sheet pixels whose ink may have changed since it was last read.
    private var inkDirty: Box?
    private var sensing = false
    private var lastSense: CFTimeInterval = 0

    init?(device: MTLDevice, size: Double) {
        guard let library = device.makeDefaultLibrary() else { return nil }
        self.device = device
        self.size = size
        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let a = d.colorAttachments[0]!
            a.pixelFormat = .bgra8Unorm
            // Premultiplied, like the picture under it.
            a.isBlendingEnabled = true
            a.sourceRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .one
            a.destinationRGBBlendFactor = .oneMinusSourceAlpha
            a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let cap = pipeline("snow_fs_vert", "snow_cap_frag"),
              let speck = pipeline("snow_speck_vert", "snow_speck_frag"),
              let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
        capPSO = cap
        speckPSO = speck
        self.sampler = sampler
        for _ in 0..<3 {
            guard let buffer = device.makeBuffer(length: Self.maxSpecks * MemoryLayout<Speck>.stride, options: .storageModeShared) else { return nil }
            speckBuffers.append(buffer)
        }
    }

    // MARK: Laying out

    /// A sheet of `width` by `height` sheet pixels. `settled` 0…1 is how full its drifts are
    /// to begin with: none on a fresh sheet, as they were left on one that was put away.
    func layOut(width: Int, height: Int, settled: Float = 0) {
        sheetW = Float(width)
        sheetH = Float(height)
        generation += 1
        grid = nil
        building = false
        resizing = false
        sensing = false
        inkDirty = nil
        awaiting = max(0, min(1, settled))
        flakes.removeAll()
        drifts.removeAll()
        clumps.removeAll()
        needsFlakes = true
        dust = 0
        depthPx = 0
        setDepth()
    }

    /// How full the drifts are, taken all together, 0…1.
    var fill: Double {
        // Laid out and not yet read: as full as it is about to be made.
        guard let grid else { return Double(awaiting ?? (building ? settling : 0)) }
        return Double(grid.fill())
    }

    /// The depth for the size as it is now. Flakes in the air grow or shrink where they are.
    private func setDepth() {
        let was = depthPx
        depthPx = min(sheetW, sheetH) * Float(0.005 + 0.023 * size)
        guard was > 0, was != depthPx else { return }
        for i in flakes.indices {
            flakes[i].radius *= depthPx / was
            flakes[i].passing = false
        }
    }

    /// Starts on a grid for the sheet and the size as they are now, `settled` full. Its ink
    /// is read through `cb`; the rest is done off the main thread, and the grid on screen
    /// stays until this one is ready.
    private func build(settled: Float, now: CFTimeInterval, renderer: PaperRenderer, into cb: MTLCommandBuffer) {
        setDepth()
        guard let made = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx) else { return }
        renderer.encodeInkCover(into: cb, target: made.coverTex,
                                scissor: MTLScissorRect(x: 0, y: 0, width: made.cols, height: made.rows))
        building = true
        settling = settled
        stale = false
        lastResize = now
        let generation = generation
        cb.addCompletedHandler { [weak self] _ in
            Self.builder.async {
                made.fillIn(settled: settled)
                DispatchQueue.main.async {
                    guard let self, self.generation == generation else { return }
                    self.building = false
                    self.grid = made
                    self.sensing = false
                    // Whatever was written or rubbed out meanwhile is looked at again.
                    self.inkDirty = self.stale ? (0, 0, Int(self.sheetW), Int(self.sheetH)) : nil
                }
            }
        }
    }

    /// The ink inside `box` (sheet pixels) may have changed; nil for the whole sheet.
    func inkChanged(_ box: Box? = nil) {
        guard sheetW > 0 else { return }
        if building { stale = true }
        guard grid != nil else { return }
        let b = box ?? (0, 0, Int(sheetW), Int(sheetH))
        guard let old = inkDirty else {
            inkDirty = b
            return
        }
        inkDirty = (min(old.x0, b.x0), min(old.y0, b.y0), max(old.x1, b.x1), max(old.y1, b.y1))
    }

    // MARK: Each frame

    private func newFlake(in lo: SIMD2<Float>, _ hi: SIMD2<Float>, anywhere: Bool) -> Flake {
        let short = min(sheetW, sheetH)
        let big = Float.random(in: 0...1)
        let radius = depthPx * (0.17 + 0.23 * big * big)
        let span = hi.y - lo.y
        return Flake(x: Float.random(in: (lo.x - 0.06 * short)...(hi.x + 0.06 * short)),
                     y: anywhere ? Float.random(in: (lo.y - span)...lo.y) : lo.y - radius - Float.random(in: 0...(0.05 * span)),
                     radius: radius,
                     fall: short * (0.075 + 0.085 * big + 0.03 * Float.random(in: 0...1)) * Float(0.85 + 0.5 * size),
                     phase: Float.random(in: 0...(2 * .pi)),
                     swing: Float.random(in: 0.6...1.8),
                     reach: short * Float.random(in: 0.006...0.03),
                     alpha: 0.78 + 0.22 * big,
                     seed: Float.random(in: 0...1))
    }

    /// A flake out of focus, at depth `z`, somewhere in a view `w` by `h` view units.
    private func newDrift(z: Float, w: Float, h: Float, anywhere: Bool) -> Drift {
        let near = z * z
        let radius = (0.004 + 0.014 * z + 0.11 * near * z) * Float(0.75 + 0.5 * size) * Float.random(in: 0.8...1.2)
        // Blurred the more the further it is from the sheet it is focused on.
        let defocus = min(1, max(0, (z - 0.12) / 0.7))
        // Seen from closer, the same fall crosses more of the view: one by the lens is gone in
        // a blink.
        let pace = 1 / (1 - 0.9 * z)
        return Drift(u: Float.random(in: -0.1...(w + 0.1)),
                     v: anywhere ? Float.random(in: -radius...h) : -radius - Float.random(in: 0...(0.15 * h)),
                     z: z,
                     radius: radius,
                     fall: (0.11 + 0.05 * Float.random(in: 0...1)) * pace * Float(0.85 + 0.5 * size),
                     phase: Float.random(in: 0...(2 * .pi)),
                     swing: Float.random(in: 0.5...1.5),
                     reach: Float.random(in: 0.008...0.03) * pace,
                     // A big blur spreads the same light thin.
                     alpha: (0.9 / (1 + 4.5 * defocus * defocus)) * Float.random(in: 0.85...1),
                     soft: 0.6 + 0.4 * defocus,
                     defocus: defocus,
                     seed: Float.random(in: 0...1))
    }

    /// Moves the flakes out of focus on by `step` seconds, in a view `w` by `h` view units.
    private func drift(step: Float, now: CFTimeInterval, w: Float, h: Float) {
        if on, drifts.isEmpty {
            let wanted = Int((42 - 14 * size).rounded())
            // Most of them far back, a few close to the lens.
            drifts = (0..<wanted).map { _ in newDrift(z: 0.14 + 0.86 * pow(Float.random(in: 0...1), 1.35), w: w, h: h, anywhere: true) }
            drifts.sort { $0.z < $1.z }
        }
        let wind = 0.02 * sin(Float(now) * 0.23)
        var i = 0
        while i < drifts.count {
            var f = drifts[i]
            f.phase += f.swing * step
            f.u += (wind / (1 - 0.9 * f.z) + f.reach * sin(f.phase)) * step
            f.v += f.fall * step
            if f.v - f.radius > h || f.u < -0.3 || f.u > w + 0.3 {
                if !on {
                    drifts.remove(at: i)
                    continue
                }
                // Back in at the top, as near as it was: the order they are drawn in holds.
                f = newDrift(z: f.z, w: w, h: h, anywhere: false)
            }
            drifts[i] = f
            i += 1
        }
    }

    /// Moves the snow on by `dt` seconds. `visible` is the part of the sheet's plane on screen,
    /// in sheet pixels (it runs past the sheet where the desk shows): flakes fall through all
    /// of it. Reads the ink again through `cb` when it has changed.
    func advance(dt: Double, now: CFTimeInterval, visible: (min: SIMD2<Float>, max: SIMD2<Float>),
                 renderer: PaperRenderer, into cb: MTLCommandBuffer) {
        guard sheetW > 0, sheetH > 0 else { return }
        let step = Float(min(dt, 0.05))
        if !building {
            if let settled = awaiting {
                awaiting = nil
                resizing = false
                build(settled: settled, now: now, renderer: renderer, into: cb)
            } else if resizing, now - lastResize > 0.12 {
                resizing = false
                // What has fallen so far stays fallen, at the new depth: about as full as the
                // drifts are now, taken all together.
                build(settled: grid?.fill(every: 6) ?? 0, now: now, renderer: renderer, into: cb)
            }
        }
        opacity = max(0, min(1, opacity + step / (on ? 0.4 : 0.7) * (on ? 1 : -1)))

        if let g = grid, let dirty = inkDirty, !sensing, now - lastSense > 0.08 {
            let box: Box = (max(0, Int(Float(dirty.x0) / g.cellW) - 1), max(0, Int(Float(dirty.y0) / g.cellH) - 1),
                            min(g.cols, Int((Float(dirty.x1) / g.cellW).rounded(.up)) + 1),
                            min(g.rows, Int((Float(dirty.y1) / g.cellH).rounded(.up)) + 1))
            inkDirty = nil
            if box.x1 > box.x0, box.y1 > box.y0 {
                renderer.encodeInkCover(into: cb, target: g.coverTex,
                                        scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
                sensing = true
                lastSense = now
                cb.addCompletedHandler { [weak self] _ in
                    DispatchQueue.main.async {
                        // Another grid has taken its place since: the reading is of no use.
                        guard let self, self.grid === g else { return }
                        self.sensing = false
                        g.read(box)
                        if !g.fallen.isEmpty {
                            self.clumps.append(contentsOf: g.fallen.prefix(max(0, 900 - self.clumps.count)))
                            g.fallen.removeAll(keepingCapacity: true)
                        }
                    }
                }
            }
        }

        let lo = visible.min, hi = visible.max
        guard hi.x > lo.x, hi.y > lo.y else { return }
        let short = min(sheetW, sheetH)

        // The view is all that is visible here: the flakes out of focus fall through it.
        view = visible
        let unit = min(hi.x - lo.x, hi.y - lo.y)
        drift(step: step, now: now, w: (hi.x - lo.x) / unit, h: (hi.y - lo.y) / unit)

        if on {
            let wanted = Int(240 - 110 * size)
            if needsFlakes {
                needsFlakes = false
                flakes = (0..<wanted).map { _ in newFlake(in: lo, hi, anywhere: true) }
            }
            while flakes.count < wanted { flakes.append(newFlake(in: lo, hi, anywhere: false)) }
            if flakes.count > wanted { flakes.removeLast(flakes.count - wanted) }

            // The fine snow nobody sees falling: it finds a ledge straight down from somewhere
            // on the sheet, so a stroke under open paper gathers more than one under another.
            // Past the bottom it comes round to the top again: none of it is lost while a
            // ledge in its column has room.
            if let g = grid {
                dust += step * Float(g.cols) * 0.3
                while dust >= 1 {
                    dust -= 1
                    let x = Int.random(in: 0..<g.cols)
                    var y = Int.random(in: 0..<g.rows)
                    for _ in 0..<g.rows {
                        if g.isLedge(x, y), g.settle(x, y, amount: g.depth * 0.075, spread: 3) { break }
                        y = y + 1 == g.rows ? 0 : y + 1
                    }
                }
            }
        }

        let wind = short * 0.018 * sin(Float(now) * 0.23)
        var i = 0
        while i < flakes.count {
            var f = flakes[i]
            f.phase += f.swing * step
            f.x += (wind + f.reach * sin(f.phase)) * step
            f.y += f.fall * step
            var gone = f.y - f.radius > hi.y
            // The sheet was slid or zoomed from under it.
            let astray = f.x < lo.x - 0.2 * short || f.x > hi.x + 0.2 * short || f.y < lo.y - 1.3 * (hi.y - lo.y)
            if !gone, on, let g = grid {
                let cx = Int((f.x / g.cellW).rounded(.down)), cy = Int((f.y / g.cellH).rounded(.down))
                if cx >= 0, cx < g.cols, cy >= 0, cy < g.rows {
                    let c = cy * g.cols + cx
                    let onInk = g.ink[c] >= SnowGrid.solid
                    if onInk || g.mask[c] > 128 {
                        if !f.passing {
                            // Up to the top of the stroke it fell into, or down through the
                            // snow to the stroke that holds it.
                            var y = cy
                            var tries = Int(g.depth) + 4
                            if onInk {
                                while y > 0, g.ink[(y - 1) * g.cols + cx] >= SnowGrid.solid, tries > 0 { y -= 1; tries -= 1 }
                            } else {
                                while y < g.rows - 1, g.ink[y * g.cols + cx] < SnowGrid.solid, tries > 0 { y += 1; tries -= 1 }
                            }
                            if g.isLedge(cx, y), g.settle(cx, y, amount: g.depth * 0.12, spread: max(2, Int(f.radius / g.cellW * 1.6 + 0.5))) {
                                gone = true
                            } else {
                                f.passing = true
                            }
                        }
                    } else {
                        f.passing = false
                    }
                }
            }
            if gone || astray {
                if on {
                    flakes[i] = newFlake(in: lo, hi, anywhere: false)
                    // One that strayed comes back anywhere, not in a row along the top.
                    if astray, !gone { flakes[i].y = Float.random(in: lo.y...hi.y) }
                    i += 1
                } else {
                    flakes.remove(at: i)
                }
            } else {
                flakes[i] = f
                i += 1
            }
        }

        if !clumps.isEmpty {
            let gravity = 2.6 * short
            clumps = clumps.compactMap { clump in
                var c = clump
                if c.wait > 0 {
                    c.wait -= step
                    return c
                }
                c.vy += gravity * step
                c.x += c.vx * step
                c.y += c.vy * step
                return c.y - c.radius > max(hi.y, sheetH) ? nil : c
            }
        }
        grid?.flush()
    }

    private func uniforms(rect: SIMD4<Float>, target: MTLTexture, opacity: Float) -> Uniforms {
        Uniforms(rect: rect, view: SIMD4(Float(target.width), Float(target.height), opacity, 0),
                 grid: SIMD4(Float(grid?.cols ?? 1), Float(grid?.rows ?? 1), sheetW, sheetH))
    }

    private func drawCaps(_ enc: MTLRenderCommandEncoder, rect: SIMD4<Float>, target: MTLTexture, uniforms u: inout Uniforms) {
        guard let grid, grid.hasSnow else { return }
        let maskTex = grid.maskTex
        let x0 = max(0, Int(rect.x.rounded(.down))), y0 = max(0, Int(rect.y.rounded(.down)))
        let x1 = min(target.width, Int((rect.x + rect.z).rounded(.up))), y1 = min(target.height, Int((rect.y + rect.w).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        enc.setRenderPipelineState(capPSO)
        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        enc.setFragmentTexture(maskTex, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height))
    }

    /// Draws the snow over the picture already in `target`; `rect` is where the sheet lies in it.
    func encode(into cb: MTLCommandBuffer, target: MTLTexture, rect: SIMD4<Float>) {
        guard sheetW > 0, opacity > 0 else { return }
        let count = min(Self.maxSpecks, flakes.count + drifts.count + clumps.count)
        guard grid?.hasSnow == true || count > 0 else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = uniforms(rect: rect, target: target, opacity: opacity)
        drawCaps(enc, rect: rect, target: target, uniforms: &u)
        if count > 0 {
            // The buffers take turns, so one the GPU is still reading is not written over.
            speckTurn = (speckTurn + 1) % speckBuffers.count
            let buffer = speckBuffers[speckTurn]
            let specks = buffer.contents().bindMemory(to: Speck.self, capacity: Self.maxSpecks)
            var n = 0
            for c in clumps where n < count {
                specks[n] = Speck(a: SIMD4(c.x, c.y, c.radius, 1), b: SIMD4(0.3, c.seed, 0, 0))
                n += 1
            }
            for f in flakes where n < count {
                specks[n] = Speck(a: SIMD4(f.x, f.y, f.radius, f.alpha), b: SIMD4(0.45, f.seed, 0, 0))
                n += 1
            }
            // Out of focus, in front of the sheet: drawn last, the nearest over the rest.
            let o = view.min, unit = min(view.max.x - view.min.x, view.max.y - view.min.y)
            for f in drifts where n < count {
                specks[n] = Speck(a: SIMD4(o.x + f.u * unit, o.y + f.v * unit, f.radius * unit, f.alpha),
                                  b: SIMD4(f.soft, f.seed, f.defocus, 0))
                n += 1
            }
            enc.setRenderPipelineState(speckPSO)
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
        }
        enc.endEncoding()
    }

    /// The snow lying on the sheet, on a clear ground (premultiplied), `width` by `height`:
    /// to be laid over a picture of the sheet. Flakes in the air are left out.
    func still(width: Int, height: Int, queue: MTLCommandQueue) -> CGImage? {
        guard grid?.hasSnow == true, width > 0, height > 0, let cb = queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d) else { return nil }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return nil }
        let rect = SIMD4<Float>(0, 0, Float(width), Float(height))
        var u = uniforms(rect: rect, target: target, opacity: 1)
        drawCaps(enc, rect: rect, target: target, uniforms: &u)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Snow knocked off a stroke, on its way off the sheet.
private struct SnowClump {
    var x: Float, y: Float
    var vx: Float, vy: Float
    var radius: Float
    /// Seconds before it lets go.
    var wait: Float
    var seed: Float
}

/// The snow lying on one sheet at one size: the grid, what is written under it, and the mask
/// the shader draws. Laid out and filled off the main thread, then used on it alone.
private final class SnowGrid {
    typealias Box = PaperRenderer.Box

    /// A cell with this much ink over it holds snow up.
    static let solid: UInt8 = 90

    let cols: Int, rows: Int
    /// Sheet pixels to a cell.
    let cellW: Float, cellH: Float
    /// The deepest the snow lies, in cells.
    let depth: Float
    private let sheetW: Float, sheetH: Float
    let maskTex: MTLTexture
    /// The ink's cover is drawn into this, a cell to a pixel, and read from it.
    let coverTex: MTLTexture
    private(set) var ink: [UInt8] = []
    private var snow: [Float] = []
    private(set) var mask: [UInt8] = []
    private(set) var hasSnow = false
    private var dirtyMask: [Box] = []
    /// A lump being gathered from neighbouring cells that lost their footing.
    private var shedding: (x: Int, y: Int, first: Int, sum: Float, top: Float)?
    /// Lumps that have come off, for the layer to let fall.
    var fallen: [SnowClump] = []
    private var incoming: [UInt8] = []

    init?(device: MTLDevice, sheetW: Float, sheetH: Float, depthPx: Float) {
        guard sheetW > 0, sheetH > 0, depthPx > 0 else { return nil }
        // Eight cells to the deepest drift, or fewer on a sheet that would need too many.
        var cell = depthPx / 8
        let wanted = Double(sheetW / cell) * Double(sheetH / cell)
        if wanted > 900_000 { cell *= Float((wanted / 900_000).squareRoot()) }
        cols = max(8, Int((sheetW / cell).rounded()))
        rows = max(8, Int((sheetH / cell).rounded()))
        cellW = sheetW / Float(cols)
        cellH = sheetH / Float(rows)
        depth = depthPx / cellH
        self.sheetW = sheetW
        self.sheetH = sheetH
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cols, height: rows, mipmapped: false)
        d.storageMode = .shared
        d.usage = [.shaderRead]
        guard let maskTex = device.makeTexture(descriptor: d) else { return nil }
        d.usage = [.shaderRead, .renderTarget]
        guard let coverTex = device.makeTexture(descriptor: d) else { return nil }
        self.maskTex = maskTex
        self.coverTex = coverTex
    }

    /// Takes the whole sheet's ink as just drawn into `coverTex` and heaps the drifts
    /// `settled` full on it. Off the main thread, before anything else is asked of the grid.
    func fillIn(settled: Float) {
        ink = [UInt8](repeating: 0, count: cols * rows)
        snow = [Float](repeating: 0, count: cols * rows)
        mask = [UInt8](repeating: 0, count: cols * rows)
        ink.withUnsafeMutableBytes { raw in
            coverTex.getBytes(raw.baseAddress!, bytesPerRow: cols, from: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0)
        }
        if settled > 0 {
            for y in 0..<rows {
                for x in 0..<cols where isLedge(x, y) {
                    let h = room(x, y) * settled
                    if h > 0 {
                        snow[y * cols + x] = h
                        hasSnow = true
                    }
                }
            }
            if hasSnow { repaint((0, 0, cols, rows)) }
        }
        dirtyMask.removeAll()
        maskTex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: mask, bytesPerRow: cols)
    }

    /// How full the drifts are, taken all together, 0…1; from every `step`th column when a
    /// rough answer will do.
    func fill(every step: Int = 1) -> Float {
        guard hasSnow else { return 0 }
        var lying: Float = 0, most: Float = 0
        for x in stride(from: 0, to: cols, by: step) {
            for y in 0..<rows where isLedge(x, y) {
                lying += snow[y * cols + x]
                most += room(x, y)
            }
        }
        return most > 0 ? min(1, lying / most) : 0
    }

    // MARK: The grid

    @inline(__always)
    func isLedge(_ x: Int, _ y: Int) -> Bool {
        ink[y * cols + x] >= Self.solid && (y == 0 || ink[(y - 1) * cols + x] < Self.solid)
    }

    /// The top of a stroke in column `x`, at `y` or within `reach` cells of it.
    private func ledge(near y: Int, column x: Int, reach: Int) -> Int? {
        guard x >= 0, x < cols else { return nil }
        if y >= 0, y < rows, isLedge(x, y) { return y }
        guard reach > 0 else { return nil }
        for d in 1...reach {
            if y - d >= 0, y - d < rows, isLedge(x, y - d) { return y - d }
            if y + d >= 0, y + d < rows, isLedge(x, y + d) { return y + d }
        }
        return nil
    }

    private func lattice(_ i: Int, _ j: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ j &* 668_265_263)
        n = (n ^ (n >> 13)) &* 1_274_126_177
        return Float((n ^ (n >> 16)) & 0xffff) / 65535
    }

    /// A slow wave over the sheet, 0…1: drifts are deeper in some places than in others.
    private func swell(_ x: Int, _ y: Int) -> Float {
        let k = 1 / (depth * 1.7)
        let fx = Float(x) * k, fy = Float(y) * k
        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
        var tx = fx - Float(ix), ty = fy - Float(iy)
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let a = lattice(ix, iy), b = lattice(ix + 1, iy), c = lattice(ix, iy + 1), d = lattice(ix + 1, iy + 1)
        return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty
    }

    /// How thick the stroke is under the ledge at (x, y), in cells: the lesser of how far it
    /// runs down from there and how far across, half way down. Only looked into as far as
    /// matters to the deepest drift.
    private func girth(_ x: Int, _ y: Int) -> Float {
        let far = Int(depth / 0.68) + 2
        var down = 1
        while down < far, y + down < rows, ink[(y + down) * cols + x] >= Self.solid { down += 1 }
        guard down < far else {
            // Deep enough: it is as thick as it is wide.
            return Float(min(far, across(x, y + far / 2, far)))
        }
        return Float(min(down, across(x, y + down / 2, far)))
    }

    /// How many cells of ink lie in a row through (x, y), counted no further than `far`.
    private func across(_ x: Int, _ y: Int, _ far: Int) -> Int {
        guard y < rows else { return far }
        let row = y * cols
        var n = 1, l = x - 1, r = x + 1
        while n < far, l >= 0, ink[row + l] >= Self.solid { n += 1; l -= 1 }
        while n < far, r < cols, ink[row + r] >= Self.solid { n += 1; r += 1 }
        return n
    }

    /// How deep the snow can lie on the ledge at (x, y), in cells: the full depth on a level
    /// top, less the steeper the edge runs and towards the end of a stroke.
    private func room(_ x: Int, _ y: Int) -> Float {
        func steep(_ dx: Int) -> Float {
            guard let other = ledge(near: y, column: x + dx, reach: 7) else { return 3 }
            return Float(abs(other - y)) / 2
        }
        let flat = min(1, 1 - 0.26 * (steep(-2) + steep(2)) / 2)
        // Nothing stays on an edge that is all but upright.
        guard flat >= 0.3 else { return 0 }
        // A thin stroke carries a thin drift: about two thirds of its own width, so that heavy
        // snow does not bury fine writing.
        return min(depth * flat * (0.66 + 0.5 * swell(x, y)), max(1.3, 0.68 * girth(x, y)))
    }

    /// Lays `amount` cells of snow on the ledge at (x, y) and, thinning out, on the ledges
    /// beside it. False when the ledge is full.
    func settle(_ x: Int, _ y: Int, amount: Float, spread: Int) -> Bool {
        let i = y * cols + x
        let most = room(x, y)
        guard most > 0, snow[i] < most * 0.97 else { return false }
        var lowest = y, highest = y
        var at = y
        for side in [-1, 1] {
            at = y
            for step in (side == -1 ? 0 : 1)...spread {
                let xx = x + side * step
                guard let yy = ledge(near: at, column: xx, reach: 2) else { break }
                at = yy
                let t = Float(step) / Float(spread + 1)
                let j = yy * cols + xx
                let full = room(xx, yy)
                if snow[j] < full { snow[j] = min(full, snow[j] + amount * (0.5 + 0.5 * cos(t * .pi))) }
                lowest = max(lowest, yy)
                highest = min(highest, yy)
            }
        }
        hasSnow = true
        repaint((x - spread - 2, highest - Int(depth) - 3, x + spread + 3, lowest + 5))
        return true
    }

    /// Draws the snow inside `box` (cells) into the mask again.
    private func repaint(_ box: Box) {
        let x0 = max(0, box.x0), y0 = max(0, box.y0), x1 = min(cols, box.x1), y1 = min(rows, box.y1)
        guard x1 > x0, y1 > y0 else { return }
        let lap = 0.3 * depth
        // Ledges outside the box whose snow reaches into it.
        let from = max(0, y0 - Int(lap) - 3), to = min(rows, y1 + Int(depth * 1.2) + 4)
        for x in x0..<x1 {
            for y in y0..<y1 { mask[y * cols + x] = 0 }
            for y in from..<to {
                let h = snow[y * cols + x]
                guard h > 0 else { continue }
                // From the top of the drift down to a little way over the ink. Both run with
                // their neighbours': a stroke's edge climbs a cell at a time, the snow on it
                // does not.
                var top = (Float(y) - h) * 2, base = Float(y) * 2, weight: Float = 2
                var left = y, right = y
                for d in 1...2 {
                    let k: Float = d == 1 ? 1.5 : 0.75
                    if let yy = ledge(near: left, column: x - d, reach: 2), snow[yy * cols + x - d] > 0 {
                        left = yy
                        top += (Float(yy) - snow[yy * cols + x - d]) * k
                        base += Float(yy) * k
                        weight += k
                    }
                    if let yy = ledge(near: right, column: x + d, reach: 2), snow[yy * cols + x + d] > 0 {
                        right = yy
                        top += (Float(yy) - snow[yy * cols + x + d]) * k
                        base += Float(yy) * k
                        weight += k
                    }
                }
                top /= weight
                let bottom = max(base / weight, Float(y)) + min(0.3 * h + 0.2, lap)
                let a = max(y0, Int(top.rounded(.down))), b = min(y1, Int(bottom.rounded(.up)))
                guard b > a else { continue }
                for c in a..<b {
                    let covered = min(bottom, Float(c + 1)) - max(top, Float(c))
                    let value = UInt8(max(0, min(255, covered * 255)))
                    if value > mask[c * cols + x] { mask[c * cols + x] = value }
                }
            }
        }
        dirtyMask.append((x0, y0, x1, y1))
    }

    /// Sends the cells of the mask that were drawn again to the GPU.
    func flush() {
        guard !dirtyMask.isEmpty else { return }
        var boxes = dirtyMask
        dirtyMask.removeAll(keepingCapacity: true)
        if boxes.count > 24 {
            var all = boxes[0]
            for b in boxes.dropFirst() { all = (min(all.x0, b.x0), min(all.y0, b.y0), max(all.x1, b.x1), max(all.y1, b.y1)) }
            boxes = [all]
        }
        mask.withUnsafeBytes { raw in
            for b in boxes {
                maskTex.replace(region: MTLRegionMake2D(b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0), mipmapLevel: 0,
                                withBytes: raw.baseAddress! + b.y0 * cols + b.x0, bytesPerRow: cols)
            }
        }
    }

    // MARK: Reading the ink

    /// Takes the ink's cover inside `box` (cells) as just drawn, and deals with the snow whose
    /// stroke is no longer under it: rubbed out, taken back, or written over. Only the cells
    /// that went from ink to paper or back are gone over, however much was read.
    func read(_ box: Box) {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0, !ink.isEmpty else { return }
        if incoming.count < w * h { incoming = [UInt8](repeating: 0, count: w * h) }
        incoming.withUnsafeMutableBytes { raw in
            coverTex.getBytes(raw.baseAddress!, bytesPerRow: w, from: MTLRegionMake2D(box.x0, box.y0, w, h), mipmapLevel: 0)
        }
        var x0 = Int.max, x1 = -1, y0 = Int.max, bottom = -1
        let solid = Self.solid, cols = cols
        ink.withUnsafeMutableBufferPointer { old in
            incoming.withUnsafeBufferPointer { new in
                for r in 0..<h {
                    let o = old.baseAddress! + (box.y0 + r) * cols + box.x0
                    let n = new.baseAddress! + r * w
                    guard memcmp(o, n, w) != 0 else { continue }
                    var first = -1, last = -1
                    for c in 0..<w where (o[c] >= solid) != (n[c] >= solid) {
                        if first < 0 { first = c }
                        last = c
                    }
                    memcpy(o, n, w)
                    guard first >= 0 else { continue }
                    x0 = min(x0, box.x0 + first)
                    x1 = max(x1, box.x0 + last + 1)
                    y0 = min(y0, box.y0 + r)
                    bottom = box.y0 + r + 1
                }
            }
        }
        guard bottom > y0, hasSnow else { return }
        // A cell is a ledge by the cell above it, so the row under the change may have changed too.
        let y1 = min(rows, bottom + 1)
        var lost = false
        for x in x0..<x1 {
            for y in y0..<y1 {
                let i = y * cols + x
                let height = snow[i]
                guard height > 0, !isLedge(x, y) else { continue }
                snow[i] = 0
                lost = true
                // Wet ink creeps: an edge that moved by a cell or two keeps its snow.
                var kept = false
                for dy in [-1, 1, -2, 2] where y + dy >= 0 && y + dy < rows {
                    let j = (y + dy) * cols + x
                    if isLedge(x, y + dy), snow[j] == 0 {
                        snow[j] = height
                        kept = true
                        break
                    }
                }
                if !kept { shed(x, y, height) }
            }
        }
        dropShed()
        if lost { repaint((x0 - 2, y0 - Int(depth * 1.2) - 3, x1 + 2, y1 + Int(0.3 * depth) + 3)) }
    }

    /// The snow on (x, y) has nothing under it any more: it goes into a lump with its
    /// neighbours' and falls.
    private func shed(_ x: Int, _ y: Int, _ height: Float) {
        if let s = shedding, x - s.x <= 1, abs(y - s.y) <= 3, x - s.first < 3 {
            shedding = (x, y, s.first, s.sum + height, min(s.top, Float(y) - height))
        } else {
            dropShed()
            shedding = (x, y, x, height, Float(y) - height)
        }
    }

    private func dropShed() {
        guard let s = shedding else { return }
        shedding = nil
                let radius = max(1.1, min(depth * 0.9, (s.sum / .pi).squareRoot() * 1.5))
        fallen.append(SnowClump(x: (Float(s.first + s.x) / 2 + 0.5) * cellW,
                            y: (s.top + Float(s.y)) / 2 * cellH,
                            vx: Float.random(in: -0.035...0.035) * min(sheetW, sheetH),
                            vy: 0,
                            radius: radius * cellW * Float.random(in: 0.8...1.1),
                            wait: Float.random(in: 0...0.18),
                            seed: Float.random(in: 0...1)))
    }
}

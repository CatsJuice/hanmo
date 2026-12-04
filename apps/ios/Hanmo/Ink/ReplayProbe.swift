#if DEBUG
import Foundation
import Metal

/// Debug check for playback: watches every frame of a replay for ink that goes missing.
///
/// `-replayProbe <loops>` turns it on for the next replay. Each frame it keeps what the screen
/// shows (the partially redrawn cache) and the whole sheet composited from scratch, and compares
/// both with the frame before. Ink only ever darkens the sheet while it is written; drying lifts
/// it slowly. So a pixel that brightens a lot from one frame to the next is ink that was lost.
///
/// - `-replayProbeSpeed <x>` plays at that speed.
/// - `-replayProbeJitter random|real|steady`: frame times drawn at random from a seeded mix with
///   the odd long stall (default), the display's own, or 1/120 s throughout.
/// - `-replayProbeSeed <n>` seeds the random frame times.
///
/// The frames are read back and compared off the main thread, so the CPU and the GPU overlap as
/// they do without the probe. When all loops are played it prints `REPLAYPROBE RESULT` and quits.
final class ReplayProbe {
    enum Jitter: String { case random, real, steady }

    let loops: Int
    let speed: Double
    let jitter: Jitter
    private(set) var loop = 0
    private var rng: UInt64

    private struct Slot {
        var shown: MTLTexture
        var truth: MTLTexture
    }
    private var slots: [Slot] = []
    private var next = 0
    /// Free slots; a frame waits for one only when the comparisons fall behind.
    private let free = DispatchSemaphore(value: 6)
    private let work = DispatchQueue(label: "replay-probe")
    private var pending: (slot: Int, region: MTLRegion)?

    // Touched only on `work`.
    private var prevShown: [UInt8] = []
    private var prevTruth: [UInt8] = []
    private var frame = 0
    private var framesInLoop = 0
    private var badFrames = 0
    private var badShown = 0
    private var badTruth = 0
    private var badStale = 0

    /// Brightening, out of 255, that counts as lost ink; and how many sample points of it make a frame bad.
    private let lift = 40
    private let minPixels = 12
    private let stride = 2

    static func make() -> ReplayProbe? {
        let d = UserDefaults.standard
        let loops = d.integer(forKey: "replayProbe")
        guard loops > 0 else { return nil }
        let speed = d.double(forKey: "replayProbeSpeed")
        let jitter = d.string(forKey: "replayProbeJitter").flatMap(Jitter.init(rawValue:)) ?? .random
        return ReplayProbe(loops: loops, speed: speed > 0 ? speed : 1, jitter: jitter, seed: UInt64(max(1, d.integer(forKey: "replayProbeSeed"))))
    }

    private init(loops: Int, speed: Double, jitter: Jitter, seed: UInt64) {
        self.loops = loops
        self.speed = speed
        self.jitter = jitter
        rng = seed &* 0x9E37_79B9_7F4A_7C15
        print("REPLAYPROBE start loops=\(loops) speed=\(speed) jitter=\(jitter.rawValue) seed=\(seed)")
    }

    private func random() -> Double {
        rng ^= rng << 13
        rng ^= rng >> 7
        rng ^= rng << 17
        return Double(rng % 1_000_000) / 1_000_000
    }

    /// The frame time to play this frame with, given the display's.
    func frameDT(real: Double) -> Double {
        switch jitter {
        case .real: return real
        case .steady: return 1.0 / 120.0
        case .random:
            switch random() {
            case ..<0.6: return 1.0 / 120.0
            case ..<0.85: return 1.0 / 60.0
            case ..<0.95: return 1.0 / 30.0
            default: return 0.05 + 0.05 * random()
            }
        }
    }

    /// Encodes, after the frame's composite into `cache`, copies of what is shown and of the
    /// whole sheet drawn afresh.
    func capture(cb: MTLCommandBuffer, renderer: PaperRenderer, cache: MTLTexture, rect: SIMD4<Float>) {
        if slots.first.map({ $0.shown.width != cache.width || $0.shown.height != cache.height }) ?? true {
            // Let the comparisons in flight finish before the textures change size.
            work.sync {}
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: cache.pixelFormat, width: cache.width, height: cache.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            slots = (0..<6).compactMap { _ in
                guard let a = renderer.device.makeTexture(descriptor: d), let b = renderer.device.makeTexture(descriptor: d) else { return nil }
                return Slot(shown: a, truth: b)
            }
            work.sync {
                prevShown = []
                prevTruth = []
            }
        }
        guard !slots.isEmpty else { return }
        free.wait()
        let index = next
        next = (next + 1) % slots.count
        let slot = slots[index]
        let x0 = max(0, Int(rect.x)), y0 = max(0, Int(rect.y))
        let x1 = min(cache.width, Int(rect.x + rect.z)), y1 = min(cache.height, Int(rect.y + rect.w))
        pending = (index, MTLRegionMake2D(x0, y0, max(0, x1 - x0), max(0, y1 - y0)))
        if let blit = cb.makeBlitCommandEncoder() {
            blit.copy(from: cache, to: slot.shown)
            blit.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = slot.truth
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        renderer.encodeComposite(into: cb, pass: pass, rect: rect, shadow: true)
    }

    /// Call before committing the frame's command buffer.
    func schedule(cb: MTLCommandBuffer, clock: Double, op: Int) {
        guard let (index, region) = pending else { return }
        pending = nil
        let slot = slots[index]
        cb.addCompletedHandler { [self] _ in
            work.async { [self] in
                compare(slot, region: region, clock: clock, op: op)
                free.signal()
            }
        }
    }

    private func luminance(_ tex: MTLTexture, _ region: MTLRegion) -> [UInt8] {
        let w = region.size.width, h = region.size.height
        guard w > 0, h > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: region, mipmapLevel: 0)
        let cols = (w + stride - 1) / stride, rows = (h + stride - 1) / stride
        var out = [UInt8](repeating: 0, count: cols * rows)
        bytes.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for r in 0..<rows {
                    let y = r * stride
                    for c in 0..<cols {
                        let i = (y * w + c * stride) * 4
                        // BGRA.
                        dst[r * cols + c] = UInt8((Int(src[i]) * 29 + Int(src[i + 1]) * 150 + Int(src[i + 2]) * 77) >> 8)
                    }
                }
            }
        }
        return out
    }

    private struct Change {
        var count = 0
        var box = (x0: Int.max, y0: Int.max, x1: Int.min, y1: Int.min)
        var worst = 0
    }

    /// Points that got lighter by more than `lift` (or, with `both`, changed that much either way).
    private func change(_ now: [UInt8], _ before: [UInt8], width: Int, both: Bool = false) -> Change {
        var out = Change()
        guard now.count == before.count, !now.isEmpty else { return out }
        let cols = (width + stride - 1) / stride
        for i in now.indices {
            var d = Int(now[i]) - Int(before[i])
            if both { d = abs(d) }
            guard d > lift else { continue }
            out.count += 1
            out.worst = max(out.worst, d)
            let x = (i % cols) * stride, y = (i / cols) * stride
            out.box = (min(out.box.x0, x), min(out.box.y0, y), max(out.box.x1, x), max(out.box.y1, y))
        }
        return out
    }

    private func compare(_ slot: Slot, region: MTLRegion, clock: Double, op: Int) {
        frame += 1
        framesInLoop += 1
        let shown = luminance(slot.shown, region)
        let truth = luminance(slot.truth, region)
        let w = region.size.width
        let a = change(shown, prevShown, width: w)
        let b = change(truth, prevTruth, width: w)
        let c = change(shown, truth, width: w, both: true)
        func describe(_ name: String, _ l: Change) -> String {
            "\(name)=\(l.count)px worst=\(l.worst) box=(\(l.box.x0),\(l.box.y0))-(\(l.box.x1),\(l.box.y1))"
        }
        var parts: [String] = []
        if a.count >= minPixels { badShown += 1; parts.append(describe("shownLoss", a)) }
        if b.count >= minPixels { badTruth += 1; parts.append(describe("truthLoss", b)) }
        if c.count >= minPixels { badStale += 1; parts.append(describe("stale", c)) }
        if !parts.isEmpty {
            badFrames += 1
            print(String(format: "REPLAYPROBE loop=%d frame=%d clock=%.3f op=%d ", loop, framesInLoop, clock, op) + parts.joined(separator: " "))
        }
        prevShown = shown
        prevTruth = truth
    }

    /// Call when a playback has run to its end. Returns true to play it again.
    func loopFinished() -> Bool {
        // Every frame of this loop compared before the next one starts afresh.
        for _ in slots.indices { free.wait() }
        defer { for _ in slots.indices { free.signal() } }
        work.sync {
            print("REPLAYPROBE loop \(loop) done frames=\(framesInLoop)")
            framesInLoop = 0
            prevShown = []
            prevTruth = []
        }
        loop += 1
        if loop < loops { return true }
        work.sync {
            print("REPLAYPROBE RESULT loops=\(loops) frames=\(frame) badFrames=\(badFrames) shownLoss=\(badShown) truthLoss=\(badTruth) stale=\(badStale) " + (badFrames == 0 ? "PASS" : "FAIL"))
            fflush(stdout)
            exit(badFrames == 0 ? 0 : 1)
        }
        return false
    }
}
#endif

import Foundation
import Metal
import simd

@inline(__always)
private func loadFloat(_ raw: UnsafeRawBufferPointer, index: Int) -> Float {
    Float(bitPattern: raw.loadUnaligned(fromByteOffset: index * MemoryLayout<UInt32>.size, as: UInt32.self))
}

/// How a work was written, stroke by stroke, so that it can be written again in front of you.
///
/// Only what is still on the sheet is kept: steps that were undone are dropped, and everything
/// before the last time the sheet was cleared is left out. Each stroke carries the brush as it
/// was when it touched the paper (kind, ink load, ink colour, the bristle seed), so playback
/// needs nothing of the dipping and scraping that happened between strokes.
struct InkRecording: Codable {
    /// 2 added seals. A recording without one is still written as 1, so that an app from before
    /// seals can go on playing it.
    static let currentVersion = 2

    var version = 1
    /// Simulation size of the sheet the strokes were written on, in pixels.
    var width: Int
    var height: Int
    /// The first op was written on a blank sheet. When false, there was ink before recording
    /// began, so playing back would leave it out.
    var fromBlank: Bool
    var ops: [Op] = []

    enum Kind: String, Codable { case stroke, erase, clear, seal }

    struct Op: Codable {
        var kind: Kind
        /// When it began, seconds since 2001.
        var at: Double
        var stroke: Stroke?
        var erase: Erase?
        var seal: Seal? = nil

        /// Seconds from the first touch to the last.
        var duration: Double {
            switch kind {
            case .stroke: Double(stroke?.lastTime ?? 0)
            case .erase: Double(erase?.lastTime ?? 0)
            case .clear: 0
            case .seal: Double(seal?.duration ?? 0)
            }
        }
    }

    /// 印章: one print of a seal. It carries the print itself, not the seal, so the work plays
    /// back the same whatever becomes of the seal.
    struct Seal: Codable {
        /// Where the middle of the face came down, and the face's size, in sheet pixels.
        var x: Float
        var y: Float
        var width: Float
        var height: Float
        var rotation: Float
        /// How long the seal was held down.
        var duration: Float
        /// What a full coat of the paste takes out of the light.
        var pigment: [Float]
        /// How thick the paste lies over the face: a grey PNG.
        var print: Data
    }

    struct Stroke: Codable {
        var brush: BrushKind
        var scale: Float
        var sensitivity: Float
        var stabilizer: Float
        /// Ink on the brush when it touched down.
        var load: Float
        var pigment: [Float]
        /// Gold in the ink (泥金); left out when there is none.
        var metal: Float? = nil
        var paperID: String
        var evaporation: Float
        var seed: Float
        var isPencil: Bool
        /// `Stroke.stride` floats a sample: seconds since touch-down, x, y, force, altitude,
        /// azimuth x, azimuth y.
        var samples: Data

        static let stride = 7

        var count: Int { samples.count / (MemoryLayout<Float>.size * Self.stride) }

        var lastTime: Float {
            guard count > 0 else { return 0 }
            return samples.withUnsafeBytes { loadFloat($0, index: (count - 1) * Self.stride) }
        }

        func sample(_ i: Int, startingAt start: TimeInterval, scale: SIMD2<Float> = SIMD2(repeating: 1)) -> BrushSample {
            samples.withUnsafeBytes { raw in
                let o = i * Self.stride
                return BrushSample(
                    position: SIMD2(loadFloat(raw, index: o + 1) * scale.x, loadFloat(raw, index: o + 2) * scale.y),
                    force: loadFloat(raw, index: o + 3),
                    altitude: loadFloat(raw, index: o + 4),
                    azimuth: SIMD2(loadFloat(raw, index: o + 5), loadFloat(raw, index: o + 6)),
                    time: start + Double(loadFloat(raw, index: o)),
                    isPencil: isPencil)
            }
        }

        func time(_ i: Int) -> Float {
            samples.withUnsafeBytes { loadFloat($0, index: i * Self.stride) }
        }
    }

    struct Erase: Codable {
        /// Rubber radius in sheet pixels; 0 when it took out whole guide cells.
        var radius: Float
        /// Round rubber: seconds, x, y. Cells: seconds, x0, y0, x1, y1.
        var points: Data

        var stride: Int { radius > 0 ? 3 : 5 }
        var count: Int { points.count / (MemoryLayout<Float>.size * stride) }

        var lastTime: Float {
            guard count > 0 else { return 0 }
            return points.withUnsafeBytes { loadFloat($0, index: (count - 1) * stride) }
        }

        func time(_ i: Int) -> Float {
            points.withUnsafeBytes { loadFloat($0, index: i * stride) }
        }

        func point(_ i: Int, scale: SIMD2<Float> = SIMD2(repeating: 1)) -> SIMD2<Float> {
            points.withUnsafeBytes { raw in
                let o = i * stride
                return SIMD2(loadFloat(raw, index: o + 1) * scale.x, loadFloat(raw, index: o + 2) * scale.y)
            }
        }

        func cell(_ i: Int, scale: SIMD2<Float> = SIMD2(repeating: 1)) -> PaperRenderer.Box {
            points.withUnsafeBytes { raw in
                let o = i * stride
                return (
                    Int((loadFloat(raw, index: o + 1) * scale.x).rounded()),
                    Int((loadFloat(raw, index: o + 2) * scale.y).rounded()),
                    Int((loadFloat(raw, index: o + 3) * scale.x).rounded()),
                    Int((loadFloat(raw, index: o + 4) * scale.y).rounded())
                )
            }
        }
    }

    /// Maps positions, rubber sizes and cells onto another simulation resolution of the same sheet shape.
    func scaled(width w: Int, height h: Int) -> InkRecording? {
        if width == w, height == h { return self }
        guard width > 0, height > 0, w > 0, h > 0 else { return nil }
        let targetAspect = Double(w) / Double(h)
        guard abs(Double(width) / Double(height) - targetAspect) <= 0.015 * targetAspect else { return nil }
        let kx = Float(w) / Float(width), ky = Float(h) / Float(height), kr = (kx + ky) * 0.5
        let scaledOps: [Op] = ops.map { op in
            var copy = op
            if var s = copy.stroke {
                let n = s.count * Stroke.stride
                var floats = [Float](repeating: 0, count: n)
                s.samples.withUnsafeBytes { raw in
                    for idx in 0..<n { floats[idx] = loadFloat(raw, index: idx) }
                }
                for o in Swift.stride(from: 0, to: n, by: Stroke.stride) {
                    floats[o + 1] *= kx
                    floats[o + 2] *= ky
                }
                s.samples = floats.withUnsafeBufferPointer { Data(buffer: $0) }
                copy.stroke = s
            }
            if var e = copy.erase {
                let st = e.stride, n = e.count * st
                var floats = [Float](repeating: 0, count: n)
                e.points.withUnsafeBytes { raw in
                    for idx in 0..<n { floats[idx] = loadFloat(raw, index: idx) }
                }
                if e.radius > 0 {
                    for o in Swift.stride(from: 0, to: n, by: st) {
                        floats[o + 1] *= kx
                        floats[o + 2] *= ky
                    }
                } else {
                    for o in Swift.stride(from: 0, to: n, by: st) {
                        floats[o + 1] = (floats[o + 1] * kx).rounded()
                        floats[o + 2] = (floats[o + 2] * ky).rounded()
                        floats[o + 3] = (floats[o + 3] * kx).rounded()
                        floats[o + 4] = (floats[o + 4] * ky).rounded()
                    }
                }
                e.radius *= kr
                e.points = floats.withUnsafeBufferPointer { Data(buffer: $0) }
                copy.erase = e
            }
            return copy
        }
        return InkRecording(version: version, width: w, height: h, fromBlank: fromBlank, ops: scaledOps)
    }

    /// There is something to play, and nothing from before the recording is missing.
    var isReplayable: Bool {
        fromBlank && ops.contains { $0.kind == .stroke }
    }

    // MARK: File

    /// Binary property list, LZFSE-compressed.
    func encoded() -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let plist = try? encoder.encode(self) else { return nil }
        return try? (plist as NSData).compressed(using: .lzfse) as Data
    }

    static func decode(_ data: Data) -> InkRecording? {
        guard let plist = try? (data as NSData).decompressed(using: .lzfse) as Data,
              let recording = try? PropertyListDecoder().decode(InkRecording.self, from: plist),
              recording.version >= 1, recording.version <= currentVersion,
              recording.width > 0, recording.height > 0 else { return nil }
        return recording
    }
}

// MARK: - Recording

/// Writes down what happens on the sheet, in step with the canvas's undo history: every step
/// carries a tag, and undo and redo hand the tag back, so the two never disagree.
final class InkRecorder {
    private var width = 0
    private var height = 0
    private var fromBlank = true
    private var ops: [(tag: Int, op: InkRecording.Op)] = []
    private var undone: Set<Int> = []
    private var nextTag = 1

    /// The op being written, its tag, and the touch time it began at.
    private var current: (tag: Int, op: InkRecording.Op, start: TimeInterval)?
    private var values: [Float] = []

    /// Starts over on a sheet of this size. `recording` continues one from disk; `blank` says
    /// whether the sheet is empty, which is what makes a fresh recording complete.
    func reset(width: Int, height: Int, continuing recording: InkRecording?, blank: Bool) {
        self.width = width
        self.height = height
        ops = []
        undone = []
        current = nil
        values = []
        if let recording, !blank, let scaled = recording.scaled(width: width, height: height) {
            fromBlank = scaled.fromBlank
            for op in scaled.ops { ops.append((takeTag(), op)) }
        } else {
            fromBlank = blank
        }
    }

    private func takeTag() -> Int {
        defer { nextTag += 1 }
        return nextTag
    }

    /// A new step closes off redo, so whatever was undone is gone for good.
    private func startStep() -> Int {
        current = nil
        values = []
        if !undone.isEmpty {
            ops.removeAll { undone.contains($0.tag) }
            undone = []
        }
        return takeTag()
    }

    /// Opens a stroke and returns the tag for its undo step.
    func beginStroke(brush: BrushState, paper: PaperKind, evaporation: Float, seed: Float, first: BrushSample) -> Int {
        let tag = startStep()
        let stroke = InkRecording.Stroke(
            brush: brush.kind, scale: brush.scale, sensitivity: brush.sensitivity, stabilizer: brush.stabilizer,
            load: brush.load, pigment: [brush.pigment.x, brush.pigment.y, brush.pigment.z],
            metal: brush.metal > 0 ? brush.metal : nil, paperID: paper.id,
            evaporation: evaporation, seed: seed, isPencil: first.isPencil, samples: Data())
        current = (tag, InkRecording.Op(kind: .stroke, at: Date().timeIntervalSinceReferenceDate, stroke: stroke), first.time)
        add(first)
        return tag
    }

    func add(_ s: BrushSample) {
        guard let current, current.op.kind == .stroke else { return }
        values += [Float(s.time - current.start), s.position.x, s.position.y, s.force, s.altitude, s.azimuth.x, s.azimuth.y]
    }

    /// Opens a pass of the rubber; `radius` 0 for whole cells. Returns the tag for its undo step.
    func beginErase(radius: Float, time: TimeInterval) -> Int {
        let tag = startStep()
        let erase = InkRecording.Erase(radius: radius, points: Data())
        current = (tag, InkRecording.Op(kind: .erase, at: Date().timeIntervalSinceReferenceDate, erase: erase), time)
        return tag
    }

    func erased(at p: SIMD2<Float>, time: TimeInterval) {
        guard let current, current.op.erase?.radius ?? 0 > 0 else { return }
        values += [Float(time - current.start), p.x, p.y]
    }

    func erased(cell: PaperRenderer.Box, time: TimeInterval) {
        guard let current, current.op.kind == .erase, current.op.erase?.radius == 0 else { return }
        values += [Float(time - current.start), Float(cell.x0), Float(cell.y0), Float(cell.x1), Float(cell.y1)]
    }

    /// The stroke or rubbing in progress is done and stays.
    func finish() {
        guard var current else { return }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        switch current.op.kind {
        case .stroke: current.op.stroke?.samples = data
        case .erase: current.op.erase?.points = data
        case .clear, .seal: break
        }
        ops.append((current.tag, current.op))
        self.current = nil
        values = []
    }

    /// The stroke in progress was taken back before it was finished.
    func abandon() {
        current = nil
        values = []
    }

    /// The sheet was cleared. Returns the tag for its undo step.
    func clear() -> Int {
        let tag = startStep()
        ops.append((tag, InkRecording.Op(kind: .clear, at: Date().timeIntervalSinceReferenceDate)))
        return tag
    }

    /// A seal was pressed on the sheet, leaving these prints (two when it slid). Returns the tag
    /// for the undo step they share.
    func sealed(_ prints: [InkRecording.Seal]) -> Int {
        let tag = startStep()
        let at = Date().timeIntervalSinceReferenceDate
        for print in prints { ops.append((tag, InkRecording.Op(kind: .seal, at: at, seal: print))) }
        return tag
    }

    func undid(_ tag: Int) { undone.insert(tag) }
    func redid(_ tag: Int) { undone.remove(tag) }

    /// What is on the sheet now, from the last time it was blank.
    var recording: InkRecording {
        var kept = ops.filter { !undone.contains($0.tag) }.map(\.op)
        var blank = fromBlank
        if let i = kept.lastIndex(where: { $0.kind == .clear }) {
            kept.removeFirst(i + 1)
            blank = true
        }
        var recording = InkRecording(width: width, height: height, fromBlank: blank, ops: kept)
        if kept.contains(where: { $0.kind == .seal }) { recording.version = InkRecording.currentVersion }
        return recording
    }

    var isReplayable: Bool {
        // Check the most recent live ops first. A stroke on a sheet started blank can
        // answer immediately; a legacy sheet needs a clear before its first replayable ink.
        var hasStroke = false
        for item in ops.reversed() where !undone.contains(item.tag) {
            switch item.op.kind {
            case .stroke:
                if fromBlank { return true }
                hasStroke = true
            case .clear: return hasStroke
            case .erase, .seal: continue
            }
        }
        return false
    }
}

// MARK: - Playback

/// Writes a recording onto a blank sheet again, on a clock of its own that can run faster than
/// the original or stand still. Long pauses between strokes are shortened.
final class InkPlayer {
    let recording: InkRecording
    /// Seconds into the playback.
    private(set) var clock: Double = 0
    /// Length of the whole playback.
    let duration: Double

    private let starts: [Double]
    private var index = 0
    /// Samples (or rubber points) of the current op already used.
    private var used = 0
    private var strokeOpen = false
    private var strokeClock: Double = 0

    init(recording: InkRecording) {
        self.recording = recording
        var starts: [Double] = []
        var t = 0.4
        var previous: InkRecording.Op?
        for op in recording.ops {
            if let previous {
                // The real pause, but never so long that nothing seems to happen, nor so short
                // that two strokes run together.
                let pause = op.at - (previous.at + previous.duration)
                t += min(0.8, max(0.18, pause))
            }
            starts.append(t)
            t += op.duration
            previous = op
        }
        self.starts = starts
        duration = t + 0.4
    }

    var isFinished: Bool { index >= recording.ops.count }
    /// The op being played.
    var opIndex: Int { index }

    /// Moves the clock on by `dt` and feeds the engine and the renderer what happened meanwhile.
    /// Returns areas the rubber changed, and whether the whole sheet changed.
    func advance(dt: Double, engine: StrokeEngine, renderer: PaperRenderer, now stampNow: CFTimeInterval? = nil) -> (rubbed: [PaperRenderer.Box], cleared: Bool) {
        clock = min(duration, clock + max(0, dt))
        var rubbed: [PaperRenderer.Box] = []
        var cleared = false
        let scale = SIMD2<Float>(
            Float(max(1, renderer.width)) / Float(max(1, recording.width)),
            Float(max(1, renderer.height)) / Float(max(1, recording.height))
        )
        let kr = (scale.x + scale.y) * 0.5
        func tickTo(_ until: Double) {
            let span = min(10.0, until - strokeClock)
            guard span > 1e-6 else {
                if until > strokeClock { strokeClock = until }
                return
            }
            let steps = max(1, Int((span / (1.0 / 60.0)).rounded(.up)))
            let sub = span / Double(steps)
            for s in 1...steps {
                engine.tick(dt: Float(sub), now: strokeClock + sub * Double(s))
            }
            strokeClock = until
        }
        func flush() {
            guard engine.hasPendingStamps, let cb = renderer.queue.makeCommandBuffer() else { return }
            let box = engine.withPendingStamps { pending -> PaperRenderer.Box? in
                guard !pending.contact.isEmpty || !pending.seep.isEmpty else { return nil }
                renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: stampNow ?? clock)
                return (Int(pending.min.x) - 24, Int(pending.min.y) - 24, Int(pending.max.x) + 24, Int(pending.max.y) + 24)
            }
            cb.commit()
            if let box { rubbed.append(box) }
        }
        while index < recording.ops.count, clock >= starts[index] {
            let op = recording.ops[index]
            let start = starts[index]
            let local = Float(clock - start)
            var done = false
            switch op.kind {
            case .stroke:
                guard let stroke = op.stroke, stroke.count > 0 else {
                    done = true
                    break
                }
                if !strokeOpen {
                    flush()
                    apply(stroke, engine: engine, renderer: renderer)
                    renderer.beginStroke()
                    let first = stroke.sample(0, startingAt: start, scale: scale)
                    engine.begin(first, seed: stroke.seed)
                    strokeClock = first.time
                    used = 1
                    strokeOpen = true
                }
                while used < stroke.count, stroke.time(used) <= local {
                    let next = stroke.sample(used, startingAt: start, scale: scale)
                    // If the hand rested before this sample, let it seep where it stood first, but only
                    // up to a frame short of it, so the sample itself still moves over a real time step.
                    if next.time - strokeClock > 0.025 { tickTo(next.time - 1.0 / 120.0) }
                    engine.move(next)
                    tickTo(next.time)
                    used += 1
                }
                if used >= stroke.count {
                    engine.end()
                    strokeOpen = false
                    done = true
                } else {
                    // Resting brushes keep seeping on the playback's clock, sub-stepped for 4x/8x speeds.
                    tickTo(clock)
                }
            case .erase:
                flush()
                guard let erase = op.erase else {
                    done = true
                    break
                }
                // Fold the last stroke's detail into the sheet first, or it would come back
                // over what is rubbed out when the next stroke begins.
                if used == 0 { renderer.beginStroke() }
                while used < erase.count, erase.time(used) <= local {
                    if erase.radius > 0 {
                        let p = erase.point(used, scale: scale)
                        let from = used > 0 ? erase.point(used - 1, scale: scale) : p
                        if let box = renderer.erase(from: from, to: p, radius: erase.radius * kr) { rubbed.append(box) }
                    } else if let box = renderer.erase(box: erase.cell(used, scale: scale)) {
                        rubbed.append(box)
                    }
                    used += 1
                }
                done = used >= erase.count
            case .clear:
                flush()
                renderer.clear()
                cleared = true
                done = true
            case .seal:
                guard let seal = op.seal, let print = SealPrint(png: seal.print), seal.pigment.count == 3 else {
                    done = true
                    break
                }
                // Fold the last stroke's detail into the sheet first, as for the rubber. The
                // print shows when the seal lifts, after it has been held down as long as it was.
                if used == 0 {
                    renderer.beginStroke()
                    used = 1
                }
                guard local >= seal.duration else { break }
                if let box = renderer.printSeal(cover: print.cover, width: print.width, height: print.height,
                                                center: SIMD2(seal.x, seal.y), size: SIMD2(seal.width, seal.height),
                                                rotation: seal.rotation, pigment: SIMD3(seal.pigment[0], seal.pigment[1], seal.pigment[2])) {
                    rubbed.append(box)
                }
                done = true
            }
            guard done else { break }
            index += 1
            used = 0
        }
        return (rubbed, cleared)
    }

    /// Puts the brush in the state it was in when this stroke touched down.
    private func apply(_ stroke: InkRecording.Stroke, engine: StrokeEngine, renderer: PaperRenderer) {
        let brush = engine.brush
        brush.kind = stroke.brush
        brush.scale = stroke.scale
        brush.sensitivity = stroke.sensitivity
        brush.stabilizer = stroke.stabilizer
        brush.load = stroke.load
        if stroke.pigment.count == 3 { brush.pigment = SIMD3(stroke.pigment[0], stroke.pigment[1], stroke.pigment[2]) }
        brush.metal = stroke.metal ?? 0
        engine.paper = PaperKind.find(stroke.paperID)
        renderer.evaporation = stroke.evaporation
    }
}

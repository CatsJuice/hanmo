#if DEBUG
import Metal
import UIKit
import simd

/// Writes the sample works from stroke scripts, with the real brush and ink simulation but no
/// screen and no waiting: the clock is the baker's own. Launch on the simulator with
/// `-bakeSamples <scripts folder> <output folder>` (optionally `-bakeOnly <slug>`); the
/// scripts come from `design/samples/make_scripts.py`, and the output goes into
/// `Hanmo/Samples/Library`. See `design/samples/README.md`.
enum SampleBaker {
    /// One sheet as a script: what it is written on and every touch of the brush.
    struct Script: Decodable {
        var slug: String
        var id: UUID
        var title: String
        var paper: String
        var widthCM: Double
        var heightCM: Double
        var guide: GuideConfig?
        /// 0 = slow drying … 1 = fast, as on the desk.
        var drying: Double?
        /// Minutes before the bake the work is dated, so the gallery keeps the scripts' order.
        var age: Double?
        var ops: [Op]
    }

    struct Op: Decodable {
        /// "stroke" or "erase".
        var kind: String
        var brush: String?
        var scale: Float?
        /// Ink colour as linear RGB over white; black ink if absent.
        var rgb: [Double]?
        /// 0 = pale … 1 = thick, as the desk's concentration.
        var strength: Double?
        /// Ink on the brush at touch-down; nil keeps what is left from the stroke before.
        var load: Float?
        var altitude: Float?
        var azimuth: [Float]?
        /// Seconds resting on the paper before moving.
        var hold: Double?
        /// Seconds to wait after lifting the brush.
        var after: Double?
        /// Rubber radius in centimetres.
        var radiusCM: Float?
        /// Flattened samples: x, y (sheet fractions), t (seconds from touch-down), force.
        var p: [Float]
    }

    static func runIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-bakeSamples"), i + 2 < args.count else { return }
        let scripts = URL(fileURLWithPath: args[i + 1]), out = URL(fileURLWithPath: args[i + 2])
        let only = args.firstIndex(of: "-bakeOnly").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        Thread.detachNewThread {
            bakeAll(scripts: scripts, out: out, only: only)
            print("[bake] done")
            exit(0)
        }
    }

    private static func bakeAll(scripts: URL, out: URL, only: String?) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: scripts, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            do {
                let script = try JSONDecoder().decode(Script.self, from: Data(contentsOf: file))
                if let only, !only.split(separator: ",").contains(Substring(script.slug)) { continue }
                let began = Date()
                try bake(script, into: out)
                print("[bake] \(script.slug) in \(Int(Date().timeIntervalSince(began)))s")
            } catch {
                print("[bake] \(file.lastPathComponent) failed: \(error)")
            }
        }
    }

    private static func bake(_ script: Script, into out: URL) throws {
        let paper = PaperKind.find(script.paper)
        let size = simulationSize(widthCM: script.widthCM, heightCM: script.heightCM)
        var ink = InkSettings()
        ink.drying = script.drying ?? 0.45
        let recording = record(script, paper: paper, size: size, evaporation: ink.evaporation)

        // The work is what playing the recording back writes, so the two always agree.
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = PaperRenderer(device: device) else { return }
        renderer.paper = paper
        renderer.guide = script.guide ?? GuideConfig()
        renderer.evaporation = ink.evaporation
        // Detail as on a large iPad at life size; it is rescaled to whatever screen opens it.
        let screenPxPerCM = 132.0 * 2 / 2.54
        renderer.resize(width: size.width, height: size.height, detail: Float(screenPxPerCM / size.pxPerCM))
        let engine = StrokeEngine(brush: BrushState())
        engine.paper = paper
        engine.pxPerCM = Float(size.pxPerCM)
        let player = InkPlayer(recording: recording)
        var clock: Double = 0
        var frames = 0
        func step(_ dt: Double) {
            if !player.isFinished || player.clock < player.duration {
                _ = player.advance(dt: dt, engine: engine, renderer: renderer)
            }
            guard let cb = renderer.queue.makeCommandBuffer() else { return }
            let pending = engine.takeStamps()
            renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: clock)
            renderer.encodeSimulation(into: cb, dt: dt, now: clock)
            cb.commit()
            frames += 1
            if frames % 30 == 0 { cb.waitUntilCompleted() }
            clock += dt
        }
        while !player.isFinished || player.clock < player.duration { step(1.0 / 120.0) }
        // Let every last drop settle and dry.
        var waited = 0.0
        while renderer.isWet, waited < 150 {
            step(0.05)
            waited += 0.05
        }

        guard let raw = renderer.inkData(), let packedRecording = recording.encoded() else { return }
        let fine = renderer.fineData()
        let thumb = renderer.image(maxSide: 900)
        let dir = out.appendingPathComponent(script.slug, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Date(timeIntervalSinceReferenceDate: 812_505_600 - (script.age ?? 0) * 60) // 2026-10-01 08:00 UTC, minus age
        var work = Artwork(id: script.id, title: script.title, createdAt: stamp, updatedAt: stamp, paperID: script.paper,
                           widthCM: script.widthCM, heightCM: script.heightCM, guide: script.guide ?? GuideConfig(),
                           inkWidth: renderer.width, inkHeight: renderer.height)
        work.changedAt = stamp
        work.inkRev = "sample-" + script.slug
        work.replayable = recording.isReplayable
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(work).write(to: dir.appendingPathComponent("meta.json"))
        try ((raw as NSData).compressed(using: .lzfse) as Data).write(to: dir.appendingPathComponent("ink.bin"))
        if let fine { try ((fine as NSData).compressed(using: .lzfse) as Data).write(to: dir.appendingPathComponent("fine.bin")) }
        try packedRecording.write(to: dir.appendingPathComponent("strokes.bin"))
        try thumb?.jpegData(compressionQuality: 0.85)?.write(to: dir.appendingPathComponent("thumb.jpg"))
        // A large picture for judging the result; not part of the library.
        let previews = out.appendingPathComponent("_previews", isDirectory: true)
        try? FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        try renderer.image(maxSide: 2400)?.jpegData(compressionQuality: 0.9)?.write(to: previews.appendingPathComponent(script.slug + ".jpg"))
    }

    /// Writes the script with the brush alone, to learn how much ink is on it at each touch-down,
    /// and keeps every touch as a recording, as the desk would have.
    private static func record(_ script: Script, paper: PaperKind, size: (width: Int, height: Int, pxPerCM: Double),
                               evaporation: Float) -> InkRecording {
        let brush = BrushState()
        brush.sensitivity = 1
        brush.stabilizer = 0
        let engine = StrokeEngine(brush: brush)
        engine.paper = paper
        engine.pxPerCM = Float(size.pxPerCM)
        let sheet = SIMD2(Float(size.width), Float(size.height))
        var rng = SplitMix(seed: UInt64(truncatingIfNeeded: script.slug.utf8.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1) }))

        // Seconds, starting at the samples' own date, so pauses between strokes are kept.
        var clock: Double = 0
        let base = Date(timeIntervalSinceReferenceDate: 812_505_600).timeIntervalSinceReferenceDate
        let frame = 1.0 / 60.0
        var ops: [InkRecording.Op] = []

        for op in script.ops {
            let n = op.p.count / 4
            guard n > 0 else { continue }
            func point(_ i: Int) -> SIMD2<Float> { SIMD2(op.p[i * 4], op.p[i * 4 + 1]) * sheet }
            func time(_ i: Int) -> Double { Double(op.p[i * 4 + 2]) }
            func force(_ i: Int) -> Float { op.p[i * 4 + 3] }

            if op.kind == "erase" {
                var values: [Float] = []
                for i in 0..<n { values += [Float(i) * 0.008, point(i).x, point(i).y] }
                let erase = InkRecording.Erase(radius: (op.radiusCM ?? 0.3) * engine.pxPerCM,
                                               points: values.withUnsafeBufferPointer { Data(buffer: $0) })
                ops.append(InkRecording.Op(kind: .erase, at: base + clock, erase: erase))
                clock += Double(n) * 0.008 + (op.after ?? 0)
                continue
            }

            brush.kind = BrushKind.presets.first { $0.id == op.brush } ?? BrushKind.presets[1]
            brush.scale = op.scale ?? 1
            let colour = op.rgb.map { RGB($0[0], $0[1], $0[2]) } ?? InkColor.presets[0].rgb
            brush.pigment = colour.absorbance * Float(0.04 * pow(27, op.strength ?? 0.85))
            if let load = op.load { brush.load = load }
            let altitude = op.altitude ?? 1.1
            let azimuth = op.azimuth.map { SIMD2($0[0], $0[1]) } ?? SIMD2(0.6, 0.8)

            /// The Pencil `t` seconds into the movement, interpolated between script samples.
            var cursor = 0
            func sample(at t: Double, time stamp: Double) -> BrushSample {
                while cursor < n - 2, time(cursor + 1) < t { cursor += 1 }
                let i = min(cursor, n - 1), j = min(cursor + 1, n - 1)
                let span = time(j) - time(i)
                let k = span > 0 ? Float(min(1, max(0, (t - time(i)) / span))) : 1
                let p = point(i) + (point(j) - point(i)) * k
                let f = force(i) + (force(j) - force(i)) * k
                return BrushSample(position: p, force: f, altitude: altitude, azimuth: azimuth, time: stamp, isPencil: true)
            }

            let seed = Float(rng.next() % 10_000) / 10_000
            var stroke = InkRecording.Stroke(
                brush: brush.kind, scale: brush.scale, sensitivity: brush.sensitivity, stabilizer: brush.stabilizer,
                load: brush.load, pigment: [brush.pigment.x, brush.pigment.y, brush.pigment.z], paperID: paper.id,
                evaporation: evaporation, seed: seed, isPencil: true, samples: Data())
            let start = clock
            var values: [Float] = []
            func feed(_ s: BrushSample, first: Bool = false) {
                if first { engine.begin(s, seed: seed) } else { engine.move(s) }
                values += [Float(s.time - start), s.position.x, s.position.y, s.force, s.altitude, s.azimuth.x, s.azimuth.y]
            }
            feed(sample(at: 0, time: clock), first: true)
            // The Pencil reports four times a frame.
            let sub = 4
            let hold = op.hold ?? 0
            while clock - start < hold {
                for s in 1...sub { feed(sample(at: 0, time: clock + frame * Double(s) / Double(sub))) }
                clock += frame
                engine.tick(dt: Float(frame), now: clock)
                _ = engine.takeStamps()
            }
            let moving = clock
            let total = time(n - 1)
            while clock - moving < total {
                for s in 1...sub {
                    let t = min(total, clock - moving + frame * Double(s) / Double(sub))
                    feed(sample(at: t, time: clock + frame * Double(s) / Double(sub)))
                }
                clock += frame
                engine.tick(dt: Float(frame), now: clock)
                _ = engine.takeStamps()
            }
            engine.end()
            _ = engine.takeStamps()
            stroke.samples = values.withUnsafeBufferPointer { Data(buffer: $0) }
            ops.append(InkRecording.Op(kind: .stroke, at: base + start, stroke: stroke))
            clock += op.after ?? 0.2
        }
        return InkRecording(width: size.width, height: size.height, fromBlank: true, ops: ops)
    }

    /// A small seeded generator, so every bake of a script writes the same bristles.
    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}

#endif

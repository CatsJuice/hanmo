import Foundation
import simd

/// Scripted strokes with Pencil-like pressure, tilt and timing, for judging the ink against
/// references without a Pencil in the hand. Launch with `-demo`.
struct DemoStroke {
    /// Path in sheet fractions (0…1).
    var points: [SIMD2<Float>]
    var duration: Double
    /// Normalised Pencil force along the stroke, t in 0…1.
    var force: (Float) -> Float
    /// Ink on the brush when the stroke starts; nil keeps what is left.
    var load: Float?
    /// Radians above the sheet.
    var altitude: Float = 1.1
    /// Seconds resting on the paper before moving.
    var hold: Double = 0
    /// Scales the pigment strength of the ink (1 = as dipped).
    var dilution: Float = 1
    var pause: Double = 0.35

    static func line(_ a: SIMD2<Float>, _ b: SIMD2<Float>, bow: Float = 0, steps: Int = 24) -> [SIMD2<Float>] {
        let d = b - a
        let n = SIMD2(-d.y, d.x)
        return (0...steps).map { i in
            let t = Float(i) / Float(steps)
            return a + d * t + n * bow * sin(t * .pi)
        }
    }

    static let suite: [DemoStroke] = [
        // 横：顿笔起，提笔行，顿笔收
        DemoStroke(points: line(SIMD2(0.06, 0.12), SIMD2(0.40, 0.10), bow: -0.02), duration: 1.1,
                   force: { t in t < 0.12 ? 0.42 : (t > 0.86 ? 0.44 : 0.26) }, load: 0.72, hold: 0.15),
        // 竖：悬针
        DemoStroke(points: line(SIMD2(0.50, 0.04), SIMD2(0.50, 0.40)), duration: 1.0,
                   force: { t in t < 0.1 ? 0.4 : 0.34 * pow(max(0, 1 - (t - 0.1) / 0.9), 0.8) }, load: 0.72, hold: 0.1),
        // 撇
        DemoStroke(points: line(SIMD2(0.74, 0.05), SIMD2(0.58, 0.36), bow: -0.08), duration: 0.5,
                   force: { t in 0.45 * pow(1 - t, 1.2) + 0.02 }, load: 0.7),
        // 捺
        DemoStroke(points: line(SIMD2(0.76, 0.08), SIMD2(0.96, 0.36), bow: -0.07), duration: 0.9,
                   force: { t in t < 0.75 ? 0.1 + 0.5 * t : 0.475 * pow(max(0, (1 - t) / 0.25), 1.4) }, load: 0.7),
        // 点
        DemoStroke(points: line(SIMD2(0.88, 0.07), SIMD2(0.905, 0.11), steps: 8), duration: 0.25,
                   force: { t in 0.15 + 0.4 * sin(t * .pi) }, load: 0.7),
        // 疾笔：墨少而快，出飞白
        DemoStroke(points: line(SIMD2(0.05, 0.50), SIMD2(0.60, 0.46), bow: 0.03), duration: 0.28,
                   force: { _ in 0.38 }, load: 0.3),
        // 长线：一笔写到墨尽
        DemoStroke(points: line(SIMD2(0.05, 0.60), SIMD2(0.95, 0.58), bow: 0.02, steps: 60)
                    + line(SIMD2(0.95, 0.58), SIMD2(0.05, 0.68), bow: 0.02, steps: 60).dropFirst()
                    + line(SIMD2(0.05, 0.68), SIMD2(0.95, 0.76), bow: 0.02, steps: 60).dropFirst(),
                   duration: 3.6, force: { _ in 0.36 }, load: 0.26),
        // 涨墨：饱墨停笔再缓行
        DemoStroke(points: line(SIMD2(0.10, 0.88), SIMD2(0.40, 0.87)), duration: 1.6,
                   force: { _ in 0.36 }, load: 1.0, hold: 1.2),
        // 淡墨两笔相叠
        DemoStroke(points: line(SIMD2(0.55, 0.84), SIMD2(0.92, 0.86), bow: 0.03), duration: 0.9,
                   force: { _ in 0.42 }, load: 0.7, dilution: 0.07),
        DemoStroke(points: line(SIMD2(0.66, 0.78), SIMD2(0.80, 0.94)), duration: 0.7,
                   force: { _ in 0.42 }, load: 0.7, dilution: 0.07),
        // 侧锋：放倒笔杆横扫
        DemoStroke(points: line(SIMD2(0.68, 0.44), SIMD2(0.94, 0.47)), duration: 0.7,
                   force: { _ in 0.3 }, load: 0.5, altitude: 0.35),
    ]

    /// The same line written slowly (left) and fast (right) as the brush empties, row by row.
    /// Launch with `-demo -demoDry`.
    static let drySuite: [DemoStroke] = [0.5, 0.35, 0.25, 0.17, 0.11, 0.06, 0.03].enumerated().flatMap { i, load -> [DemoStroke] in
        let y = 0.08 + 0.13 * Float(i)
        return [
            DemoStroke(points: line(SIMD2(0.05, y), SIMD2(0.45, y)), duration: 2.2, force: { _ in 0.36 }, load: Float(load), pause: 0.1),
            DemoStroke(points: line(SIMD2(0.55, y), SIMD2(0.95, y)), duration: 0.22, force: { _ in 0.36 }, load: Float(load), pause: 0.1),
        ]
    }
}

/// Feeds a list of strokes to the engine in real time.
final class DemoPlayer {
    private let strokes: [DemoStroke]
    private let size: SIMD2<Float>
    private let renderer: PaperRenderer
    private var index = 0
    private var started: TimeInterval?
    private var basePigment: SIMD3<Float>?
    private var baseMetal: Float = 0
    private var baseSensitivity: Float = 0.35
    private var baseLoad: Float?
    /// Launch argument: the suite in gold ink instead of black.
    private let gold = ProcessInfo.processInfo.arguments.contains("-demoGold")

    init(strokes: [DemoStroke], renderer: PaperRenderer, sheetSize: SIMD2<Float>) {
        self.strokes = strokes
        self.renderer = renderer
        size = sheetSize
    }

    var isFinished: Bool { index >= strokes.count }

    private func sample(_ stroke: DemoStroke, t: Float, time: TimeInterval) -> BrushSample {
        if stroke.points.count == 1 {
            return BrushSample(position: stroke.points[0] * size, force: stroke.force(t), altitude: stroke.altitude,
                               azimuth: SIMD2(0.6, 0.8), time: time, isPencil: true)
        }
        let f = t * Float(stroke.points.count - 1)
        let i = min(stroke.points.count - 2, Int(f))
        let p = stroke.points[i] + (stroke.points[i + 1] - stroke.points[i]) * (f - Float(i))
        // Forces in the suite are written for a sensitivity of 1.
        return BrushSample(position: p * size, force: stroke.force(t), altitude: stroke.altitude,
                           azimuth: SIMD2(0.6, 0.8), time: time, isPencil: true)
    }

    func restore(engine: StrokeEngine) {
        if let basePigment {
            engine.brush.pigment = basePigment
            engine.brush.metal = baseMetal
            engine.brush.sensitivity = baseSensitivity
            self.basePigment = nil
        }
        if let baseLoad {
            engine.brush.load = baseLoad
            self.baseLoad = nil
        }
    }

    func advance(engine: StrokeEngine, now: TimeInterval) {
        guard !isFinished else { return }
        let stroke = strokes[index]
        guard !stroke.points.isEmpty else {
            index += 1
            return
        }
        guard let start = started else {
            started = now
            if baseLoad == nil { baseLoad = engine.brush.load }
            if let load = stroke.load { engine.brush.load = load }
            // Always the same thick black ink, whatever the desk is set to.
            let standard = InkColor.presets[0].rgb.absorbance * 0.66
            basePigment = engine.brush.pigment
            baseMetal = engine.brush.metal
            baseSensitivity = engine.brush.sensitivity
            engine.brush.sensitivity = 1
            engine.brush.pigment = gold ? InkColor.goldPigment : standard * stroke.dilution
            engine.brush.metal = gold ? 1 : 0
            renderer.beginStroke()
            engine.begin(sample(stroke, t: 0, time: now))
            return
        }
        let elapsed = now - start
        if elapsed <= stroke.hold {
            engine.move(sample(stroke, t: 0, time: now))
        } else if elapsed <= stroke.hold + stroke.duration {
            engine.move(sample(stroke, t: Float((elapsed - stroke.hold) / max(1e-4, stroke.duration)), time: now))
        } else if engine.isActive {
            engine.move(sample(stroke, t: 1, time: now))
            engine.end()
            if let basePigment {
                engine.brush.pigment = basePigment
                self.basePigment = nil
            }
            engine.brush.metal = baseMetal
            engine.brush.sensitivity = baseSensitivity
        } else if elapsed > stroke.hold + stroke.duration + stroke.pause {
            index += 1
            started = nil
            if isFinished { restore(engine: engine) }
        }
    }
}

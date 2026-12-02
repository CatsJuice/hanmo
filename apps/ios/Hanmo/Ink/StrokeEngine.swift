import Foundation
import simd

/// One reading of the Pencil (or a finger), already mapped into sheet pixels.
struct BrushSample {
    var position: SIMD2<Float>
    /// Normalised force 0…1. Ignored when `isPencil` is false.
    var force: Float
    /// Radians above the sheet: π/2 is upright.
    var altitude: Float
    /// Direction the back of the Pencil leans towards, in sheet space.
    var azimuth: SIMD2<Float>
    var time: TimeInterval
    var isPencil: Bool
}

/// Turns Pencil readings into brush footprints.
///
/// The tuft is modelled as a root (under the hand) dragging a tip behind it on a leash whose
/// length grows with pressure and tilt. That single mechanism yields 藏锋/露锋 at the start of a
/// stroke, 中锋 when upright, 侧锋 when the Pencil is laid over, and the lag of the hairs in turns.
final class StrokeEngine {
    let brush: BrushState
    var paper = PaperKind.presets[0]
    var pxPerCM: Float = 36

    private(set) var isActive = false
    private(set) var stamps: [StampInstance] = []
    private(set) var seepStamps: [StampInstance] = []
    private(set) var boundsMin = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
    private(set) var boundsMax = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)

    private var root = SIMD2<Float>()
    /// Where the hand is taken to be: the Pencil's position with its tremor smoothed away.
    private var aim = SIMD2<Float>()
    private var tip = SIMD2<Float>()
    private var width: Float = 1
    private var press: Float = 0
    private var axis = SIMD2<Float>(0, -1)
    private var travel = SIMD2<Float>(0, 1)
    private var speed: Float = 0
    private var lastTime: TimeInterval = 0
    private var startTime: TimeInterval = 0
    private var distance: Float = 0
    /// Random phase of the bristle pattern for the current stroke.
    private(set) var seed: Float = 0
    private var isPencil = false
    private var lastSample: BrushSample?

    init(brush: BrushState) {
        self.brush = brush
    }

    private var maxWidth: Float { max(2, brush.maxWidthCM * pxPerCM) }
    private var softness: Float { Float(brush.kind.softness) }

    func takeStamps() -> (contact: [StampInstance], seep: [StampInstance], min: SIMD2<Float>, max: SIMD2<Float>) {
        defer {
            stamps.removeAll(keepingCapacity: true)
            seepStamps.removeAll(keepingCapacity: true)
            boundsMin = SIMD2(repeating: .greatestFiniteMagnitude)
            boundsMax = SIMD2(repeating: -.greatestFiniteMagnitude)
        }
        return (stamps, seepStamps, boundsMin, boundsMax)
    }

    // MARK: Sensor mapping

    private func targetPress(_ s: BrushSample) -> Float {
        if s.isPencil {
            // A soft brush splays under less force than a stiff one. Low sensitivity keeps light
            // and medium force thin and saves the full width for a really heavy hand.
            let k = brush.sensitivity
            let gain = 0.6 + 1.3 * k + 0.25 * softness
            return min(1, pow(max(0, s.force) * gain, 1.9 - 0.7 * k))
        }
        // No force sensor: slower movement presses harder, and the stroke eases in.
        let ease = min(1, Float(s.time - startTime) / 0.14)
        let p = 0.62 - 0.42 * min(1, speed / (pxPerCM * 45))
        return max(0.1, p) * (0.25 + 0.75 * ease)
    }

    /// How far the Pencil is laid over: 0 at a normal writing angle, 1 when nearly flat.
    private func tilt(_ s: BrushSample) -> Float {
        guard s.isPencil else { return 0 }
        return min(1, max(0, (cos(s.altitude) - 0.55) / 0.4))
    }

    private func footprintWidth(press: Float, tilt: Float) -> Float {
        maxWidth * (0.045 + 0.955 * press) * (1 + 0.6 * tilt)
    }

    // MARK: Stroke lifecycle

    /// `seed` repeats a recorded stroke's bristle pattern; nil picks a fresh one.
    func begin(_ s: BrushSample, seed fixedSeed: Float? = nil) {
        isActive = true
        lastSample = s
        isPencil = s.isPencil
        root = s.position
        aim = s.position
        tip = s.position
        lastTime = s.time
        startTime = s.time
        speed = 0
        distance = 0
        seed = fixedSeed ?? Float.random(in: 0...1)
        press = targetPress(s) * 0.5
        width = footprintWidth(press: press, tilt: tilt(s))
        axis = simd_length(s.azimuth) > 0.1 ? simd_normalize(s.azimuth) : SIMD2(0.5, 0.86)
        deposit(root: root, tip: tip, width: width, stepLength: 0)
    }

    func move(_ s: BrushSample) {
        guard isActive else { return }
        lastSample = s
        let dt = Float(min(0.05, max(1.0 / 480.0, s.time - lastTime)))
        lastTime = s.time

        // Drag of the hairs on the paper: rough paper and soft brushes trail the hand more.
        // Stabiliser: follow the hand through a low-pass filter, up to about a tenth of a
        // second behind at full strength. Quick wobbles cancel out; the line's course stays.
        let steady = brush.stabilizer * brush.stabilizer * 0.11
        aim = steady > 0.0005 ? aim + (s.position - aim) * (1 - exp(-dt / steady)) : s.position
        let tau = 0.004 + 0.03 * Float(paper.friction) * (0.5 + softness)
        let newRoot = root + (aim - root) * (1 - exp(-dt / tau))

        press += (targetPress(s) - press) * (1 - exp(-dt / 0.028))
        let tiltAmount = tilt(s)
        let newWidth = footprintWidth(press: press, tilt: tiltAmount)
        let leash = newWidth * (0.85 + 1.3 * tiltAmount) * (0.8 + 0.4 * softness)

        // The tip is dragged behind the root…
        var newTip = tip
        let back = newTip - newRoot
        let backLength = simd_length(back)
        if backLength > leash { newTip = newRoot + back / backLength * leash }
        // …and a tilted brush lays its hairs out away from the handle.
        if tiltAmount > 0.01, simd_length(s.azimuth) > 0.1 {
            let rest = newRoot - simd_normalize(s.azimuth) * leash
            newTip += (rest - newTip) * tiltAmount * (1 - exp(-dt / 0.05))
        }

        let seg = newRoot - root
        let segLength = simd_length(seg)
        if segLength > 0.25 {
            travel = seg / segLength
            speed += (segLength / dt - speed) * 0.35
            let spacing = max(0.75, min(width, newWidth) * 0.09)
            let count = max(1, Int((segLength / spacing).rounded(.up)))
            let stepLength = segLength / Float(count)
            for i in 1...count {
                let t = Float(i) / Float(count)
                let r = root + seg * t
                let tp = tip + (newTip - tip) * t
                let w = width + (newWidth - width) * t
                distance += stepLength
                deposit(root: r, tip: tp, width: w, stepLength: stepLength)
            }
            root = newRoot
            tip = newTip
            width = newWidth
        } else {
            // Barely moving: let pressure and tilt reshape the footprint in place.
            tip = newTip + (root - newRoot)
            width = newWidth
            speed *= 0.9
            // Pressing down in place (顿笔) spreads the hairs over fresh paper.
            deposit(root: root, tip: tip, width: width, stepLength: 0)
        }
    }

    /// Called every frame while the brush rests on the sheet: ink keeps seeping out of a loaded
    /// brush, so lingering on absorbent paper grows a blot.
    func tick(dt: Float, now: TimeInterval) {
        guard isActive else { return }
        // Touch events stop when the hand stops, but the hairs keep catching up with it.
        if var held = lastSample, now - lastTime > 0.02 {
            held.time = now
            move(held)
        }
        guard brush.load > 0.04 else { return }
        let absorb = Float(paper.absorbency)
        let still = max(0, 1 - speed / (pxPerCM * 6))
        guard still > 0.01 else { return }
        let rate = dt * still * brush.load
        seep(root: root, tip: tip, width: width, pigment: rate * (0.6 + 1.2 * absorb), water: rate * (0.5 + 3.0 * absorb))
        consume(area: width * width * rate * 1.5)
        speed *= 0.8
    }

    func end() {
        guard isActive else { return }
        // The stabiliser runs behind the hand: let the line arrive where the Pencil left.
        if var held = lastSample, isPencil, simd_distance(aim, held.position) > 1.5 {
            for _ in 0..<10 where simd_distance(aim, held.position) > 0.75 {
                held.time = lastTime + 1.0 / 120.0
                // Lifting off: the pressure is on its way to nothing.
                held.force *= 0.8
                move(held)
            }
        }
        // A finger cannot ease off pressure, so finish the stroke with a short taper.
        if !isPencil, speed > pxPerCM * 2 {
            var w = width
            var r = root
            var tp = tip
            for _ in 0..<8 {
                let stepLength = w * 0.14
                r += travel * stepLength
                w *= 0.74
                let back = tp - r
                let leash = w * 0.85
                if simd_length(back) > leash { tp = r + simd_normalize(back) * leash }
                distance += stepLength
                deposit(root: r, tip: tp, width: w, stepLength: stepLength)
            }
        }
        isActive = false
    }

    func cancel() {
        isActive = false
        _ = takeStamps()
    }

    // MARK: Deposition

    private var speedN: Float { min(1.5, speed / (pxPerCM * 60)) }

    /// 0 = every hair wet, 1 = only the wettest hairs still leave their tracks, beyond 1 the
    /// last of them give out. How much ink is left decides it; speed only pushes a brush that is
    /// already running low further along, so a fast stroke and a slow one differ in degree.
    private var currentDryness: Float {
        let load = brush.load
        let empty = min(1, max(0, (0.5 - load) / 0.5))
        let base = 0.78 * pow(empty, 1.4)
        let hurry = speedN * (0.1 + 0.3 * empty)
        let last = 0.35 * (1 - min(1, load / 0.04))
        return min(1.35, max(0, base + hurry + Float(paper.grain - 0.5) * 0.2 + last))
    }

    /// Footprint of the moving brush. Wherever a wet hair touches, the paper takes on ink to the
    /// level the brush is carrying; speed and a dry brush thin the coverage (飞白), not the tone.
    private func deposit(root r: SIMD2<Float>, tip tp: SIMD2<Float>, width w: Float, stepLength: Float) {
        let load = brush.load
        guard load > 0.003 else { return }
        let absorb = Float(paper.absorbency)
        let thin = min(1.35, max(0.9, 1.35 - 0.15 * simd_reduce_max(brush.pigment)))
        // The tone holds while there is ink to spare, then greys a little as the hairs dry out.
        let pigment = 2.6 * (0.55 + 0.45 * min(1, load / 0.3))
        // Past about three-quarters full the brush is dripping wet and floods the paper (涨墨).
        let water = (0.06 + 1.4 * load * load + 3.2 * max(0, load - 0.75)) * (0.7 + 0.5 * absorb) * thin / (1 + 0.5 * speedN)
        stamps.append(instance(root: r, tip: tp, width: w, pigment: pigment, water: water))
        // A dry brush only touches here and there, so it gives up its last ink slowly.
        let touching = max(0.2, 1 - 0.8 * currentDryness)
        consume(area: stepLength * w * (0.45 + 1.1 * load) * touching)
    }

    private func consume(area: Float) {
        let reservoir = 22 * maxWidth * maxWidth * Float(brush.kind.capacity)
        brush.load = max(0, brush.load - area / reservoir)
    }

    private func seep(root r: SIMD2<Float>, tip tp: SIMD2<Float>, width w: Float, pigment: Float, water: Float) {
        guard brush.load > 0.003 else { return }
        var s = instance(root: r, tip: tp, width: w, pigment: pigment, water: water)
        s.radii.z = 0 // soaks in everywhere, no bristle gaps
        s.misc.x = 0
        seepStamps.append(s)
    }

    private func instance(root r: SIMD2<Float>, tip tp: SIMD2<Float>, width w: Float, pigment: Float, water: Float) -> StampInstance {
        let load = brush.load
        let dryness = currentDryness
        let rootRadius = max(0.6, w * 0.5)
        let tipRadius = max(0.4, w * 0.11)
        let d = r - tp
        if simd_length(d) > 0.5 { axis = simd_normalize(d) }
        let pg = brush.pigment * pigment
        let pad = rootRadius + 4
        // Edge raggedness: none to speak of while the hairs are wet, growing as they dry, and
        // always in proportion to how rough the paper is.
        let rough = min(1.2, Float(paper.grain) * (0.12 + 1.7 * dryness))
        boundsMin = simd_min(boundsMin, simd_min(r, tp) - pad)
        boundsMax = simd_max(boundsMax, simd_max(r, tp) + pad)
        return StampInstance(
            tipRoot: SIMD4(tp.x, tp.y, r.x, r.y),
            radii: SIMD4(tipRadius, rootRadius, dryness, distance),
            pigment: SIMD4(pg.x, pg.y, pg.z, water),
            misc: SIMD4(rough, seed, axis.x, axis.y),
            extra: SIMD4(Float(paper.absorbency) * min(1, water / 1.5) * 5 * pxPerCM / 36, 0, 0, 0))
    }
}

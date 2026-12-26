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
    /// 0…1: how far a hand with no force sensor has sunk the brush in by lingering (顿笔).
    private var dwell: Float = 0
    private var axis = SIMD2<Float>(0, -1)
    private var travel = SIMD2<Float>(0, 1)
    private var pendingStep: Float = 0
    private var speed: Float = 0
    private var lastTime: TimeInterval = 0
    private var startTime: TimeInterval = 0
    private var distance: Float = 0
    /// Random phase of the bristle pattern for the current stroke.
    private(set) var seed: Float = 0
    private var isPencil = false
    private var lastSample: BrushSample?

    /// The speed the hand had a moment ago: what carries the brush on as it lifts.
    private var momentum: Float = 0
    /// Seconds the momentum of a hand with no force sensor lasts once it slows down…
    private static let liftTime: Float = 0.12
    /// …and how much longer in the strokes that are flicked off the paper: 撇, 提 and 钩.
    private static let flickTime: Float = 0.16
    /// Where the hairs come to rest from the root when nothing tells how the brush is held: up
    /// and to the left, as in a right hand.
    private static let lean = SIMD2<Float>(-0.62, -0.78)
    /// A Pencil's way into a stroke (露锋): the brush is fully down after this many seconds held
    /// still…
    private static let entryTime: Float = 0.12
    /// …or after travelling this share of the brush's full width.
    private static let entryLength: Float = 0.3
    /// How far a Pencil's hairs run on past where it left the glass, against a finger's. The
    /// Pencil has already told how it lifted, so they need not guess as far.
    private static let penCarry: Float = 0.6
    /// 0…1: how far a Pencil has come into the stroke. A brush lands on the very point of its
    /// hairs, so the footprint opens from nothing over the first stretch however hard the Pencil
    /// hits the glass; held still, it opens in place instead.
    private var entry: Float = 1

    init(brush: BrushState) {
        self.brush = brush
    }

    private var maxWidth: Float { max(2, brush.maxWidthCM * pxPerCM) }
    private var softness: Float { Float(brush.kind.softness) }
    var hasPendingStamps: Bool { !stamps.isEmpty || !seepStamps.isEmpty }

    typealias PendingStamps = (contact: [StampInstance], seep: [StampInstance], min: SIMD2<Float>, max: SIMD2<Float>)

    /// The renderer uploads the stamps synchronously. Clear after the upload so both
    /// arrays can keep their storage for the next frame.
    func withPendingStamps<Result>(_ consume: (PendingStamps) -> Result) -> Result {
        let result = consume((stamps, seepStamps, boundsMin, boundsMax))
        if !stamps.isEmpty { stamps.removeAll(keepingCapacity: true) }
        if !seepStamps.isEmpty { seepStamps.removeAll(keepingCapacity: true) }
        boundsMin = SIMD2(repeating: .greatestFiniteMagnitude)
        boundsMax = SIMD2(repeating: -.greatestFiniteMagnitude)
        return result
    }

    func takeStamps() -> PendingStamps { withPendingStamps { $0 } }

    // MARK: Sensor mapping

    private func targetPress(_ s: BrushSample) -> Float {
        if s.isPencil {
            // A soft brush splays under less force than a stiff one. Low sensitivity keeps light
            // and medium force thin and saves the full width for a really heavy hand.
            let k = brush.sensitivity
            let gain = 0.6 + 1.3 * k + 0.25 * softness
            return min(1, pow(max(0, s.force) * gain, 1.9 - 0.7 * k))
        }
        // No force sensor: slower movement presses harder. The brush comes down as it sets off,
        // so a stroke begins at a point (露锋), or settles where it stands if the hand waits.
        let ease = min(1, max(Float(s.time - startTime) / 0.3, distance / (0.35 * maxWidth)))
        let p = max(0.1, 0.56 - 0.3 * min(1, speed / (pxPerCM * 45)))
        // Holding the brush where it is presses it in, up to the full width.
        return (p + (1 - p) * dwell) * (0.12 + 0.88 * ease)
    }

    /// Without a force sensor, staying put is the only way to press: the brush sinks in while it
    /// is held still, keeps its weight through a slow drag, and rises again as the hand speeds up.
    private func settle(_ dt: Float) {
        if isPencil { return }
        let cm = speed / pxPerCM
        let still = 1 - min(1, cm / 2)
        let hurry = min(1, max(0, (cm - 5) / 25))
        dwell = min(1, max(0, dwell + dt * (still / 0.9 - hurry / 0.3)))
    }

    /// How far the Pencil is laid over: 0 at a normal writing angle, 1 when nearly flat.
    private func tilt(_ s: BrushSample) -> Float {
        guard s.isPencil else { return 0 }
        return min(1, max(0, (cos(s.altitude) - 0.55) / 0.4))
    }

    private func footprintWidth(press: Float, tilt: Float) -> Float {
        maxWidth * (0.045 + 0.955 * press) * (1 + 0.6 * tilt) * entry
    }

    /// See `entry`. A finger has its own way in, through `targetPress`.
    private func entryAt(_ time: TimeInterval) -> Float {
        guard isPencil else { return 1 }
        let e = min(1, max(0, max(Float(time - startTime) / Self.entryTime, distance / (Self.entryLength * maxWidth))))
        return e * (2 - e)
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
        dwell = 0
        momentum = 0
        travel = SIMD2(0, 1)
        pendingStep = 0
        seed = fixedSeed ?? Float.random(in: 0...1)
        entry = entryAt(s.time)
        press = targetPress(s) * 0.5
        width = footprintWidth(press: press, tilt: tilt(s))
        axis = simd_length(s.azimuth) > 0.1 ? simd_normalize(s.azimuth) : SIMD2(0.5, 0.86)
        deposit(root: root, tip: tip, width: width, stepLength: 0)
    }

    func move(_ s: BrushSample) {
        guard isActive else { return }
        let rawDT = s.time - lastTime
        lastSample = s
        let dt = Float(min(0.05, max(1.0 / 480.0, rawDT)))
        if s.time > lastTime { lastTime = s.time }

        // Drag of the hairs on the paper: rough paper and soft brushes trail the hand more.
        // Stabiliser: follow the hand through a low-pass filter, up to about a tenth of a
        // second behind at full strength. Quick wobbles cancel out; the line's course stays.
        let steady = brush.stabilizer * brush.stabilizer * 0.11
        aim = steady > 0.0005 ? aim + (s.position - aim) * (1 - exp(-dt / steady)) : s.position
        // Gold paste is stiffer than ink and holds the hairs back further.
        let tau = (0.004 + 0.03 * Float(paper.friction) * (0.5 + softness)) * (1 + 0.5 * brush.body)
        let newRoot = root + (aim - root) * (1 - exp(-dt / tau))

        settle(dt)
        entry = entryAt(s.time)
        // The Pencil knocks against the glass as it lands: on the way in, pressure builds more
        // slowly, so the jolt does not swell the head of the stroke. Easing off, the hairs spring
        // back together quicker than pressing spreads them, so a stroke thins as soon as the hand
        // lightens.
        let target = targetPress(s)
        let lag: Float = target > press ? 0.028 + 0.05 * (1 - entry) : 0.018
        press += (target - press) * (1 - exp(-dt / lag))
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
        if !isPencil {
            // No telling how the brush is held: the hairs drift to where a right hand rests them,
            // which cuts the head of a stroke at a slant and turns its end over when the hand pauses.
            newTip += (newRoot + Self.lean * leash * 0.9 - newTip) * 0.35 * (1 - exp(-dt / 0.05))
        }

        let seg = newRoot - root
        let segLength = simd_length(seg)
        if segLength > 0.25 {
            let totalStep = segLength + pendingStep
            pendingStep = 0
            travel = seg / segLength
            speed += (segLength / dt - speed) * 0.35
            let spacing = max(0.75, min(width, newWidth) * 0.09)
            let count = max(1, Int((segLength / spacing).rounded(.up)))
            let distStep = segLength / Float(count)
            let inkStep = totalStep / Float(count)
            for i in 1...count {
                let t = Float(i) / Float(count)
                let r = root + seg * t
                let tp = tip + (newTip - tip) * t
                let w = width + (newWidth - width) * t
                distance += distStep
                deposit(root: r, tip: tp, width: w, stepLength: inkStep)
            }
            root = newRoot
            tip = newTip
            width = newWidth
        } else if simd_distance(aim, root) > 0.35, segLength > 1e-4 {
            travel = seg / segLength
            speed += (segLength / dt - speed) * 0.35
            root = newRoot
            tip = newTip
            width = newWidth
            distance += segLength
            pendingStep += segLength
            let spacing = max(0.75, newWidth * 0.09)
            if pendingStep >= spacing {
                deposit(root: root, tip: tip, width: width, stepLength: pendingStep)
                pendingStep = 0
            }
        } else {
            // Barely moving: let pressure and tilt reshape the footprint in place.
            tip = newTip + (root - newRoot)
            width = newWidth
            speed *= pow(0.9, dt * 120)
            // Pressing down in place (顿笔) spreads the hairs over fresh paper.
            deposit(root: root, tip: tip, width: width, stepLength: 0)
        }
        momentum = max(speed, momentum * exp(-dt / (Self.liftTime + Self.flickTime * flick)))
    }

    /// 0…1: how much the stroke is one that ends in a flick, those that leave to the left or upwards.
    private var flick: Float {
        let f = min(1, max(0, (max(-travel.x, -travel.y) - 0.2) / 0.4))
        return f * f * (3 - 2 * f)
    }

    /// A Pencil says when it is lifting by its force; a finger does not. So the brush is taken to
    /// leave the paper as the hand was moving: it runs on from where the hairs had got to, through
    /// where the hand left and as far again as its momentum carries, thinning to a point (出锋).
    /// A hand that stopped first has no momentum, and leaves a full end.
    /// `endWidth` is the share of the footprint still pressed down as it lifts: 0 runs out to a
    /// point, 1 keeps the full end.
    private func flickOff(to end: SIMD2<Float>, endWidth: Float = 0, carryScale: Float = 1) {
        let w = width
        let gap = simd_distance(end, root)
        // Pressure still on as it lifts holds the hairs together: they carry on less far.
        let carry = min(1.6 * w, momentum * 0.035 * (1 + 1.8 * flick)) * carryScale * (1 - endWidth)
        let span = gap + carry
        guard span >= 1 else { return }
        // The hairs run behind the hand: first to where it left, then straight on.
        let along = gap > 0.3 * w ? (end - root) / gap : travel
        // A brush lifted nearly where it stood leaves its whole footprint.
        let sharp = min(1, span / (0.5 * w))
        let count = max(2, Int((span / max(0.75, w * 0.07)).rounded(.up)))
        let stepLength = span / Float(count)
        var r = root
        var tp = tip
        for i in 1...count {
            let f = 1 - sharp * (1 - endWidth) * (1 - max(0.07, pow(1 - Float(i) / Float(count), 1.15)))
            let wi = w * f
            r += along * stepLength
            let back = tp - r
            let backLength = simd_length(back)
            let leash = wi * 0.85
            if backLength > leash { tp = r + back / backLength * leash }
            distance += stepLength
            deposit(root: r, tip: tp, width: wi, stepLength: stepLength)
        }
        root = r
        tip = tp
    }

    /// Called every frame while the brush rests on the sheet: ink keeps seeping out of a loaded
    /// brush, so lingering on absorbent paper grows a blot.
    func tick(dt: Float, now: TimeInterval) {
        guard isActive else { return }
        let step = max(0, dt)
        // Touch events stop when the hand stops, but the hairs keep catching up with it.
        if var held = lastSample, now - lastTime > 0.02 {
            held.time = now
            move(held)
        }
        let absorb = Float(paper.absorbency)
        let still = max(0, 1 - speed / (pxPerCM * 6))
        // A hand still moving sets the speed itself; only one coming to rest lets it fall away.
        guard still > 0.01 else { return }
        speed *= pow(0.8, step * 60)
        guard brush.load > 0.04 else { return }
        // Ink only starts to seep once the brush has stood a moment, not the instant it lands.
        let rate = step * still * brush.load * min(1, max(0, Float(now - startTime) / 0.15))
        // Gold paste stays where it is put.
        let runny = rate * (1 - brush.body)
        if runny > 0 {
            seep(root: root, tip: tip, width: width, pigment: runny * (0.6 + 1.2 * absorb), water: runny * (0.5 + 3.0 * absorb))
            consume(area: width * width * runny * 1.5)
        }
    }

    func end() {
        guard isActive else { return }
        if pendingStep > 0 {
            deposit(root: root, tip: tip, width: width, stepLength: pendingStep)
            pendingStep = 0
        }
        // The stabiliser runs behind the hand: let the line arrive where the Pencil left.
        if var held = lastSample, isPencil, simd_distance(aim, held.position) > 1.5 {
            for _ in 0..<10 where simd_distance(aim, held.position) > 0.75 {
                held.time = lastTime + 1.0 / 120.0
                // Lifting off: the pressure is on its way to nothing.
                held.force *= 0.8
                move(held)
            }
        }
        if let held = lastSample {
            if isPencil {
                // The hairs trail the Pencil, so they are still short of where it left the glass:
                // run them on to there, letting the footprint go as the pressure went. A Pencil
                // eased off as it flew leaves a point (出锋); one lifted where it stood, still
                // pressing, its full end.
                let endWidth = min(1, targetPress(held) / max(0.02, press))
                flickOff(to: held.position, endWidth: endWidth, carryScale: Self.penCarry)
            } else {
                flickOff(to: held.position)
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
        // The point of the hairs, the first to land, carries less water than the belly.
        let inkWater = (0.06 + 1.4 * load * load + 3.2 * max(0, load - 0.75)) * (0.7 + 0.5 * absorb) * thin
            * (0.35 + 0.65 * entry) / (1 + 0.5 * speedN)
        // Gold carries just enough water to glisten until it dries: less than the fibres hold,
        // so it never runs.
        let body = brush.body
        let water = inkWater + (0.22 - inkWater) * body
        let stamp = instance(root: r, tip: tp, width: w, pigment: pigment, water: water)
        stamps.append(stamp)
        // A dry brush only touches here and there, so it gives up its last ink slowly.
        let touching = max(0.2, 1 - 0.8 * stamp.radii.z)
        consume(area: stepLength * w * (0.45 + 1.1 * load) * touching * (1 + 0.25 * body))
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
        let pg = brush.dye * pigment
        let body = brush.body
        let feather = Float(paper.absorbency) * min(1, water / 1.5) * 5 * pxPerCM / 36 * (1 - body)
        let pad = rootRadius + 4 + feather
        // Edge raggedness: none to speak of while the hairs are wet, growing as they dry, and
        // always in proportion to how rough the paper is.
        let rough = min(1.2, Float(paper.grain) * (0.12 + 1.7 * dryness)) * (1 - 0.45 * body)
        boundsMin = simd_min(boundsMin, simd_min(r, tp) - pad)
        boundsMax = simd_max(boundsMax, simd_max(r, tp) + pad)
        return StampInstance(
            tipRoot: SIMD4(tp.x, tp.y, r.x, r.y),
            radii: SIMD4(tipRadius, rootRadius, dryness, distance),
            pigment: SIMD4(pg.x, pg.y, pg.z, water),
            misc: SIMD4(rough, seed, axis.x, axis.y),
            extra: SIMD4(feather, 4.2 * brush.metal * (0.6 + 0.4 * min(1, load / 0.3)), 0, 0))
    }
}

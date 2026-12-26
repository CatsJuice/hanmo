import SwiftUI
import simd

/// Live state of the brush in the hand. Mutated at touch rate on the main thread by the
/// paper canvas and the inkstone, so it is deliberately *not* observable.
final class BrushState {
    var kind = BrushKind.presets[1]
    /// 粗细倍率
    var scale: Float = 1
    /// 含墨量 0…1。0.8 以上为饱墨（易涨墨），在砚边逼墨可降下来。
    var load: Float = 0
    /// 压感灵敏度 0…1：越高，越轻的力就能把笔按开。
    var sensitivity: Float = 0.35
    /// 防抖强度 0…1：越高，笔迹越是慢半拍地跟着手走，手抖被抹平。
    var stabilizer: Float = 0.25
    /// 笔上墨的色料强度（吸收率 × 浓度）
    var pigment = SIMD3<Float>(repeating: 2.4)
    /// 砚池里墨的色料强度
    var poolPigment = SIMD3<Float>(repeating: 2.4)
    /// 笔上墨里的金（泥金），0 为没有
    var metal: Float = 0
    /// 砚池里墨的金
    var poolMetal: Float = 0
    /// 清水盂里已经洗进去的墨（吸收率）。换水归零。
    var waterMurk = SIMD3<Float>()

    var maxWidthCM: Float { Float(kind.widthCM) * scale }

    /// Colour of the ink currently on the brush, for drawing the tuft.
    var inkRGB: SIMD3<Float> {
        SIMD3(exp(-pigment.x), exp(-pigment.y), exp(-pigment.z))
    }

    /// 0…1: how much the ink on the brush behaves like gold paste rather than like water.
    var body: Float { min(1, metal / 0.35) }

    /// The dye in the ink besides its gold. Gold hides what little of another ink is left in it.
    var dye: SIMD3<Float> {
        guard metal > 0 else { return pigment }
        let show = 1 - min(1, metal)
        return simd_max(pigment - InkColor.goldPigment * metal, .zero) * (show * show)
    }

    private func mixMetal(_ v: Float) {
        // The last trace goes, or a brush once dipped in gold would never be quite rid of it.
        metal = poolMetal == 0 && v < 0.02 ? 0 : v
    }

    /// 蘸墨：笔在砚池中停留，墨量上升并与池中墨色按量混合。
    func dip(dt: Float, press: Float) {
        let added = min(1 - load, dt * (0.9 + 1.6 * press))
        guard added > 0 else {
            let k = min(1, dt * 1.5)
            pigment += (poolPigment - pigment) * k
            mixMetal(metal + (poolMetal - metal) * k)
            return
        }
        let total = load + added
        pigment = (pigment * load + poolPigment * added) / max(total, 1e-4)
        mixMetal((metal * load + poolMetal * added) / max(total, 1e-4))
        load = total
    }

    /// 逼墨 / 舔笔：在砚边刮过 `distance`（以砚台直径为 1）。返回被刮下的墨量。
    func scrape(distance: Float, press: Float) -> Float {
        let floor: Float = 0.45
        guard load > floor else { return 0 }
        let removed = min(load - floor, (load - floor) * distance * (0.9 + 1.6 * press))
        load -= removed
        return removed
    }

    /// 涮笔：笔在清水里，搅动得越快洗得越快。洗下来的墨进到水里。返回是否还在出墨。
    func rinse(dt: Float, agitation: Float) -> Bool {
        guard load > 0.002 else {
            load = 0
            return false
        }
        let removed = min(load, dt * (0.3 + 3.2 * agitation) * max(load, 0.25))
        load -= removed
        waterMurk = simd_min(waterMurk + pigment * removed * 0.4, SIMD3(repeating: 5))
        return true
    }
}

/// How the rubber takes ink off: under a round tip, or a whole guide cell at a touch.
enum EraserMode: String {
    case free, cell
}

/// How much ink the brush holds, for the gauge. On its own so that the ten updates a second
/// while writing redraw the gauge and nothing else.
@MainActor
final class LoadMeter: ObservableObject {
    @Published var value: Double = 0
    @Published var inkRGB = SIMD3<Float>(repeating: 0.09)
}

@MainActor
final class DeskSession: ObservableObject {
    let brushState = BrushState()
    let meter = LoadMeter()

    @Published var brush: BrushKind {
        didSet {
            // A brush taken fresh from the rest is dry.
            if oldValue.id != brush.id { brushState.load = 0 }
            brushState.kind = brush
            persist()
        }
    }
    @Published var brushScale: Double {
        didSet { brushState.scale = Float(brushScale); persist() }
    }
    @Published var ink: InkSettings {
        didSet {
            brushState.poolPigment = ink.pigment
            brushState.poolMetal = ink.metal
            persist()
        }
    }
    /// 压感灵敏度 0…1
    @Published var pressure: Double {
        didSet { brushState.sensitivity = Float(pressure); persist() }
    }
    /// 防抖强度 0…1
    @Published var stabilizer: Double {
        didSet { brushState.stabilizer = Float(stabilizer); persist() }
    }
    /// The rubber is in the hand instead of the brush. Not kept between launches.
    @Published var erasing = false
    @Published var eraserMode: EraserMode {
        didSet { persist() }
    }
    /// Width of the round rubber on the paper, in centimetres.
    @Published var eraserSize: Double {
        didSet { persist() }
    }
    /// 特效：雪. How big the snow last fell, 0…1: what a work starts with when it is first made
    /// to snow. Whether it snows, and how big, is the work's own.
    @Published var snowSize: Double {
        didSet { persist() }
    }
    /// Bumped when the water is changed, to wake the bowl.
    @Published var waterEpoch = 0

    private var timer: Timer?

    init() {
        let defaults = UserDefaults.standard
        let brushID = defaults.string(forKey: "brush")
        brush = BrushKind.presets.first { $0.id == brushID } ?? BrushKind.presets[1]
        let scale = defaults.double(forKey: "brushScale")
        brushScale = scale > 0 ? scale : 1
        if let data = defaults.data(forKey: "ink"), let saved = try? JSONDecoder().decode(InkSettings.self, from: data) {
            ink = saved
        } else {
            ink = InkSettings()
        }
        pressure = defaults.object(forKey: "pressure") as? Double ?? 0.35
        stabilizer = defaults.object(forKey: "stabilizer") as? Double ?? 0.25
        eraserMode = EraserMode(rawValue: defaults.string(forKey: "eraserMode") ?? "") ?? .free
        eraserSize = defaults.object(forKey: "eraserSize") as? Double ?? 1.6
        snowSize = defaults.object(forKey: "snowSize") as? Double ?? 0.45
        brushState.sensitivity = Float(pressure)
        brushState.stabilizer = Float(stabilizer)
        brushState.kind = brush
        brushState.scale = Float(brushScale)
        brushState.poolPigment = ink.pigment
        brushState.pigment = ink.pigment
        brushState.poolMetal = ink.metal
        brushState.metal = ink.metal
        meter.inkRGB = brushState.inkRGB

        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let load = Double(self.brushState.load)
                if abs(load - self.meter.value) > 0.004 { self.meter.value = load }
                let rgb = self.brushState.inkRGB
                if simd_distance(rgb, self.meter.inkRGB) > 0.01 { self.meter.inkRGB = rgb }
            }
        }
    }

    deinit { timer?.invalidate() }

    /// 换一盂清水
    func changeWater() {
        brushState.waterMurk = .zero
        waterEpoch += 1
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(brush.id, forKey: "brush")
        defaults.set(brushScale, forKey: "brushScale")
        defaults.set(pressure, forKey: "pressure")
        defaults.set(stabilizer, forKey: "stabilizer")
        defaults.set(eraserMode.rawValue, forKey: "eraserMode")
        defaults.set(eraserSize, forKey: "eraserSize")
        defaults.set(snowSize, forKey: "snowSize")
        if let data = try? JSONEncoder().encode(ink) { defaults.set(data, forKey: "ink") }
    }
}

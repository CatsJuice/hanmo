import CoreMotion
import MetalKit
import SwiftUI
import simd

/// Layout must match `InkU` in Inkstone.metal.
private struct InkUniforms {
    var brush = SIMD4<Float>()
    var brushB = SIMD4<Float>()
    var film = SIMD4<Float>()
    var tuft = SIMD4<Float>()
    var prev = SIMD4<Float>()
    var brushInk = SIMD4<Float>()
    var poolInk = SIMD4<Float>()
    var px = SIMD4<Float>()
    var wash = SIMD4<Float>()
    var sway = SIMD4<Float>()
    var metal = SIMD4<Float>()
    var prevPool = SIMD4<Float>()
}

/// Shared GPU pipelines, samplers and pre-baked static LUTs across all vessels (inkstone & water bowl).
private final class InkstoneShared {
    static let shared = InkstoneShared()

    let device: MTLDevice?
    let queue: MTLCommandQueue?
    let linearClamp: MTLSamplerState?
    let mipClamp: MTLSamplerState?
    let linearRepeat: MTLSamplerState?

    let advectCS: MTLComputePipelineState?
    let divergenceCS: MTLComputePipelineState?
    let jacobi4CS: MTLComputePipelineState?
    let projectDyeCS: MTLComputePipelineState?
    let dyeOnlyCS: MTLComputePipelineState?
    let waveCS: MTLComputePipelineState?
    let surfCS: MTLComputePipelineState?
    let filmCS: MTLComputePipelineState?

    let baseBakePSO: MTLRenderPipelineState?
    let renderPSO: MTLRenderPipelineState?

    let silkTex: MTLTexture?
    let grainTex: MTLTexture?

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary(),
              let queue = device.makeCommandQueue() else {
            self.device = nil
            self.queue = nil
            self.linearClamp = nil
            self.mipClamp = nil
            self.linearRepeat = nil
            self.advectCS = nil
            self.divergenceCS = nil
            self.jacobi4CS = nil
            self.projectDyeCS = nil
            self.dyeOnlyCS = nil
            self.waveCS = nil
            self.surfCS = nil
            self.filmCS = nil
            self.baseBakePSO = nil
            self.renderPSO = nil
            self.silkTex = nil
            self.grainTex = nil
            return
        }
        self.device = device
        self.queue = queue

        func compute(_ name: String) -> MTLComputePipelineState? {
            guard let fn = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: fn)
        }
        func render(_ fragment: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fs_vert")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try? device.makeRenderPipelineState(descriptor: d)
        }

        advectCS = compute("ink_advect_cs")
        divergenceCS = compute("ink_divergence_cs")
        jacobi4CS = compute("ink_jacobi4_cs")
        projectDyeCS = compute("ink_project_dye_cs")
        dyeOnlyCS = compute("ink_dye_only_cs")
        waveCS = compute("ink_wave_cs")
        surfCS = compute("ink_surf_cs")
        filmCS = compute("ink_film_cs")

        baseBakePSO = render("ink_base_bake", .bgra8Unorm)
        renderPSO = render("ink_render", .bgra8Unorm)
        let silkBakePSO = render("ink_silk_bake", .rg16Float)
        let grainBakePSO = render("ink_grain_bake", .r8Unorm)

        let clampDesc = MTLSamplerDescriptor()
        clampDesc.minFilter = .linear
        clampDesc.magFilter = .linear
        clampDesc.sAddressMode = .clampToEdge
        clampDesc.tAddressMode = .clampToEdge
        linearClamp = device.makeSamplerState(descriptor: clampDesc)

        let mipDesc = MTLSamplerDescriptor()
        mipDesc.minFilter = .linear
        mipDesc.magFilter = .linear
        mipDesc.mipFilter = .linear
        mipDesc.sAddressMode = .clampToEdge
        mipDesc.tAddressMode = .clampToEdge
        mipClamp = device.makeSamplerState(descriptor: mipDesc)

        let repDesc = MTLSamplerDescriptor()
        repDesc.minFilter = .linear
        repDesc.magFilter = .linear
        repDesc.sAddressMode = .repeat
        repDesc.tAddressMode = .repeat
        linearRepeat = device.makeSamplerState(descriptor: repDesc)

        let silkDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: 1024, height: 1024, mipmapped: true)
        silkDesc.usage = [.renderTarget, .shaderRead]
        silkDesc.storageMode = .private
        let silk = device.makeTexture(descriptor: silkDesc)

        let grainDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 256, height: 256, mipmapped: false)
        grainDesc.usage = [.renderTarget, .shaderRead]
        grainDesc.storageMode = .private
        let grain = device.makeTexture(descriptor: grainDesc)

        if let cb = queue.makeCommandBuffer() {
            if let silk, let silkBakePSO {
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = silk
                rp.colorAttachments[0].loadAction = .dontCare
                rp.colorAttachments[0].storeAction = .store
                if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                    enc.setRenderPipelineState(silkBakePSO)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
                if let blit = cb.makeBlitCommandEncoder() {
                    blit.generateMipmaps(for: silk)
                    blit.endEncoding()
                }
            }
            if let grain, let grainBakePSO {
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = grain
                rp.colorAttachments[0].loadAction = .dontCare
                rp.colorAttachments[0].storeAction = .store
                if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                    enc.setRenderPipelineState(grainBakePSO)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    enc.endEncoding()
                }
            }
            cb.commit()
        }
        silkTex = silk
        grainTex = grain
    }
}

/// The device being shaken or tipped, for the liquid in the vessels to slosh with.
///
/// One feed of device motion (gyroscope and accelerometer fused) serves every vessel. Only
/// changes count: a device lying still, or held steadily at any angle, reads as zero, and the
/// vessels are woken only when the jolt clears a threshold, so they sleep as before otherwise.
final class DeskMotion {
    static let shared = DeskMotion()

    /// Which way the liquid is thrown, in the device's own axes (x right, y up in portrait), in g.
    private(set) var sway = SIMD2<Float>()
    /// A stroke is being written on the paper.
    var writing = false {
        didSet { if !writing { quietUntil = CACurrentMediaTime() + 0.4 } }
    }
    /// How many vessels currently have a brush touching them, so hand pressure does not wake the other.
    private var stirringCount = 0
    func setStirring(_ on: Bool) {
        stirringCount = max(0, stirringCount + (on ? 1 : -1))
        if stirringCount == 0 { quietUntil = CACurrentMediaTime() + 0.25 }
    }

    private let manager = CMMotionManager()
    private let vessels = NSHashTable<InkstoneView>.weakObjects()
    private var rest = SIMD2<Float>()
    private var primed = false
    private var quietUntil: CFTimeInterval = 0
    private var fake: Timer?

    func attach(_ vessel: InkstoneView) {
        vessels.add(vessel)
        if Perf.sway {
            if fake == nil {
                let began = CACurrentMediaTime()
                fake = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    let t = (CACurrentMediaTime() - began).truncatingRemainder(dividingBy: 5)
                    let jolt = t < 0.5 ? Float(sin(t * 4 * .pi)) * 0.6 : 0
                    self?.feed(SIMD2(jolt, jolt * 0.4))
                }
            }
            return
        }
        guard !manager.isDeviceMotionActive, manager.isDeviceMotionAvailable,
              !UIAccessibility.isReduceMotionEnabled else { return }
        primed = false
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            self?.feed(SIMD2(Float(motion.gravity.x - motion.userAcceleration.x),
                             Float(motion.gravity.y - motion.userAcceleration.y)))
        }
    }

    func detach(_ vessel: InkstoneView) {
        vessels.remove(vessel)
        if vessels.count == 0 {
            manager.stopDeviceMotionUpdates()
            fake?.invalidate()
            fake = nil
            sway = .zero
        }
    }

    private func feed(_ pull: SIMD2<Float>) {
        if !primed {
            rest = pull
            primed = true
        }
        rest += (pull - rest) * 0.04
        let change = pull - rest
        let size = simd_length(change)
        let live = min(1.2, size - 0.04)
        guard live > 0, !writing, stirringCount == 0, CACurrentMediaTime() > quietUntil else {
            sway = .zero
            return
        }
        sway = change * (live / size)
        for vessel in vessels.allObjects { vessel.shake() }
    }
}

struct InkstoneCanvas: UIViewRepresentable {
    let brush: BrushState
    /// Passed so SwiftUI pokes the view when the ink or brush changes.
    let ink: InkSettings
    let brushKind: BrushKind
    /// The same vessel filled with clear water, for rinsing the brush.
    var water = false
    var epoch = 0

    final class Coordinator {
        var ink: InkSettings
        var brushID: String
        var water: Bool
        var epoch: Int

        init(ink: InkSettings, brushID: String, water: Bool, epoch: Int) {
            self.ink = ink
            self.brushID = brushID
            self.water = water
            self.epoch = epoch
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(ink: ink, brushID: brushKind.id, water: water, epoch: epoch)
    }

    func makeUIView(context: Context) -> InkstoneView { InkstoneView(brush: brush, water: water) }

    func updateUIView(_ view: InkstoneView, context: Context) {
        let c = context.coordinator
        if water, c.epoch != epoch {
            c.epoch = epoch
            view.resetLiquid()
        }
        if c.ink != ink || c.brushID != brushKind.id || c.water != water {
            let goldChanged = c.ink.color.isGold != ink.color.isGold
            c.ink = ink
            c.brushID = brushKind.id
            c.water = water
            if goldChanged { view.invalidateSurfaceSlope() }
            view.requestRedraw()
        }
    }
}

/// The inkstone: dip the brush in the pool (蘸墨), stir it, and draw it over the wall to
/// press out the excess (逼墨).
final class InkstoneView: MTKView, MTKViewDelegate {
    private static let grid = 192
    private static let poolActive = 144
    private static let filmGrid = 640
    private static let stepDT: Float = 1.0 / 60.0
    private static let poolRadius: Float = 0.60
    private static let outerRadius: Float = 0.95
    /// Physical diameter the view represents, for sizing the tuft.
    private static let diameterCM: Float = 15

    private let gpu = InkstoneShared.shared
    private let brush: BrushState
    private let water: Bool
    private var vel: [MTLTexture] = [], prs: [MTLTexture] = [], dye: [MTLTexture] = [], wave: [MTLTexture] = []
    private var surf: [MTLTexture] = []
    private var dvg: MTLTexture?
    private var film: [MTLTexture] = []
    private var baseTex: MTLTexture?
    private var baseKey: (w: Int, h: Int, gold: Bool) = (0, 0, false)

    // Each field runs only until its motion has settled back to rest.
    private var flowUntil: CFTimeInterval = 0
    private var dyeUntil: CFTimeInterval = 0
    private var poolDye: Float = 0
    private var rippleUntil: CFTimeInterval = 0
    private var filmUntil: CFTimeInterval = 0
    private var wallStained = false
    private var needsSurfRebuild = false
    private var needsRedraw = true

    // Fixed-step accumulator & interpolation state for 120Hz ProMotion smoothness.
    private var simAccum: Float = 0
    private var surfInterpolates = false
    private var dyeInterpolates = false

    // Brush over the stone, in uv (0…1, y down).
    private var tipUV = SIMD2<Float>(0.5, 0.5)
    private var velocity = SIMD2<Float>()
    private var direction = SIMD2<Float>(0.5, 0.86)
    private var foreshorten: Float = 0.75
    private var press: Float = 0
    private var height: Float = 1
    private var tuftVisible = false
    private var touching = false {
        didSet { if touching != oldValue { DeskMotion.shared.setStirring(touching) } }
    }
    private var hovering = false
    private var liftTime: CFTimeInterval = 0
    private var activeTouch: UITouch?
    private var lastTouchTime: TimeInterval = 0
    private var filmLevel: Float = 0
    /// Where the tuft was on the wall / in the pool at the last simulation step.
    private var drawnTip: SIMD2<Float>?
    private var prevPoolTip: SIMD2<Float>?
    private var impulse: Float = 0

    private var lastFrame: CFTimeInterval = 0
    /// The body of liquid swinging in the vessel: how far it has gone to one side, and how fast.
    private var slosh = SIMD2<Float>()
    private var sloshSpeed = SIMD2<Float>()
    private let start = CACurrentMediaTime()

    init(brush: BrushState, water: Bool = false) {
        self.brush = brush
        self.water = water
        super.init(frame: .zero, device: gpu.device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        isOpaque = false
        backgroundColor = .clear
        preferredFramesPerSecond = 120
        if let device = gpu.device { buildTextures(device) }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private func buildTextures(_ device: MTLDevice) {
        func texture(_ format: MTLPixelFormat, size: Int = Self.grid) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let v0 = texture(.rg16Float), let v1 = texture(.rg16Float),
              let p0 = texture(.r16Float), let p1 = texture(.r16Float),
              let d0 = texture(.rgba16Float), let d1 = texture(.rgba16Float),
              let w0 = texture(.rg16Float), let w1 = texture(.rg16Float),
              let s0 = texture(.rgba16Float), let s1 = texture(.rgba16Float),
              let div = texture(.r16Float),
              let f0 = texture(.r16Float, size: Self.filmGrid), let f1 = texture(.r16Float, size: Self.filmGrid) else { return }
        vel = [v0, v1]
        prs = [p0, p1]
        dye = [d0, d1]
        wave = [w0, w1]
        surf = [s0, s1]
        dvg = div
        film = [f0, f1]

        clearTextures(vel + prs + dye + wave + surf + film + [div])
    }

    private func clearTextures(_ textures: [MTLTexture]) {
        guard let cb = gpu.queue?.makeCommandBuffer() else { return }
        for tex in textures {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = tex
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            rp.colorAttachments[0].storeAction = .store
            cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
        cb.commit()
    }

    /// Clears stirred ink/ripples when the water bowl is refilled with fresh water.
    func resetLiquid() {
        var targets = vel + prs + dye + wave + surf
        if let dvg { targets.append(dvg) }
        clearTextures(targets)
        flowUntil = 0
        dyeUntil = 0
        poolDye = 0
        rippleUntil = 0
        simAccum = 0
        surfInterpolates = false
        dyeInterpolates = false
        prevPoolTip = nil
        velocity = .zero
        impulse = 0
        slosh = .zero
        sloshSpeed = .zero
        requestRedraw()
    }

    /// Recomputes prefiltered surface slope weights when switching between gold and pigment inks.
    func invalidateSurfaceSlope() {
        needsSurfRebuild = true
    }

    func requestRedraw() {
        needsRedraw = true
        updateFrameRate()
        if isPaused {
            lastFrame = 0
            isPaused = false
        }
    }

    /// 120Hz only under the brush. Ripples settling, or a device swaying in the hand, run at 60:
    /// they would otherwise keep both vessels at full rate for as long as it is held.
    private func updateFrameRate() {
        let rate = touching || hovering ? 120 : 60
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
    }

    func wake() {
        requestRedraw()
    }

    /// The device was jolted: the surface has to be stepped, but nothing else is disturbed.
    fileprivate func shake() {
        rippleUntil = max(rippleUntil, CACurrentMediaTime() + 5)
        requestRedraw()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            DeskMotion.shared.attach(self)
        } else {
            if touching { touching = false }
            DeskMotion.shared.detach(self)
        }
    }

    /// The sway turned from the device's axes into the view's (y down), as it is held now.
    private func swayUV() -> SIMD2<Float> {
        let s = DeskMotion.shared.sway
        if s == .zero { return s }
        switch window?.windowScene?.interfaceOrientation {
        case .portraitUpsideDown: return SIMD2(-s.x, s.y)
        case .landscapeRight: return SIMD2(-s.y, -s.x)
        case .landscapeLeft: return SIMD2(s.y, s.x)
        default: return SIMD2(s.x, -s.y)
        }
    }

    // MARK: Brush tracking

    private func radius(_ uv: SIMD2<Float>) -> Float { simd_length(uv * 2 - 1) }

    private func track(_ touch: UITouch, began: Bool) {
        let p = touch.preciseLocation(in: self)
        let uv = SIMD2(Float(p.x / max(bounds.width, 1)), Float(p.y / max(bounds.height, 1)))
        let isPencil = touch.type == .pencil
        if isPencil {
            let az = touch.azimuthUnitVector(in: self)
            if abs(az.dx) + abs(az.dy) > 0.1, touch.altitudeAngle < .pi / 2 - 0.02 {
                direction = SIMD2(Float(az.dx), Float(az.dy))
            }
            foreshorten = max(0.45, cos(Float(touch.altitudeAngle)))
            let force = touch.maximumPossibleForce > 0 ? Float(touch.force / touch.maximumPossibleForce) : 0
            press += (min(1, force * 1.8) - press) * 0.4
        } else {
            press += (0.55 - press) * 0.3
        }

        let wasInPool = radius(tipUV) < Self.poolRadius
        if began {
            velocity = .zero
            prevPoolTip = radius(uv) < Self.poolRadius ? uv : nil
            if radius(uv) < Self.poolRadius { impulse -= 0.35 + 0.5 * press }
            lastTouchTime = touch.timestamp
        } else {
            let rawDT = touch.timestamp - lastTouchTime
            let delta = uv - tipUV
            // Ignore duplicate-timestamp coalesced touches that would spuriously damp velocity.
            if rawDT > 1e-4 || simd_length_squared(delta) > 1e-9 {
                let dt = Float(max(1.0 / 480.0, rawDT))
                velocity += (delta / dt - velocity) * 0.4
                lastTouchTime = touch.timestamp
            }
            let r = radius(uv)
            if !water, r >= Self.poolRadius, r < Self.outerRadius {
                let distance = simd_length(delta)
                let removed = brush.scrape(distance: distance, press: press)
                let level = 0.1 + 0.3 * brush.load + min(1.1, removed * 45)
                filmLevel = max(filmLevel, level * (0.6 + 0.6 * press))
            } else if r < Self.poolRadius, !wasInPool {
                impulse -= 0.2
                prevPoolTip = uv
            }
        }
        tipUV = uv
        height = 0
        tuftVisible = true
        touching = true
        wake()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first(where: { $0.type == .pencil }) ?? touches.first else { return }
        activeTouch = touch
        track(touch, began: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        for t in event?.coalescedTouches(for: touch) ?? [touch] { track(t, began: false) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        activeTouch = nil
        touching = false
        prevPoolTip = nil
        if radius(tipUV) < Self.poolRadius { impulse += 0.25 }
        height = 0.2
        liftTime = CACurrentMediaTime()
        press = 0
        wake()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard !touching else { return }
        switch g.state {
        case .began, .changed:
            let p = g.location(in: self)
            tipUV = SIMD2(Float(p.x / max(bounds.width, 1)), Float(p.y / max(bounds.height, 1)))
            if #available(iOS 16.1, *) {
                height = max(0.12, Float(g.zOffset))
            } else {
                height = 0.12
            }
            if #available(iOS 16.4, *) {
                let az = g.azimuthUnitVector(in: self)
                if abs(az.dx) + abs(az.dy) > 0.1, g.altitudeAngle < .pi / 2 - 0.02 {
                    direction = SIMD2(Float(az.dx), Float(az.dy))
                    foreshorten = max(0.45, cos(Float(g.altitudeAngle)))
                }
            }
            tuftVisible = true
            hovering = true
        default:
            tuftVisible = false
            hovering = false
        }
        wake()
    }

    // MARK: Simulation & drawing

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { wake() }

    private func ensureBaseTexture(_ cb: MTLCommandBuffer, width: Int, height: Int, isGold: Bool, uniforms: inout InkUniforms) -> MTLTexture? {
        if let baseTex, baseKey == (width, height, isGold) {
            return baseTex
        }
        guard let device = gpu.device, let pso = gpu.baseBakePSO, width > 0, height > 0 else { return nil }
        if baseTex == nil || baseKey.w != width || baseKey.h != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            baseTex = device.makeTexture(descriptor: d)
        }
        guard let tex = baseTex else { return nil }
        baseKey = (width, height, isGold)
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = tex
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
            enc.setRenderPipelineState(pso)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<InkUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        return tex
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let sway = swayUV()
        let swinging = simd_length_squared(slosh) + simd_length_squared(sloshSpeed) * 0.005 > 0.0004
        if swinging || sway != .zero { rippleUntil = max(rippleUntil, now + 5) }
        let liftActive = tuftVisible && !touching && !hovering
        let simActive = now < flowUntil || (poolDye > 0 && now < dyeUntil) || now < rippleUntil || now < filmUntil || swinging || sway != .zero
        if !needsRedraw && !needsSurfRebuild && !touching && !simActive && !liftActive {
            lastFrame = now
            simAccum = 0
            surfInterpolates = false
            dyeInterpolates = false
            isPaused = true
            return
        }
        let dw = Int(drawableSize.width), dh = Int(drawableSize.height)
        guard dw > 0, dh > 0,
              let queue = gpu.queue, let renderPSO = gpu.renderPSO,
              let silkTex = gpu.silkTex, let grainTex = gpu.grainTex,
              let dvg, !vel.isEmpty, !surf.isEmpty,
              let cb = queue.makeCommandBuffer() else { return }

        let wasIdle = lastFrame == 0
        let dt = Float(!wasIdle ? min(0.05, now - lastFrame) : Double(Self.stepDT))
        lastFrame = now

        if tuftVisible, !touching, !hovering, now - liftTime > 1.2 { tuftVisible = false }
        let inPool = touching && radius(tipUV) < Self.poolRadius
        var releasing = false
        if inPool {
            if water {
                releasing = brush.rinse(dt: dt, agitation: min(1, simd_length(velocity) * 1.2))
            } else {
                brush.dip(dt: dt, press: press)
            }
        }

        let kind = brush.kind
        let rootRadius = max(0.012, brush.maxWidthCM * 0.42 / Self.diameterCM)
        let tuftLength = Float(kind.tuftCM) / Self.diameterCM * foreshorten
        let speed = simd_length(velocity)
        let isGold = !water && brush.poolMetal > 0
        let onWall = touching && !inPool && radius(tipUV) < Self.outerRadius

        let injectingDye = inPool && (water ? releasing : speed > 1e-4)
        if inPool && speed > 1e-4 { flowUntil = now + 6 }
        if injectingDye {
            poolDye = 1
            dyeUntil = now + 6
        }
        let steadyWake: Float = inPool ? -0.03 * min(speed, 2) : 0
        if impulse != 0 || steadyWake != 0 { rippleUntil = max(rippleUntil, now + 5) }
        if onWall && filmLevel > 0.001 {
            filmUntil = now + 6
            wallStained = true
        }

        let runFlow = now < flowUntil
        var runDye = poolDye > 0 && (now < dyeUntil || runFlow)
        let runRipple = now < rippleUntil
        let runFilm = now < filmUntil
        let gridActive = runFlow || runDye || runRipple

        var u = InkUniforms()
        u.brush = SIMD4(tipUV.x, tipUV.y, velocity.x, velocity.y)
        u.brushB = SIMD4(inPool ? 1 : 0, press, rootRadius * 1.6 + 0.035, Self.stepDT)
        u.film = SIMD4(0, height, tuftVisible ? 1 : 0, Float(now - start))
        u.tuft = SIMD4(direction.x, direction.y, tuftLength, rootRadius)
        u.prev = SIMD4(tipUV.x, tipUV.y, 0, 1 / Float(Self.filmGrid))
        u.brushInk = SIMD4(kind.handle.vec, 0)
        u.poolInk = water ? SIMD4(brush.waterMurk, 1) : SIMD4(brush.poolPigment, 0)
        u.wash = SIMD4(brush.pigment, releasing ? 1 : 0)
        u.px = SIMD4(Float(dw), Float(dh), 1 / Float(Self.grid), 1 / Float(Self.grid))
        u.metal = SIMD4(isGold ? 1 : 0, 1, 1, wallStained ? 1 : 0)

        guard let base = ensureBaseTexture(cb, width: dw, height: dh, isGold: isGold, uniforms: &u) else { return }

        var clearDye = false
        let poolGroups = MTLSize(width: Self.poolActive / 16, height: Self.poolActive / 16, depth: 1)
        let groupThreads = MTLSize(width: 16, height: 16, depth: 1)

        if gridActive || runFilm || needsSurfRebuild {
            if gridActive || runFilm {
                simAccum = wasIdle ? Self.stepDT : min(simAccum + dt, Self.stepDT * 3)
            }
            let steps = (gridActive || runFilm) ? Int(simAccum / Self.stepDT) : 0
            if steps > 0 { simAccum -= Float(steps) * Self.stepDT }

            if (steps > 0 || needsSurfRebuild), let cs = cb.makeComputeCommandEncoder() {
                cs.setSamplerState(gpu.linearClamp, index: 0)
                cs.setSamplerState(gpu.linearRepeat, index: 1)

                for step in 0..<steps {
                    // Step vessel slosh oscillator at fixed 60Hz rate.
                    let ring: Float = 2 * .pi * 2.2
                    for _ in 0..<2 {
                        let h = Self.stepDT * 0.5
                        sloshSpeed += (sway * 5 * ring * ring - slosh * ring * ring - sloshSpeed * 0.26 * ring) * h
                        slosh += sloshSpeed * h
                    }
                    if !swinging && sway == .zero {
                        slosh = .zero
                        sloshSpeed = .zero
                    }
                    u.sway = SIMD4(sway.x * 0.03, sway.y * 0.03, slosh.x, slosh.y)

                    if step == 0 {
                        u.brushInk.w = impulse + steadyWake
                        impulse = 0
                        if inPool {
                            let p0 = prevPoolTip ?? tipUV
                            u.prevPool = SIMD4(p0.x, p0.y, 1, runDye ? 1 : 0)
                            prevPoolTip = tipUV
                        } else {
                            u.prevPool = SIMD4(tipUV.x, tipUV.y, 0, runDye ? 1 : 0)
                            prevPoolTip = nil
                        }
                        let w0 = onWall ? (drawnTip ?? tipUV) : tipUV
                        u.film.x = onWall ? filmLevel : 0
                        u.prev = SIMD4(w0.x, w0.y, onWall ? 1 : 0, 1 / Float(Self.filmGrid))
                        drawnTip = onWall ? tipUV : nil
                        filmLevel = 0
                    } else {
                        u.brushInk.w = steadyWake
                        u.prevPool = SIMD4(tipUV.x, tipUV.y, inPool ? 1 : 0, runDye ? 1 : 0)
                        u.film.x = 0
                        u.prev = SIMD4(tipUV.x, tipUV.y, 0, 1 / Float(Self.filmGrid))
                    }

                    if runFlow, let advectCS = gpu.advectCS, let divergenceCS = gpu.divergenceCS,
                       let jacobi4CS = gpu.jacobi4CS, let projectDyeCS = gpu.projectDyeCS {
                        cs.setComputePipelineState(advectCS)
                        cs.setTexture(vel[0], index: 0)
                        cs.setTexture(vel[1], index: 1)
                        cs.setTexture(grainTex, index: 2)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                        vel.swapAt(0, 1)

                        cs.setComputePipelineState(divergenceCS)
                        cs.setTexture(vel[0], index: 0)
                        cs.setTexture(dvg, index: 1)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)

                        cs.setComputePipelineState(jacobi4CS)
                        cs.setTexture(dvg, index: 1)
                        for _ in 0..<2 {
                            cs.setTexture(prs[0], index: 0)
                            cs.setTexture(prs[1], index: 2)
                            cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                            prs.swapAt(0, 1)
                        }

                        cs.setComputePipelineState(projectDyeCS)
                        cs.setTexture(vel[0], index: 0)
                        cs.setTexture(prs[0], index: 1)
                        cs.setTexture(dye[0], index: 2)
                        cs.setTexture(grainTex, index: 3)
                        cs.setTexture(vel[1], index: 4)
                        cs.setTexture(dye[1], index: 5)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                        vel.swapAt(0, 1)
                        if runDye { dye.swapAt(0, 1) }
                    } else if runDye, let dyeOnlyCS = gpu.dyeOnlyCS {
                        cs.setComputePipelineState(dyeOnlyCS)
                        cs.setTexture(dye[0], index: 0)
                        cs.setTexture(vel[0], index: 1)
                        cs.setTexture(grainTex, index: 2)
                        cs.setTexture(dye[1], index: 3)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                        dye.swapAt(0, 1)
                    }

                    if runDye, !injectingDye {
                        let decay: Float = isGold ? 0.12 : 0.35
                        poolDye *= max(0, 1 - decay * Self.stepDT)
                        if poolDye < 0.003 {
                            poolDye = 0
                            dyeUntil = 0
                            runDye = false
                            clearDye = true
                        }
                    }

                    if runRipple, let waveCS = gpu.waveCS {
                        cs.setComputePipelineState(waveCS)
                        cs.setTexture(wave[0], index: 0)
                        cs.setTexture(wave[1], index: 1)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                        wave.swapAt(0, 1)
                    }

                    if gridActive, let surfCS = gpu.surfCS {
                        cs.setComputePipelineState(surfCS)
                        cs.setTexture(wave[0], index: 0)
                        cs.setTexture(prs[0], index: 1)
                        cs.setTexture(dye[0], index: 2)
                        cs.setTexture(surf[1], index: 3)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                        surf.swapAt(0, 1)
                        needsSurfRebuild = false
                    }

                    if runFilm, let filmCS = gpu.filmCS {
                        let filmGroups = MTLSize(width: Self.filmGrid / 16, height: Self.filmGrid / 16, depth: 1)
                        cs.setComputePipelineState(filmCS)
                        cs.setTexture(film[0], index: 0)
                        cs.setTexture(film[1], index: 1)
                        cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                        cs.dispatchThreadgroups(filmGroups, threadsPerThreadgroup: groupThreads)
                        film.swapAt(0, 1)
                    }
                }

                if needsSurfRebuild, let surfCS = gpu.surfCS {
                    cs.setComputePipelineState(surfCS)
                    cs.setTexture(wave[0], index: 0)
                    cs.setTexture(prs[0], index: 1)
                    cs.setTexture(dye[0], index: 2)
                    cs.setTexture(surf[1], index: 3)
                    cs.setBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
                    cs.dispatchThreadgroups(poolGroups, threadsPerThreadgroup: groupThreads)
                    surf.swapAt(0, 1)
                    surfInterpolates = false
                    needsSurfRebuild = false
                }

                cs.endEncoding()

                if steps > 0 {
                    surfInterpolates = gridActive
                    dyeInterpolates = runDye && !clearDye
                }
            }
        } else {
            simAccum = 0
            surfInterpolates = false
            dyeInterpolates = false
            if !swinging && sway == .zero {
                slosh = .zero
                sloshSpeed = .zero
            }
        }

        if clearDye {
            for tex in dye {
                let rp = MTLRenderPassDescriptor()
                rp.colorAttachments[0].texture = tex
                rp.colorAttachments[0].loadAction = .clear
                rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                rp.colorAttachments[0].storeAction = .store
                cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
            }
            dyeInterpolates = false
        }

        let alpha = min(1, max(0, simAccum / Self.stepDT))
        u.sway = SIMD4(sway.x * 0.03, sway.y * 0.03, slosh.x, slosh.y)
        u.metal.y = surfInterpolates ? alpha : 1
        u.metal.z = dyeInterpolates ? alpha : 1
        u.metal.w = wallStained ? 1 : 0

        // Acquire the display drawable only after simulation encoding is complete.
        guard let drawable = currentDrawable else {
            needsRedraw = true
            cb.commit()
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: pass) {
            enc.setRenderPipelineState(renderPSO)
            enc.setFragmentTexture(surf[1], index: 0)
            enc.setFragmentTexture(surf[0], index: 1)
            enc.setFragmentTexture(dye[1], index: 2)
            enc.setFragmentTexture(dye[0], index: 3)
            enc.setFragmentTexture(film[0], index: 4)
            enc.setFragmentTexture(silkTex, index: 5)
            enc.setFragmentTexture(grainTex, index: 6)
            enc.setFragmentTexture(base, index: 7)
            enc.setFragmentSamplerState(gpu.linearClamp, index: 0)
            enc.setFragmentSamplerState(gpu.mipClamp, index: 1)
            enc.setFragmentSamplerState(gpu.linearRepeat, index: 2)
            enc.setFragmentBytes(&u, length: MemoryLayout<InkUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        needsRedraw = false
        cb.present(drawable)
        Perf.track(water ? "water" : "inkstone", cb)
        cb.commit()

        // Smooth dt-aware decay when the hand pauses without causing 60Hz/120Hz touch sawtoothing.
        if !touching || now - lastTouchTime > 0.022 {
            velocity *= pow(0.82, dt * 60)
            if simd_length(velocity) < 1e-5 { velocity = .zero }
        }

        updateFrameRate()
        let keepAwake = touching || (tuftVisible && !hovering)
            || now < flowUntil || (poolDye > 0 && now < dyeUntil) || now < rippleUntil || now < filmUntil
            || swinging || sway != .zero
        if !keepAwake { isPaused = true }
    }
}

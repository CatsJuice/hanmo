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
            // The liquid runs towards whichever side is tipped down, and is left behind when
            // the device is jerked away from under it.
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
        // What the liquid has had time to level against.
        rest += (pull - rest) * 0.04
        let change = pull - rest
        let size = simd_length(change)
        let live = min(1.2, size - 0.04)
        guard live > 0, !writing, CACurrentMediaTime() > quietUntil else {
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
            c.ink = ink
            c.brushID = brushKind.id
            c.water = water
            view.requestRedraw()
        }
    }
}

/// The inkstone: dip the brush in the pool (蘸墨), stir it, and draw it over the wall to
/// press out the excess (逼墨).
final class InkstoneView: MTKView, MTKViewDelegate {
    private static let grid = 192
    private static let filmGrid = 640
    private static let poolRadius: Float = 0.60
    private static let outerRadius: Float = 0.95
    /// Physical diameter the view represents, for sizing the tuft.
    private static let diameterCM: Float = 15

    private let brush: BrushState
    private let water: Bool
    private var queue: MTLCommandQueue?
    private var sampler: MTLSamplerState?
    private var advectPSO: MTLRenderPipelineState?
    private var divergencePSO: MTLRenderPipelineState?
    private var jacobiPSO: MTLRenderPipelineState?
    private var projectPSO: MTLRenderPipelineState?
    private var dyePSO: MTLRenderPipelineState?
    private var filmPSO: MTLRenderPipelineState?
    private var wavePSO: MTLRenderPipelineState?
    private var renderPSO: MTLRenderPipelineState?
    private var vel: [MTLTexture] = [], prs: [MTLTexture] = [], dye: [MTLTexture] = [], wave: [MTLTexture] = []
    private var dvg: MTLTexture?
    private var film: [MTLTexture] = []
    // Each field runs only until its motion has settled back to rest.
    private var flowUntil: CFTimeInterval = 0
    private var dyeUntil: CFTimeInterval = 0
    private var poolDye: Float = 0
    private var rippleUntil: CFTimeInterval = 0
    private var filmUntil: CFTimeInterval = 0
    private var needsRedraw = true

    // Brush over the stone, in uv (0…1, y down).
    private var tipUV = SIMD2<Float>(0.5, 0.5)
    private var velocity = SIMD2<Float>()
    private var direction = SIMD2<Float>(0.5, 0.86)
    private var foreshorten: Float = 0.75
    private var press: Float = 0
    private var height: Float = 1
    private var tuftVisible = false
    private var touching = false
    private var hovering = false
    private var liftTime: CFTimeInterval = 0
    private var activeTouch: UITouch?
    private var lastTouchTime: TimeInterval = 0
    private var filmLevel: Float = 0
    /// Where the tuft was on the stone at the last drawn frame.
    private var drawnTip: SIMD2<Float>?
    private var impulse: Float = 0

    private var lastFrame: CFTimeInterval = 0
    /// The body of liquid swinging in the vessel: how far it has gone to one side, and how fast.
    /// It rings at the rate a dish this size does, so shaking in time with it builds it up.
    private var slosh = SIMD2<Float>()
    private var sloshSpeed = SIMD2<Float>()
    private let start = CACurrentMediaTime()

    init(brush: BrushState, water: Bool = false) {
        self.brush = brush
        self.water = water
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        isOpaque = false
        backgroundColor = .clear
        preferredFramesPerSecond = 60
        if let device { build(device) }
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private func build(_ device: MTLDevice) {
        guard let library = device.makeDefaultLibrary() else { return }
        queue = device.makeCommandQueue()

        func pipeline(_ fragment: String, _ format: MTLPixelFormat, blend: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fs_vert")
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            do {
                return try device.makeRenderPipelineState(descriptor: d)
            } catch {
                print("Pipeline \(fragment) failed: \(error)")
                return nil
            }
        }
        advectPSO = pipeline("ink_advect", .rg16Float)
        divergencePSO = pipeline("ink_divergence", .r16Float)
        jacobiPSO = pipeline("ink_jacobi", .r16Float)
        projectPSO = pipeline("ink_project", .rg16Float)
        dyePSO = pipeline("ink_dye", .rgba16Float)
        filmPSO = pipeline("ink_film", .r16Float)
        wavePSO = pipeline("ink_wave", .rg16Float)
        renderPSO = pipeline("ink_render", .bgra8Unorm)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        sampler = device.makeSamplerState(descriptor: sd)

        func texture(_ format: MTLPixelFormat, size: Int = Self.grid) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let v0 = texture(.rg16Float), let v1 = texture(.rg16Float),
              let p0 = texture(.r16Float), let p1 = texture(.r16Float),
              let d0 = texture(.rgba16Float), let d1 = texture(.rgba16Float),
              let w0 = texture(.rg16Float), let w1 = texture(.rg16Float),
              let div = texture(.r16Float),
              let f0 = texture(.r16Float, size: Self.filmGrid), let f1 = texture(.r16Float, size: Self.filmGrid) else { return }
        vel = [v0, v1]
        prs = [p0, p1]
        dye = [d0, d1]
        wave = [w0, w1]
        dvg = div
        film = [f0, f1]

        clearTextures(vel + prs + dye + wave + film + [div])
    }

    private func clearTextures(_ textures: [MTLTexture]) {
        guard let cb = queue?.makeCommandBuffer() else { return }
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
        var targets = vel + prs + dye + wave
        if let dvg { targets.append(dvg) }
        clearTextures(targets)
        flowUntil = 0
        dyeUntil = 0
        poolDye = 0
        rippleUntil = 0
        velocity = .zero
        impulse = 0
        slosh = .zero
        sloshSpeed = .zero
        requestRedraw()
    }

    func requestRedraw() {
        needsRedraw = true
        if isPaused {
            lastFrame = 0
            isPaused = false
        }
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
        if window != nil { DeskMotion.shared.attach(self) } else { DeskMotion.shared.detach(self) }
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
            if radius(uv) < Self.poolRadius { impulse -= 0.35 + 0.5 * press }
        } else {
            let dt = Float(max(1.0 / 480.0, touch.timestamp - lastTouchTime))
            let delta = uv - tipUV
            velocity += (delta / dt - velocity) * 0.4
            let r = radius(uv)
            if !water, r >= Self.poolRadius, r < Self.outerRadius {
                // 逼墨: drawing the tuft over the wall presses ink out of it; the ink is left on the
                // porcelain and runs back into the pool.
                let distance = simd_length(delta)
                let removed = brush.scrape(distance: distance, press: press)
                // A brush at a good writing load only wets the glaze; a brimming one leaves a sheet.
                let level = 0.1 + 0.3 * brush.load + min(1.1, removed * 45)
                filmLevel = max(filmLevel, level * (0.6 + 0.6 * press))
            } else if r < Self.poolRadius, !wasInPool {
                impulse -= 0.2
            }
        }
        lastTouchTime = touch.timestamp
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
        if radius(tipUV) < Self.poolRadius { impulse += 0.25 }
        // The tuft lifts away unless hover events keep tracking it.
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
            // A pencil's height above the glass and its lean are reported from iOS 16.1 and
            // 16.4 on; before that only a pointer hovers, flat on the stone.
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

    private func run(_ cb: MTLCommandBuffer, _ pso: MTLRenderPipelineState?, target: MTLTexture,
                     textures: [MTLTexture], uniforms: inout InkUniforms) {
        guard let pso else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        encode(enc, pso, textures, &uniforms)
    }

    private func encode(_ enc: MTLRenderCommandEncoder, _ pso: MTLRenderPipelineState, _ textures: [MTLTexture], _ uniforms: inout InkUniforms) {
        enc.setRenderPipelineState(pso)
        for (i, tex) in textures.enumerated() { enc.setFragmentTexture(tex, index: i) }
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<InkUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let sway = swayUV()
        let swinging = simd_length_squared(slosh) + simd_length_squared(sloshSpeed) * 0.005 > 0.0004
        if swinging || sway != .zero { rippleUntil = max(rippleUntil, now + 5) }
        let liftActive = tuftVisible && !touching && !hovering
        let simActive = now < flowUntil || (poolDye > 0 && now < dyeUntil) || now < rippleUntil || now < filmUntil || swinging || sway != .zero
        if !needsRedraw && !touching && !simActive && !liftActive {
            lastFrame = now
            isPaused = true
            return
        }
        guard let queue, let renderPSO, let dvg, !vel.isEmpty,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = queue.makeCommandBuffer() else { return }
        let dt = Float(lastFrame > 0 ? min(0.05, now - lastFrame) : 1.0 / 60.0)
        lastFrame = now

        // Once lifted, the brush leaves the picture unless the Pencil keeps hovering.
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

        var u = InkUniforms()
        u.brush = SIMD4(tipUV.x, tipUV.y, velocity.x, velocity.y)
        u.brushB = SIMD4(inPool ? 1 : 0, press, rootRadius * 1.6 + 0.035, dt)
        let onWall = touching && !inPool && radius(tipUV) < Self.outerRadius
        let from = onWall ? (drawnTip ?? tipUV) : tipUV
        u.film = SIMD4(onWall ? filmLevel : 0, height, tuftVisible ? 1 : 0, Float(now - start))
        u.prev = SIMD4(from.x, from.y, onWall ? 1 : 0, 1 / Float(Self.filmGrid))
        drawnTip = onWall ? tipUV : nil
        u.tuft = SIMD4(direction.x, direction.y, tuftLength, rootRadius)
        u.brushInk = SIMD4(kind.handle.vec, impulse - (inPool ? 0.03 * min(speed, 2) : 0))
        u.poolInk = water ? SIMD4(brush.waterMurk, 1) : SIMD4(brush.poolPigment, 0)
        u.wash = SIMD4(brush.pigment, releasing ? 1 : 0)
        u.metal.x = !water && brush.poolMetal > 0 ? 1 : 0
        u.px = SIMD4(Float(drawableSize.width), Float(drawableSize.height), 1 / Float(Self.grid), 1 / Float(Self.grid))
        // How hard a pull of 1 g tilts the surface, per step.
        let ring: Float = 2 * .pi * 2.2
        for _ in 0..<2 {
            let h = dt / 2
            sloshSpeed += (sway * 5 * ring * ring - slosh * ring * ring - sloshSpeed * 0.26 * ring) * h
            slosh += sloshSpeed * h
        }
        if !swinging && sway == .zero {
            slosh = .zero
            sloshSpeed = .zero
        }
        u.sway = SIMD4(sway.x * 0.03, sway.y * 0.03, slosh.x, slosh.y)

        let injectingDye = inPool && (water ? releasing : speed > 1e-4)
        if inPool && speed > 1e-4 { flowUntil = now + 6 }
        if injectingDye {
            poolDye = 1
            dyeUntil = now + 6
        }
        if u.brushInk.w != 0 { rippleUntil = max(rippleUntil, now + 5) }
        if onWall && u.film.x > 0.001 { filmUntil = now + 6 }

        filmLevel = 0
        impulse = 0

        let runFlow = now < flowUntil
        if runFlow {
            run(cb, advectPSO, target: vel[1], textures: [vel[0]], uniforms: &u)
            vel.swapAt(0, 1)
            run(cb, divergencePSO, target: dvg, textures: [vel[0]], uniforms: &u)
            for _ in 0..<14 {
                run(cb, jacobiPSO, target: prs[1], textures: [prs[0], dvg], uniforms: &u)
                prs.swapAt(0, 1)
            }
            run(cb, projectPSO, target: vel[1], textures: [vel[0], prs[0]], uniforms: &u)
            vel.swapAt(0, 1)
        }
        if poolDye > 0 && (now < dyeUntil || runFlow) {
            run(cb, dyePSO, target: dye[1], textures: [dye[0], vel[0]], uniforms: &u)
            dye.swapAt(0, 1)
            if !injectingDye {
                let decay: Float = u.metal.x > 0.5 ? 0.12 : 0.35
                poolDye *= max(0, 1 - decay * dt)
                if poolDye < 0.003 {
                    for tex in dye {
                        let rp = MTLRenderPassDescriptor()
                        rp.colorAttachments[0].texture = tex
                        rp.colorAttachments[0].loadAction = .clear
                        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                        rp.colorAttachments[0].storeAction = .store
                        cb.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
                    }
                    poolDye = 0
                    dyeUntil = 0
                }
            }
        }
        if now < rippleUntil {
            // The surface is stepped per sixtieth of a second, so ripples travel as fast at
            // the settling frame rate as they do under the brush.
            for step in 0..<(dt > 1.0 / 45.0 ? 2 : 1) {
                if step > 0 { u.brushInk.w = 0 }
                run(cb, wavePSO, target: wave[1], textures: [wave[0]], uniforms: &u)
                wave.swapAt(0, 1)
            }
        }
        if now < filmUntil {
            run(cb, filmPSO, target: film[1], textures: [film[0]], uniforms: &u)
            film.swapAt(0, 1)
        }

        if let enc = cb.makeRenderCommandEncoder(descriptor: pass) {
            encode(enc, renderPSO, [dye[0], wave[0], prs[0], film[0]], &u)
        }
        needsRedraw = false
        cb.present(drawable)
        Perf.track(water ? "water" : "inkstone", cb)
        cb.commit()

        // A resting brush stops dragging the ink.
        velocity *= 0.82
        if simd_length(velocity) < 1e-5 { velocity = .zero }
        // Settling ripples can run at half rate.
        let rate = touching || hovering ? 60 : 30
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
        let keepAwake = touching || (tuftVisible && !hovering)
            || now < flowUntil || (poolDye > 0 && now < dyeUntil) || now < rippleUntil || now < filmUntil
            || swinging || sway != .zero
        if !keepAwake { isPaused = true }
    }
}

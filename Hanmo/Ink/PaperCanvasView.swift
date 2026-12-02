import MetalKit
import SwiftUI
import simd

/// Bridge between SwiftUI and the canvas view.
@MainActor
final class CanvasController: ObservableObject {
    fileprivate(set) weak var view: PaperCanvasView?
    @Published var canUndo = false
    @Published var isZoomed = false
    var onStrokeEnd: (() -> Void)?

    func undo() { view?.undo() }
    func clear() { view?.clearSheet() }
    func resetZoom() { view?.resetZoom(animated: true) }
    func setPaper(_ paper: PaperKind) { view?.setPaper(paper) }
    func setGuide(_ guide: GuideConfig) { view?.setGuide(guide) }
    func setEvaporation(_ value: Float) { view?.renderer?.evaporation = value }
    func layOut(widthCM: Double, heightCM: Double, ink: Data?) { view?.layOut(widthCM: widthCM, heightCM: heightCM, ink: ink) }

    /// Settled ink layer plus a thumbnail, for saving.
    func export() -> (ink: Data, width: Int, height: Int, thumbnail: UIImage?)? {
        guard let renderer = view?.renderer, let ink = renderer.inkData() else { return nil }
        return (ink, renderer.width, renderer.height, renderer.image(maxSide: 900))
    }
}

struct PaperCanvas: UIViewRepresentable {
    let controller: CanvasController
    let brush: BrushState

    func makeUIView(context: Context) -> PaperCanvasView {
        let view = PaperCanvasView(brush: brush)
        view.controller = controller
        controller.view = view
        return view
    }

    func updateUIView(_ view: PaperCanvasView, context: Context) {}
}

final class PaperCanvasView: MTKView, MTKViewDelegate {
    private(set) var renderer: PaperRenderer?
    private let engine: StrokeEngine
    weak var controller: CanvasController?

    private var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var drawingTouch: UITouch?
    private var pencilSeen = false
    private var strokeHasSnapshot = false
    private var demo: DemoPlayer?
    private var lastFrame: CFTimeInterval = 0
    private var lastActivity: CFTimeInterval = 0
    private var lastPinchPoint: CGPoint = .zero

    init(brush: BrushState) {
        engine = StrokeEngine(brush: brush)
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        if let device { renderer = PaperRenderer(device: device) }
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        isOpaque = false
        backgroundColor = .clear
        framebufferOnly = true
        preferredFramesPerSecond = 120
        isMultipleTouchEnabled = true

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(pinch)

        let reset = UITapGestureRecognizer(target: self, action: #selector(handleReset))
        reset.numberOfTouchesRequired = 2
        reset.numberOfTapsRequired = 2
        reset.allowedTouchTypes = pinch.allowedTouchTypes
        addGestureRecognizer(reset)

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    // MARK: Sheet configuration

    func layOut(widthCM: Double, heightCM: Double, ink: Data?) {
        guard let renderer else { return }
        let size = simulationSize(widthCM: widthCM, heightCM: heightCM)
        renderer.resize(width: size.width, height: size.height)
        if let ink { renderer.loadInk(ink) }
        engine.pxPerCM = Float(size.pxPerCM)
        zoom = 1
        pan = .zero
        syncController()
        wake()
    }

    func setPaper(_ paper: PaperKind) {
        guard let renderer, renderer.paper != paper else { return }
        renderer.paper = paper
        engine.paper = paper
        renderer.regeneratePaper()
        wake()
    }

    func setGuide(_ guide: GuideConfig) {
        renderer?.guide = guide
        wake()
    }

    func undo() {
        renderer?.undo(now: CACurrentMediaTime())
        syncController()
        wake()
    }

    func clearSheet() {
        renderer?.beginUndoStep(wholeSheet: true)
        renderer?.clear()
        syncController()
        wake()
    }

    private func syncController() {
        controller?.canUndo = renderer?.canUndo ?? false
        controller?.isZoomed = abs(zoom - 1) > 0.01 || pan != .zero
    }

    /// Writes the reference strokes on a fresh sheet.
    func runDemo() {
        guard let renderer, renderer.width > 0 else { return }
        renderer.clear()
        demo = DemoPlayer(strokes: DemoStroke.suite, renderer: renderer, sheetSize: SIMD2(Float(renderer.width), Float(renderer.height)))
        wake()
    }

    // MARK: View transform

    /// Sheet rectangle in view points.
    private var sheetRect: CGRect {
        guard let renderer, renderer.width > 0 else { return .zero }
        let pad: CGFloat = 16
        let pw = CGFloat(renderer.width), ph = CGFloat(renderer.height)
        let fit = min((bounds.width - 2 * pad) / pw, (bounds.height - 2 * pad) / ph)
        let size = CGSize(width: pw * fit * zoom, height: ph * fit * zoom)
        return CGRect(x: bounds.midX - size.width / 2 + pan.x, y: bounds.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    private func sheetPoint(_ p: CGPoint) -> SIMD2<Float> {
        guard let renderer else { return .zero }
        let r = sheetRect
        return SIMD2(Float((p.x - r.minX) / r.width) * Float(renderer.width),
                     Float((p.y - r.minY) / r.height) * Float(renderer.height))
    }

    private func clampPan() {
        let r = sheetRect
        let keep: CGFloat = 80
        let dx = max(keep - r.maxX, min(0, bounds.width - keep - r.minX))
        let dy = max(keep - r.maxY, min(0, bounds.height - keep - r.minY))
        pan.x += dx
        pan.y += dy
        if zoom <= 1.001 { pan = .zero }
    }

    func resetZoom(animated: Bool) {
        zoom = 1
        pan = .zero
        syncController()
        wake()
    }

    @objc private func handleReset() { resetZoom(animated: true) }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        let point = g.location(in: self)
        switch g.state {
        case .began:
            lastPinchPoint = point
        case .changed:
            let before = sheetRect
            let anchor = CGPoint(x: (point.x - before.minX) / before.width, y: (point.y - before.minY) / before.height)
            zoom = min(6, max(1, zoom * g.scale))
            g.scale = 1
            pan.x += point.x - lastPinchPoint.x
            pan.y += point.y - lastPinchPoint.y
            let after = sheetRect
            // Keep the sheet point under the fingers where it was.
            pan.x += point.x - (after.minX + anchor.x * after.width)
            pan.y += point.y - (after.minY + anchor.y * after.height)
            lastPinchPoint = point
            clampPan()
            wake()
        default:
            clampPan()
            syncController()
            wake()
        }
    }

    // MARK: Hover

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard let renderer, renderer.width > 0 else { return }
        switch g.state {
        case .began, .changed:
            let p = sheetPoint(g.location(in: self))
            renderer.hover = SIMD4(p.x / Float(renderer.width), p.y / Float(renderer.height), Float(g.zOffset), drawingTouch == nil ? 1 : 0)
        default:
            renderer.hover = .zero
        }
        wake()
    }

    // MARK: Touches

    private func sample(_ touch: UITouch) -> BrushSample {
        let isPencil = touch.type == .pencil
        let p = sheetPoint(touch.preciseLocation(in: self))
        let az = touch.azimuthUnitVector(in: self)
        let force = touch.maximumPossibleForce > 0 ? Float(touch.force / touch.maximumPossibleForce) : 0
        return BrushSample(position: p, force: force, altitude: Float(touch.altitudeAngle),
                           azimuth: isPencil ? SIMD2(Float(az.dx), Float(az.dy)) : .zero,
                           time: touch.timestamp, isPencil: isPencil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard drawingTouch == nil, let renderer, renderer.width > 0 else { return }
        guard let touch = touches.first(where: { $0.type == .pencil }) ?? (pencilSeen ? nil : touches.first) else { return }
        if touch.type == .pencil { pencilSeen = true }
        // Fingers only write when they are alone on the sheet; two fingers zoom.
        if touch.type != .pencil, (event?.allTouches?.count ?? 1) > 1 { return }
        drawingTouch = touch
        renderer.hover.w = 0
        // A dry brush leaves no mark, so there is nothing to undo.
        strokeHasSnapshot = engine.brush.load > 0.003
        if strokeHasSnapshot { renderer.beginUndoStep() }
        renderer.beginStroke()
        engine.begin(sample(touch))
        wake()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
            engine.move(sample(t))
        }
        wake()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        engine.move(sample(touch))
        engine.end()
        drawingTouch = nil
        syncController()
        if strokeHasSnapshot { controller?.onStrokeEnd?() }
        wake()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        // A second finger arrived (pinch) or the palm was rejected: take the stroke back.
        engine.cancel()
        drawingTouch = nil
        if strokeHasSnapshot { renderer?.abandonStep(now: CACurrentMediaTime()) }
        syncController()
        wake()
    }

    // MARK: Rendering

    private func wake() {
        lastActivity = CACurrentMediaTime()
        if isPaused {
            lastFrame = 0
            isPaused = false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        wake()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        wake()
    }

    func draw(in view: MTKView) {
        guard let renderer, renderer.width > 0,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = renderer.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = lastFrame > 0 ? min(0.1, now - lastFrame) : 1.0 / 60.0
        lastFrame = now

        let uptime = ProcessInfo.processInfo.systemUptime
        if let demo {
            demo.advance(engine: engine, now: uptime)
            lastActivity = now
            if demo.isFinished { self.demo = nil }
        }
        if engine.isActive { engine.tick(dt: Float(dt), now: uptime) }
        let pending = engine.takeStamps()
        renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: now)
        renderer.encodeSimulation(into: cb, dt: dt, now: now)

        let scale = drawableSize.width / max(bounds.width, 1)
        let r = sheetRect
        renderer.encodeComposite(into: cb, pass: pass,
                                 rect: SIMD4(Float(r.minX * scale), Float(r.minY * scale), Float(r.width * scale), Float(r.height * scale)),
                                 shadow: true)
        cb.present(drawable)
        cb.commit()

        // Stop the display link once the ink has dried and nothing is moving.
        if engine.isActive || renderer.isWet { lastActivity = now }
        if now - lastActivity > 0.4 { isPaused = true }
    }
}

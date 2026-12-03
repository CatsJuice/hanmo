import MetalKit
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import simd

/// Bridge between SwiftUI and the canvas view.
@MainActor
final class CanvasController: ObservableObject {
    fileprivate(set) weak var view: PaperCanvasView?
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var isZoomed = false
    /// The writing on the sheet can be played back from a blank sheet.
    @Published var canReplay = false
    /// Playback: seconds played and in all, and whether it is running.
    @Published var playhead: Double = 0
    @Published var playLength: Double = 0
    @Published var isPlaying = false
    var onStrokeEnd: (() -> Void)?

    func undo() { view?.undo() }
    func redo() { view?.redo() }
    func clear() { view?.clearSheet() }
    func resetZoom() { view?.resetZoom(animated: true) }
    /// Draws the whole sheet again, e.g. after it was hidden.
    func redraw() { view?.redraw() }
    func setPaper(_ paper: PaperKind) { view?.setPaper(paper) }
    func setGuide(_ guide: GuideConfig) { view?.setGuide(guide) }
    func setEvaporation(_ value: Float) { view?.renderer?.evaporation = value }
    /// nil puts the brush back in the hand.
    func setRubber(_ rubber: Rubber?) { view?.setRubber(rubber) }
    /// `recording` is how the ink being loaded was written, if it was recorded.
    func layOut(widthCM: Double, heightCM: Double, ink: Data?, fine: Data? = nil, recording: InkRecording? = nil) {
        view?.layOut(widthCM: widthCM, heightCM: heightCM, ink: ink, fine: fine, recording: recording)
    }

    /// Settled ink layers, how they were written, and a thumbnail, for saving.
    func export() -> (ink: Data, fine: Data?, recording: InkRecording?, width: Int, height: Int, thumbnail: UIImage?)? {
        guard let view, let renderer = view.renderer, let ink = renderer.inkData() else { return nil }
        let fine = renderer.fineData()
        view.syncHistory()
        return (ink, fine, view.recorder.recording, renderer.width, renderer.height, renderer.image(maxSide: 900))
    }

    /// Where the sheet lies on screen, in window coordinates.
    var sheetFrame: CGRect? {
        guard let view, view.window != nil else { return nil }
        let r = view.sheetRect
        return r.isEmpty ? nil : view.convert(r, to: nil)
    }

    /// How what is on the sheet now was written.
    var recording: InkRecording? { view?.recorder.recording }

    // MARK: Playback

    /// Turns the canvas into a player: the pen no longer writes, fingers still zoom.
    func play(_ recording: InkRecording) { view?.play(recording) }
    func pause() { view?.setPaused(true) }
    func resume() {
        if let view, playLength > 0, playhead >= playLength {
            view.restart()
        } else {
            view?.setPaused(false)
        }
    }
    func restart() { view?.restart() }
    func setSpeed(_ speed: Double) { view?.playbackSpeed = speed }

    /// The sheet as a picture, by default at the full resolution it was written in.
    /// `paper: false` gives the ink alone on a transparent ground.
    func picture(guides: Bool, paper: Bool = true, maxSide: Int = 6000) -> UIImage? {
        view?.renderer?.image(maxSide: maxSide, guides: guides, bare: !paper)
    }
}

/// What the pen rubs out with: a round rubber of a given size on the paper, or whole guide cells.
enum Rubber: Equatable {
    case free(diameterCM: Double)
    case cell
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
    /// Keeps step with the undo history, so the writing can be played back.
    let recorder = InkRecorder()
    private var strokeTag = 0
    /// Set while the canvas plays a recording instead of taking the pen.
    private var player: InkPlayer?
    private var playbackPaused = false
    var playbackSpeed: Double = 1
    private var lastPlayheadSync: CFTimeInterval = 0

    private var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var drawingTouch: UITouch?
    private var pencilSeen = false
    private var strokeHasSnapshot = false
    private var demo: DemoPlayer?
    private var lastFrame: CFTimeInterval = 0
    private var lastActivity: CFTimeInterval = 0
    /// Last time a finger, the pen or a gesture asked for a redraw.
    private var lastInput: CFTimeInterval = 0
    private var lastPinchPoint: CGPoint = .zero
    /// The finished picture, kept between frames so that only what changed is drawn again.
    private var cache: MTLTexture?
    private var needsFull = true
    private var drawnHover = SIMD4<Float>(repeating: 0)
    private var frameCount = 0
    private var rubber: Rubber?
    /// Where the rubber last was, in sheet pixels, and the last cell it emptied.
    private var rubbedAt: SIMD2<Float>?
    private var rubbedCell: PaperRenderer.Box?
    /// Areas rubbed out since the last frame.
    private var rubbedBoxes: [PaperRenderer.Box] = []
    /// Outline of the rubber under the pen.
    private let cursor = CAShapeLayer()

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
        // The cached picture is copied straight into the drawable.
        framebufferOnly = false
        preferredFramesPerSecond = 120
        isMultipleTouchEnabled = true

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = self
        addGestureRecognizer(pinch)

        // Two fingers also slide the sheet about, with or without pinching.
        let slide = UIPanGestureRecognizer(target: self, action: #selector(handleSlide(_:)))
        slide.minimumNumberOfTouches = 2
        slide.maximumNumberOfTouches = 2
        slide.allowedTouchTypes = pinch.allowedTouchTypes
        slide.delegate = self
        addGestureRecognizer(slide)

        // Two fingers tapped together take the last stroke back; three bring it back.
        // The system tap is too forgiving: a short pinch passes for one.
        for (fingers, action) in [(2, #selector(handleUndoTap)), (3, #selector(handleRedoTap))] {
            let tap = FingerTapRecognizer(fingers: fingers, target: self, action: action)
            tap.allowedTouchTypes = pinch.allowedTouchTypes
            tap.delegate = self
            addGestureRecognizer(tap)
        }

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))

        let overlay = UIView()
        overlay.isUserInteractionEnabled = false
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(overlay)
        cursor.fillColor = UIColor.white.withAlphaComponent(0.22).cgColor
        cursor.strokeColor = UIColor.black.withAlphaComponent(0.5).cgColor
        cursor.lineWidth = 1.5
        cursor.isHidden = true
        overlay.layer.addSublayer(cursor)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    // MARK: Sheet configuration

    func layOut(widthCM: Double, heightCM: Double, ink: Data?, fine: Data? = nil, recording: InkRecording? = nil) {
        guard let renderer else { return }
        let size = simulationSize(widthCM: widthCM, heightCM: heightCM)
        // An iPad shows 132 points to the inch: at life size a centimetre is this many pixels.
        let screenPxPerCM = 132.0 * Double(UIScreen.main.nativeScale) / 2.54
        renderer.resize(width: size.width, height: size.height, detail: Float(screenPxPerCM / size.pxPerCM))
        if let ink { renderer.loadInk(ink) }
        if let fine { renderer.loadFine(fine) }
        recorder.reset(width: size.width, height: size.height, continuing: recording, blank: ink == nil)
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
        if let tag = renderer?.undo(now: CACurrentMediaTime()) { recorder.undid(tag) }
        syncController()
        wake()
    }

    func redo() {
        if let tag = renderer?.redo(now: CACurrentMediaTime()) { recorder.redid(tag) }
        syncController()
        wake()
    }

    func syncHistory() { syncController() }

    func redraw() { wake() }

    func clearSheet() {
        guard player == nil else { return }
        renderer?.beginUndoStep(wholeSheet: true, tag: recorder.clear())
        renderer?.clear()
        syncController()
        wake()
    }

    func setRubber(_ rubber: Rubber?) {
        guard self.rubber != rubber else { return }
        self.rubber = rubber
        cursor.isHidden = true
        renderer?.hover = .zero
        wake(full: false)
    }

    // MARK: Rubbing out

    /// Shows the rubber's outline at a view point, or hides it with nil.
    private func showCursor(at point: CGPoint?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let point, let rubber, let renderer, renderer.width > 0 else {
            cursor.isHidden = true
            return
        }
        let r = sheetRect
        let k = r.width / CGFloat(renderer.width)
        switch rubber {
        case .free(let diameter):
            let radius = CGFloat(diameter) / 2 * CGFloat(engine.pxPerCM) * k
            cursor.path = CGPath(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2), transform: nil)
            cursor.isHidden = false
        case .cell:
            guard let cell = renderer.guideCell(at: sheetPoint(point)) else {
                cursor.isHidden = true
                return
            }
            cursor.path = CGPath(rect: CGRect(x: r.minX + CGFloat(cell.x0) * k, y: r.minY + CGFloat(cell.y0) * k,
                                              width: CGFloat(cell.x1 - cell.x0) * k, height: CGFloat(cell.y1 - cell.y0) * k), transform: nil)
            cursor.isHidden = false
        }
    }

    private func rub(_ touch: UITouch) {
        guard let rubber, let renderer else { return }
        let p = sheetPoint(touch.preciseLocation(in: self))
        switch rubber {
        case .free(let diameter):
            let radius = Float(diameter) / 2 * engine.pxPerCM
            if let box = renderer.erase(from: rubbedAt ?? p, to: p, radius: radius) { rubbedBoxes.append(box) }
            recorder.erased(at: p, time: touch.timestamp)
            rubbedAt = p
        case .cell:
            guard let cell = renderer.guideCell(at: p) else { return }
            if let last = rubbedCell, last == cell { return }
            rubbedCell = cell
            if let box = renderer.erase(box: cell) { rubbedBoxes.append(box) }
            recorder.erased(cell: cell, time: touch.timestamp)
        }
    }

    private func syncController() {
        controller?.canUndo = renderer?.canUndo ?? false
        controller?.canRedo = renderer?.canRedo ?? false
        controller?.isZoomed = abs(zoom - 1) > 0.01 || pan != .zero
        controller?.canReplay = player == nil && recorder.isReplayable
    }

    // MARK: Playback

    func play(_ recording: InkRecording) {
        guard let renderer, renderer.width > 0 else { return }
        renderer.clear()
        player = InkPlayer(recording: recording)
        playbackPaused = false
        controller?.playLength = player?.duration ?? 0
        syncPlayhead()
        wake()
    }

    func restart() {
        guard let recording = player?.recording else { return }
        engine.cancel()
        play(recording)
    }

    func setPaused(_ paused: Bool) {
        playbackPaused = paused
        syncPlayhead()
        if !paused { wake() }
    }

    private func syncPlayhead() {
        guard let player else { return }
        let playing = !playbackPaused && player.clock < player.duration
        if controller?.isPlaying != playing { controller?.isPlaying = playing }
        controller?.playhead = player.clock
    }

    /// Writes the reference strokes on a fresh sheet.
    func runDemo() {
        guard let renderer, renderer.width > 0 else { return }
        renderer.clear()
        demo = DemoPlayer(strokes: ProcessInfo.processInfo.arguments.contains("-demoDry") ? DemoStroke.drySuite : DemoStroke.suite, renderer: renderer, sheetSize: SIMD2(Float(renderer.width), Float(renderer.height)))
        wake()
    }

    // MARK: View transform

    /// Sheet rectangle in view points.
    var sheetRect: CGRect {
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

    @objc private func handleUndoTap() {
        guard player == nil, renderer?.canUndo == true else { return }
        undo()
        controller?.onStrokeEnd?()
    }

    @objc private func handleRedoTap() {
        guard player == nil, renderer?.canRedo == true else { return }
        redo()
        controller?.onStrokeEnd?()
    }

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

    @objc private func handleSlide(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .changed:
            let d = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            pan.x += d.x
            pan.y += d.y
            clampPan()
            wake()
        case .ended, .cancelled:
            clampPan()
            syncController()
            wake()
        default:
            break
        }
    }

    // MARK: Hover

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard let renderer, renderer.width > 0 else { return }
        if rubber != nil {
            // The rubber shows its outline instead of the tip's shadow.
            let hovering = g.state == .began || g.state == .changed
            showCursor(at: hovering && drawingTouch == nil ? g.location(in: self) : nil)
            return
        }
        switch g.state {
        case .began, .changed:
            let p = sheetPoint(g.location(in: self))
            // A pencil's height above the glass is reported from iOS 16.1 on.
            var height: Float = 0
            if #available(iOS 16.1, *) { height = Float(g.zOffset) }
            renderer.hover = SIMD4(p.x / Float(renderer.width), p.y / Float(renderer.height), height, drawingTouch == nil ? 1 : 0)
        default:
            renderer.hover = .zero
        }
        wake(full: false)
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
        guard player == nil, drawingTouch == nil, let renderer, renderer.width > 0 else { return }
        guard let touch = touches.first(where: { $0.type == .pencil }) ?? (pencilSeen ? nil : touches.first) else { return }
        if touch.type == .pencil { pencilSeen = true }
        // Fingers only write when they are alone on the sheet; two fingers zoom.
        if touch.type != .pencil, (event?.allTouches?.count ?? 1) > 1 { return }
        drawingTouch = touch
        renderer.hover.w = 0
        if let rubber {
            let radius: Float = if case .free(let diameter) = rubber { Float(diameter) / 2 * engine.pxPerCM } else { 0 }
            renderer.beginUndoStep(tag: recorder.beginErase(radius: radius, time: touch.timestamp))
            rubbedAt = nil
            rubbedCell = nil
            rub(touch)
            showCursor(at: touch.location(in: self))
            wake(full: false)
            return
        }
        // A dry brush leaves no mark, so there is nothing to undo.
        strokeHasSnapshot = engine.brush.load > 0.003
        let first = sample(touch)
        let seed = Float.random(in: 0...1)
        if strokeHasSnapshot {
            renderer.beginUndoStep(tag: recorder.beginStroke(brush: engine.brush, paper: engine.paper,
                                                             evaporation: renderer.evaporation, seed: seed, first: first))
        }
        renderer.beginStroke()
        engine.begin(first, seed: seed)
        wake(full: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        let began = CACurrentMediaTime()
        defer { Perf.time("touch", since: began) }
        if rubber != nil {
            for t in event?.coalescedTouches(for: touch) ?? [touch] { rub(t) }
            showCursor(at: touch.location(in: self))
            wake(full: false)
            return
        }
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
            let s = sample(t)
            engine.move(s)
            if strokeHasSnapshot { recorder.add(s) }
        }
        wake(full: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        if rubber != nil {
            rub(touch)
            recorder.finish()
            drawingTouch = nil
            // A finger takes the outline away with it; a hovering pen brings it back.
            showCursor(at: nil)
            syncController()
            if renderer?.canUndo == true { controller?.onStrokeEnd?() }
            wake(full: false)
            return
        }
        let last = sample(touch)
        engine.move(last)
        engine.end()
        if strokeHasSnapshot {
            recorder.add(last)
            recorder.finish()
        }
        drawingTouch = nil
        syncController()
        if strokeHasSnapshot { controller?.onStrokeEnd?() }
        wake(full: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        if rubber != nil {
            drawingTouch = nil
            showCursor(at: nil)
            recorder.abandon()
            renderer?.abandonStep(now: CACurrentMediaTime())
            syncController()
            wake()
            return
        }
        // A second finger arrived (pinch) or the palm was rejected: take the stroke back.
        engine.cancel()
        recorder.abandon()
        drawingTouch = nil
        if strokeHasSnapshot { renderer?.abandonStep(now: CACurrentMediaTime()) }
        syncController()
        wake()
    }

    // MARK: Rendering

    /// `full` when anything but the brush changed the picture: the whole view is drawn again,
    /// not just where the ink is moving.
    private func wake(full: Bool = true) {
        if full { needsFull = true }
        // Whatever woke the view wants an answer at once, not at the drying rate.
        if preferredFramesPerSecond != 120 { preferredFramesPerSecond = 120 }
        lastActivity = CACurrentMediaTime()
        lastInput = lastActivity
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
        guard let renderer, renderer.width > 0, let cb = renderer.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = lastFrame > 0 ? min(0.1, now - lastFrame) : 1.0 / 60.0
        defer { Perf.time("draw", since: now) }
        lastFrame = now

        let uptime = ProcessInfo.processInfo.systemUptime
        if let demo {
            demo.advance(engine: engine, now: uptime)
            lastActivity = now
            if demo.isFinished { self.demo = nil }
        }
        if let player {
            if !playbackPaused, !player.isFinished || player.clock < player.duration {
                // The player ticks the engine itself, on its own clock.
                let result = player.advance(dt: dt * playbackSpeed, engine: engine, renderer: renderer)
                rubbedBoxes += result.rubbed
                if result.cleared { needsFull = true }
                lastActivity = now
                lastInput = now
            }
            if now - lastPlayheadSync > 0.1 || playbackPaused || player.clock >= player.duration {
                lastPlayheadSync = now
                syncPlayhead()
            }
        } else if engine.isActive {
            engine.tick(dt: Float(dt), now: uptime)
        }
        let pending = engine.takeStamps()
        renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: now)
        if !Perf.noSim { renderer.encodeSimulation(into: cb, dt: dt, now: now) }

        let scale = drawableSize.width / max(bounds.width, 1)
        let r = sheetRect
        let rect = SIMD4(Float(r.minX * scale), Float(r.minY * scale), Float(r.width * scale), Float(r.height * scale))
        let dw = Int(drawableSize.width), dh = Int(drawableSize.height)
        if cache == nil || cache?.width != dw || cache?.height != dh {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: colorPixelFormat, width: max(1, dw), height: max(1, dh), mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            cache = device?.makeTexture(descriptor: d)
            needsFull = true
        }
        guard let cache else {
            cb.commit()
            return
        }

        // Shading the whole view is by far the dearest thing here, so between full redraws
        // only the places that changed are shaded: under the brush, where ink is still wet,
        // and under the shadow of the hovering tip.
        frameCount += 1
        var boxes: [PaperRenderer.Box] = []
        if !needsFull {
            if !(pending.contact.isEmpty && pending.seep.isEmpty) {
                boxes.append((Int(pending.min.x) - 24, Int(pending.min.y) - 24, Int(pending.max.x) + 24, Int(pending.max.y) + 24))
            }
            boxes += renderer.retiredRects
            boxes += rubbedBoxes
            // Drying is slow to the eye: 15 to 20 times a second is plenty.
            if frameCount % (preferredFramesPerSecond > 60 ? 6 : 2) == 0, !Perf.noDamp { boxes += renderer.wetRects }
            if renderer.hover != drawnHover {
                for h in [drawnHover, renderer.hover] where h.w > 0 {
                    let cx = Int(h.x * Float(renderer.width)), cy = Int(h.y * Float(renderer.height))
                    let reach = Int(0.15 * Float(renderer.height)) + 4
                    boxes.append((cx - reach, cy - reach, cx + reach, cy + reach))
                }
            }
        }
        drawnHover = renderer.hover
        rubbedBoxes.removeAll(keepingCapacity: true)
        let sx = rect.z / Float(renderer.width), sy = rect.w / Float(renderer.height)
        let scissors: [MTLScissorRect] = boxes.compactMap { b in
            let x0 = max(0, Int((rect.x + Float(b.x0) * sx).rounded(.down)) - 2), y0 = max(0, Int((rect.y + Float(b.y0) * sy).rounded(.down)) - 2)
            let x1 = min(dw, Int((rect.x + Float(b.x1) * sx).rounded(.up)) + 2), y1 = min(dh, Int((rect.y + Float(b.y1) * sy).rounded(.up)) + 2)
            return x1 > x0 && y1 > y0 ? MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil
        }
        // Nothing on screen changed: the simulation still moves on, but there is no picture to
        // draw or present, and what is on screen stays.
        let changed = needsFull || !scissors.isEmpty
        if changed {
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = cache
            cp.colorAttachments[0].loadAction = needsFull ? .dontCare : .load
            cp.colorAttachments[0].storeAction = .store
            renderer.encodeComposite(into: cb, pass: cp, rect: rect, shadow: true, scissors: needsFull ? nil : scissors)
        }
        needsFull = false
        let asked = CACurrentMediaTime()
        let drawable = changed ? currentDrawable : nil
        Perf.time("wait", since: asked)
        if changed, let drawable {
            if let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: cache, to: drawable.texture)
                blit.endEncoding()
            }
            cb.present(drawable)
        } else if changed {
            // No drawable this time: draw it all again on the next frame.
            needsFull = true
        }
        Perf.track("paper", cb)
        cb.commit()

        // Stop the display link once the ink has dried and nothing is moving.
        if engine.isActive || renderer.isWet { lastActivity = now }
        // Full rate only while the brush is down; drying ink does not need it.
        // Full rate while something is being moved by hand; drying alone gets by on 30.
        let rate = engine.isActive || renderer.hover.w > 0 || now - lastInput < 0.3 ? 120 : 30
        if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
        if now - lastActivity > 0.4, !Perf.awake { isPaused = true }
    }
}

extension PaperCanvasView: UIGestureRecognizerDelegate {
    /// Pinching and sliding happen in the same two-finger movement.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

/// A strict tap with several fingers: they land together, stay put, and lift together almost at
/// once. Anything held, moved, staggered or joined by another finger is not a tap.
final class FingerTapRecognizer: UIGestureRecognizer {
    let fingers: Int
    /// The fingers must all land within this of the first one, and all lift within this of each other.
    var spread: TimeInterval = 0.08
    /// From the first finger down to the last one up.
    var maxDuration: TimeInterval = 0.22
    /// How far a finger may drift, in points.
    var slop: CGFloat = 10

    private var starts: [ObjectIdentifier: CGPoint] = [:]
    private var lifted = 0
    private var firstDown: TimeInterval = 0
    private var firstUp: TimeInterval = 0

    init(fingers: Int, target: Any?, action: Selector?) {
        self.fingers = fingers
        super.init(target: target, action: action)
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { return }
        for touch in touches {
            if starts.isEmpty { firstDown = touch.timestamp }
            // A finger landing late, after one already lifted, or one too many.
            if lifted > 0 || starts.count >= fingers || touch.timestamp - firstDown > spread {
                state = .failed
                return
            }
            starts[ObjectIdentifier(touch)] = touch.location(in: view)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { return }
        for touch in touches {
            guard let start = starts[ObjectIdentifier(touch)] else { continue }
            let p = touch.location(in: view)
            if hypot(p.x - start.x, p.y - start.y) > slop || touch.timestamp - firstDown > maxDuration {
                state = .failed
                return
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else { return }
        for touch in touches {
            guard let start = starts[ObjectIdentifier(touch)] else { continue }
            let p = touch.location(in: view)
            let t = touch.timestamp
            if lifted == 0 { firstUp = t }
            lifted += 1
            // Lifting before every finger is down, holding on, drifting, or lifting one by one.
            if starts.count < fingers || t - firstDown > maxDuration || t - firstUp > spread
                || hypot(p.x - start.x, p.y - start.y) > slop {
                state = .failed
                return
            }
        }
        if lifted == fingers { state = .recognized }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func reset() {
        super.reset()
        starts = [:]
        lifted = 0
        firstDown = 0
        firstUp = 0
    }
}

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
    /// The pen is writing with a brush that has no ink left on it.
    var onDry: (() -> Void)?
    var hasDrawingTouch: Bool { view?.hasDrawingTouch == true }
    var canUseGPU: Bool { view?.canUseGPU ?? GPULifecycle.isAllowed }
    /// 字帖: the copybook is being placed, so the pen moves it about instead of writing.
    @Published fileprivate(set) var placingCopybook = false
    /// The copybook was moved, sized or turned by hand on the sheet.
    var onCopybook: ((Copybook) -> Void)?

    func setCopybook(_ copybook: Copybook?) { view?.setCopybook(copybook) }
    func setCopybookImage(_ image: UIImage?) { view?.setCopybookImage(image) }
    var hasCopybookImage: Bool { view?.renderer?.hasCopybookImage ?? false }
    func setPlacingCopybook(_ on: Bool) { view?.setPlacingCopybook(on) }

    func undo() { view?.undo() }
    func redo() { view?.redo() }
    func clear() { view?.clearSheet() }
    func resetZoom() { view?.resetZoom(animated: true) }
    /// Eases the sheet back to rest and returns once it is there; at once if it already was.
    func unzoom() async {
        guard let view, isZoomed else { return }
        let duration = view.resetZoom(animated: true)
        if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
    }
    /// Draws the whole sheet again, e.g. after it was hidden.
    func redraw() { view?.redraw() }
    func setPaper(_ paper: PaperKind) { view?.setPaper(paper) }
    func setGuide(_ guide: GuideConfig) { view?.setGuide(guide) }
    func setDecor(_ decor: Decor?, widthCM: Double, heightCM: Double, diamond: Bool = false) {
        view?.setDecor(decor, widthCM: widthCM, heightCM: heightCM, diamond: diamond)
    }
    func setEvaporation(_ value: Float) { view?.renderer?.evaporation = value }
    /// nil puts the brush back in the hand.
    func setRubber(_ rubber: Rubber?) { view?.setRubber(rubber) }
    /// 印章: the seal in the hand, which the pen and the fingers then press on the sheet instead
    /// of writing; nil puts it down. Call again when the hand takes up another seal.
    func setSeal(_ hand: SealHand?) { view?.setSeal(hand) }
    /// Where the seal lies among the brushes, in the window: where it flies from and back to.
    func setSealRest(_ frame: CGRect) { view?.setSealRest(frame) }
    func setDeskUp(_ up: Bool) { view?.setDeskUp(up) }
    /// The dock the rest is on, in the window, past which nothing lying on it shows.
    func setSealDock(_ frame: CGRect) { view?.setSealDock(frame) }
    /// Shows what the seal would print, at the size it now has, while that size is being set.
    func previewSeal(_ on: Bool) { view?.previewSeal(on) }
    /// 特效：雪. Snow falls on the sheet and settles on the strokes; `size` 0…1 is how big the
    /// flakes are and how deep it can lie, nil stops it. It is never part of the work.
    /// `settled` 0…1 is how full the drifts start, where it starts to snow on a sheet that
    /// had been snowed on before.
    func setSnow(_ size: Double?, settled: Double = 0) { view?.setSnow(size, settled: settled) }
    /// How full the drifts on the sheet are, 0…1; nil when it does not snow.
    var snowFill: Double? { view?.snow.flatMap { $0.on ? $0.fill : nil } }
    /// The sheet as the gallery shows it: with its snow, if it snows.
    func thumbnail() -> UIImage? { picture(guides: true, effects: true, maxSide: 900) }
    /// `recording` is how the ink being loaded was written, if it was recorded.
    func layOut(widthCM: Double, heightCM: Double, ink: Data?, fine: Data? = nil, recording: InkRecording? = nil) {
        view?.layOut(widthCM: widthCM, heightCM: heightCM, ink: ink, fine: fine, recording: recording)
    }

    /// Settled ink layers, how they were written, and a thumbnail, for saving.
    func export() -> (ink: Data, fine: Data?, recording: InkRecording?, width: Int, height: Int, thumbnail: UIImage?)? {
        guard let view, let renderer = view.renderer, let ink = renderer.inkData() else { return nil }
        let fine: Data?
        if !Perf.noFine, renderer.fineWidth > 0, renderer.fineHeight > 0 {
            guard let mergedFine = renderer.fineData() else { return nil }
            fine = mergedFine
        } else {
            fine = nil
        }
        view.syncHistory()
        return (ink, fine, view.recorder.recording, renderer.width, renderer.height, thumbnail())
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
        if let view, view.isPlaybackAtEnd || (playLength > 0 && playhead >= playLength) {
            view.restart()
        } else {
            view?.setPaused(false)
        }
    }
    func restart() { view?.restart() }
    func setSpeed(_ speed: Double) { view?.playbackSpeed = speed }

    /// The sheet as a picture, by default at the full resolution it was written in.
    /// `paper: false` gives the ink alone on a transparent ground.
    /// `effects` lays whatever lies on the strokes (snow) over it, as it lies now.
    func picture(guides: Bool, paper: Bool = true, copybook: Bool = true, effects: Bool = false, maxSide: Int = 6000) -> UIImage? {
        guard let view, let renderer = view.renderer,
              let image = renderer.image(maxSide: maxSide, guides: guides, bare: !paper, copybook: copybook) else { return nil }
        guard effects, let base = image.cgImage,
              let layer = view.snow, layer.on,
              let snow = layer.still(width: base.width, height: base.height, queue: renderer.queue) else { return image }
        // The sheet without its paper is straight alpha and the snow premultiplied: they are
        // put together here rather than blended on the GPU.
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo.byteOrder32Little.rawValue | (paper && !renderer.diamond ? CGImageAlphaInfo.noneSkipFirst : CGImageAlphaInfo.premultipliedFirst).rawValue
        guard let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: base.width * 4,
                                  space: space, bitmapInfo: info) else { return image }
        let all = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        ctx.interpolationQuality = .none
        ctx.draw(base, in: all)
        ctx.draw(snow, in: all)
        return ctx.makeImage().map { UIImage(cgImage: $0) } ?? image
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
    /// What lies over the edges of the canvas (the bar, the dock): the sheet rests clear of
    /// it, and only goes under it when zoomed or slid.
    var insets = EdgeInsets()

    func makeUIView(context: Context) -> PaperCanvasView {
        let view = PaperCanvasView(brush: brush)
        view.controller = controller
        controller.view = view
        view.restInsets = insets
        return view
    }

    func updateUIView(_ view: PaperCanvasView, context: Context) { view.restInsets = insets }
}

final class PaperCanvasView: MTKView, MTKViewDelegate {
    private(set) var renderer: PaperRenderer?
    private let engine: StrokeEngine
    weak var controller: CanvasController?
    /// The part of the view the sheet is fitted into when not zoomed; the rest is covered.
    var restInsets = EdgeInsets() {
        didSet {
            guard restInsets != oldValue else { return }
            clampPan()
            syncController()
            wake()
        }
    }
    /// Keeps step with the undo history, so the writing can be played back.
    let recorder = InkRecorder()
    private var strokeTag = 0
    /// Set while the canvas plays a recording instead of taking the pen.
    private var player: InkPlayer?
    private var playbackPaused = false
    var playbackSpeed: Double = 1
    private var playSimClock: Double = 0
    private var lastPlayheadSync: CFTimeInterval = 0
    #if DEBUG
    private lazy var probe = ReplayProbe.make()
    #endif

    private var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    /// The sheet easing back to rest: where it set out from, and when.
    private var zoomBack: (zoom: CGFloat, pan: CGPoint, start: CFTimeInterval)?
    private static let zoomBackDuration: CFTimeInterval = 0.35
    private var drawingTouch: UITouch? {
        // Writing jolts the device too; the vessels stay asleep through it.
        didSet { DeskMotion.shared.writing = drawingTouch != nil }
    }
    private var pendingFingerTouch: UITouch?
    private var pendingFingerOrigin: CGPoint = .zero
    private var pendingFingerLastPoint: CGPoint = .zero
    private var pendingFingerSamples: [BrushSample] = []
    private var pendingFingerCommit: DispatchWorkItem?
    fileprivate var hasDrawingTouch: Bool { drawingTouch != nil || pendingFingerTouch != nil }
    fileprivate var canUseGPU: Bool { !inBackground && GPULifecycle.isAllowed }
    fileprivate var isPlaybackAtEnd: Bool {
        guard let player else { return false }
        return player.clock >= player.duration
    }
    private var pencilSeen = false
    private var strokeHasSnapshot = false
    private var strokeStartLoad: Float = 0
    private var strokeStartPigment = SIMD3<Float>(repeating: 0)
    private var strokeStartMetal: Float = 0
    private var eraserStepOpen = false
    private var bgObservers: [NSObjectProtocol] = []
    private var inBackground = false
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
    /// 特效：雪, while it snows and until it has melted away after.
    private(set) var snow: SnowLayer?
    /// Outline of the rubber under the pen.
    private let cursor = CAShapeLayer()

    /// 印章: the seal in the hand, nil while writing.
    private var sealHand: SealHand?
    /// Where the middle of its face is on the sheet, in sheet pixels: where it is coming down,
    /// or where a hovering pen holds it over the paper.
    private var sealAt: SIMD2<Float>?
    /// A pen is hovering with the seal: only then is there anything to show before it comes down.
    private var sealHovering = false
    /// A touch on the sheet while the seal is in the hand: moving it about, or pressing it down.
    private struct SealJob {
        var touch: UITouch
        var down: CGPoint
        var at: CGPoint
        var from: SIMD2<Float>
        var began: TimeInterval
        var press = SealPress()
        var stamping = SealStamping()
    }
    private var sealJob: SealJob?
    /// What the seal would leave, faint, where it is held; and the top of the stone as it comes down.
    private let sealGhost = CALayer()
    private let sealStone = CALayer()
    /// The stone as a thing with sides, over its shadow; made when a seal is first taken up.
    private var sealModel: SealStoneView?
    /// How far the stone has come from the rest to the sheet, 0…1.
    private var sealFly: Float = 0
    /// How far it has been drawn out along the rest to clear the dock's edge, 0…1.
    private var sealOut: Float = 0
    /// Where the stone lies among the brushes, in the window.
    private var sealRest = CGRect.zero
    /// Where it is drawn lying, which follows `sealRest` as the row slides.
    /// What has lately been said of where it lies. As the desk turns, the rest that is being
    /// taken away goes on saying where it is after the new one has spoken, and it is nowhere
    /// on the dock: the last word that is on the dock is the one believed.
    private var sealRestsSaid: [CGRect] = []
    /// The desk the canvas lies on is up: faded in, and not on its way out.
    private var deskUp = false
    private var sealLain = CGRect.zero
    private var sealLainSpeed = CGPoint.zero
    /// The shape of the seal last taken up: which stone lies there.
    private var sealShape = 1.0
    private var sealSolid = false
    /// Its shadow on the rest, under it.
    private var sealShade: UIImageView?
    /// The dock the rest is on, in the window; the stone lying there runs off its edge.
    private var sealDock = CGRect.null
    /// What the stone and its shadow are in: as wide as the window while the stone is in the
    /// air, and ending where the rest does while it lies there.
    private let sealHolder = UIView()
    /// What the shadow is in, which ends where the dock does.
    private let sealShadeHold = UIView()
    /// Where it last stood on the sheet, and how.
    private var sealPressed: (at: CGPoint, height: CGFloat, down: Float, tilt: SIMD2<Float>) = (.zero, 1, 0, .zero)
    private let sealTap = UIImpactFeedbackGenerator(style: .soft)
    private let sealLift = UIImpactFeedbackGenerator(style: .rigid)

    /// What a touch on the sheet does to the copybook while it is being placed.
    private enum Grip { case move, size, turn }
    private var placing = false
    /// The single touch holding the copybook, where it last was and what it took hold of.
    private var holdTouch: UITouch?
    private var holdAt: CGPoint = .zero
    private var grip = Grip.move
    /// How far it has been turned by hand, before settling on a quarter turn.
    private var rawTurn = 0.0
    private var turning: UIRotationGestureRecognizer?
    /// The copybook's outline, and the handles on its corners and above its top edge.
    private let frameLayer = CAShapeLayer()
    private let handleLayer = CAShapeLayer()

    init(brush: BrushState) {
        engine = StrokeEngine(brush: brush)
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: device)
        if let device { renderer = PaperRenderer(device: device) }
        delegate = self
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: Perf.opaque ? 1 : 0)
        isOpaque = Perf.opaque
        backgroundColor = Perf.opaque ? .black : .clear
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

        // Two fingers turn the copybook while it is being placed; otherwise this stays out of the way.
        let turn = UIRotationGestureRecognizer(target: self, action: #selector(handleTurn(_:)))
        turn.allowedTouchTypes = pinch.allowedTouchTypes
        turn.delegate = self
        turn.isEnabled = false
        addGestureRecognizer(turn)
        turning = turn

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
        let blue = UIColor.systemBlue.cgColor
        frameLayer.fillColor = nil
        frameLayer.strokeColor = blue
        frameLayer.lineWidth = 1.5
        frameLayer.isHidden = true
        handleLayer.fillColor = UIColor.white.cgColor
        handleLayer.strokeColor = blue
        handleLayer.lineWidth = 1.5
        handleLayer.shadowOpacity = 0.25
        handleLayer.shadowRadius = 1.5
        handleLayer.shadowOffset = CGSize(width: 0, height: 1)
        handleLayer.isHidden = true
        overlay.layer.addSublayer(frameLayer)
        overlay.layer.addSublayer(handleLayer)
        sealGhost.isHidden = true
        sealGhost.shadowOpacity = 0.22
        sealGhost.shadowRadius = 8
        sealGhost.shadowOffset = CGSize(width: 0, height: 8)
        sealStone.isHidden = true
        sealStone.shadowOpacity = 0.5
        sealStone.shadowRadius = 5
        sealStone.shadowOffset = CGSize(width: 2, height: 4)
        overlay.layer.addSublayer(sealGhost)
        overlay.layer.addSublayer(sealStone)

        bgObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.inBackground = true
            self.isPaused = true
            if self.drawingTouch != nil { DeskMotion.shared.writing = false }
        })
        bgObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.inBackground = false
            self.wake()
        })
    }

    deinit {
        bgObservers.forEach(NotificationCenter.default.removeObserver)
        pendingFingerCommit?.cancel()
        pendingDry?.cancel()
        if drawingTouch != nil { DeskMotion.shared.writing = false }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    // MARK: Sheet configuration

    func layOut(widthCM: Double, heightCM: Double, ink: Data?, fine: Data? = nil, recording: InkRecording? = nil) {
        guard let renderer, canUseGPU else { return }
        let size = simulationSize(widthCM: widthCM, heightCM: heightCM)
        // An iPad shows 132 points to the inch: at life size a centimetre is this many pixels.
        let screenPxPerCM = 132.0 * Double(UIScreen.main.nativeScale) / 2.54
        renderer.resize(width: size.width, height: size.height, detail: Float(screenPxPerCM / size.pxPerCM))
        guard renderer.width == size.width, renderer.height == size.height else { return }
        if let ink { renderer.loadInk(ink) }
        if let fine { renderer.loadFine(fine) }
        recorder.reset(width: size.width, height: size.height, continuing: recording, blank: ink == nil)
        snow?.layOut(width: size.width, height: size.height)
        engine.pxPerCM = Float(size.pxPerCM)
        renderer.pxPerCM = Float(size.pxPerCM)
        zoomBack = nil
        zoom = 1
        pan = .zero
        // A seal in the hand starts over on the new sheet.
        sealAt = nil
        if sealHand != nil { setSeal(sealHand) }
        syncController()
        wake()
    }

    func setPaper(_ paper: PaperKind) {
        guard let renderer, renderer.paper != paper else { return }
        renderer.paper = paper
        engine.paper = paper
        if canUseGPU { renderer.regeneratePaper() }
        wake()
    }

    func setGuide(_ guide: GuideConfig) {
        renderer?.guide = guide
        wake()
    }

    /// 装饰 printed on the sheet, drawn for its size and its cells.
    /// `diamond`: a 斗方, the paper a square stood on its corner inside the sheet.
    func setDecor(_ decor: Decor?, widthCM: Double, heightCM: Double, diamond: Bool = false) {
        guard let renderer else { return }
        let side = min(6144, max(renderer.fineWidth, renderer.fineHeight))
        let image = decor.flatMap {
            DecorPainter.image($0, widthCM: widthCM, heightCM: heightCM,
                               layout: renderer.guide.layout(widthCM: widthCM, heightCM: heightCM), longSide: side, diamond: diamond)
        }
        renderer.diamond = diamond
        renderer.setDecorImage(image)
        redraw()
    }

    // MARK: Copybook

    func setCopybook(_ copybook: Copybook?) {
        guard let renderer, renderer.copybook != copybook else { return }
        renderer.copybook = copybook
        if copybook == nil { setPlacingCopybook(false) }
        controller?.placingCopybook = isPlacing
        wake()
    }

    func setCopybookImage(_ image: UIImage?) {
        renderer?.setCopybookImage(image)
        controller?.placingCopybook = isPlacing
        wake()
    }

    private var isPlacing: Bool { placing && renderer?.copybook != nil && renderer?.hasCopybookImage == true }

    func setPlacingCopybook(_ on: Bool) {
        guard placing != on else { return }
        if on {
            if let pTouch = pendingFingerTouch { touchesCancelled([pTouch], with: nil) }
            if let touch = drawingTouch { touchesCancelled([touch], with: nil) }
        }
        placing = on
        holdTouch = nil
        turning?.isEnabled = on
        if on {
            renderer?.hover = .zero
            showCursor(at: nil)
        }
        controller?.placingCopybook = isPlacing
        showCopybookFrame()
        wake()
    }

    /// Where the copybook lies in the view: its centre, size and turn, its corners from the top
    /// left clockwise, and the handle that turns it, standing off its top edge.
    private var copybookFrame: (center: CGPoint, size: CGSize, corners: [CGPoint], knob: CGPoint)? {
        guard let renderer, renderer.width > 0, let c = renderer.copybook else { return nil }
        let sr = sheetRect
        let center = CGPoint(x: sr.minX + c.cx * sr.width, y: sr.minY + c.cy * sr.height)
        let w = c.width * sr.width, h = w * c.aspect
        let cs = cos(c.rotation), sn = sin(c.rotation)
        let at = { (x: CGFloat, y: CGFloat) in CGPoint(x: center.x + x * cs - y * sn, y: center.y + x * sn + y * cs) }
        return (center, CGSize(width: w, height: h),
                [at(-w / 2, -h / 2), at(w / 2, -h / 2), at(w / 2, h / 2), at(-w / 2, h / 2)], at(0, -h / 2 - 30))
    }

    /// Draws the outline and handles where the copybook lies now, or hides them.
    private func showCopybookFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard isPlacing, let f = copybookFrame else {
            frameLayer.isHidden = true
            handleLayer.isHidden = true
            return
        }
        let outline = CGMutablePath()
        outline.addLines(between: f.corners)
        outline.closeSubpath()
        outline.move(to: CGPoint(x: (f.corners[0].x + f.corners[1].x) / 2, y: (f.corners[0].y + f.corners[1].y) / 2))
        outline.addLine(to: f.knob)
        frameLayer.path = outline
        let handles = CGMutablePath()
        for p in f.corners { handles.addEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)) }
        handles.addEllipse(in: CGRect(x: f.knob.x - 8, y: f.knob.y - 8, width: 16, height: 16))
        handleLayer.path = handles
        frameLayer.isHidden = false
        handleLayer.isHidden = false
    }

    /// Changes where the copybook lies: `change` is handed its centre in the view, its width
    /// (as a share of the sheet's) and its turn.
    private func place(_ change: (inout CGPoint, inout Double, inout Double) -> Void) {
        guard let renderer, var c = renderer.copybook else { return }
        let sr = sheetRect
        guard sr.width > 0 else { return }
        var center = CGPoint(x: sr.minX + c.cx * sr.width, y: sr.minY + c.cy * sr.height)
        var width = c.width, rotation = c.rotation
        change(&center, &width, &rotation)
        c.cx = (center.x - sr.minX) / sr.width
        c.cy = (center.y - sr.minY) / sr.height
        c.width = width
        c.rotation = rotation
        c = c.clamped()
        renderer.copybook = c
        controller?.onCopybook?(c)
        wake()
    }

    /// Within three degrees of a quarter turn, a turn by hand settles on it.
    private func snapped(_ angle: Double) -> Double {
        let quarter = Double.pi / 2
        let near = (angle / quarter).rounded() * quarter
        return abs(angle - near) < 3 * .pi / 180 ? near : angle
    }

    private func gripFor(_ p: CGPoint, finger: Bool) -> Grip {
        guard let f = copybookFrame else { return .move }
        let reach: CGFloat = finger ? 30 : 20
        if hypot(p.x - f.knob.x, p.y - f.knob.y) <= reach { return .turn }
        if f.corners.contains(where: { hypot(p.x - $0.x, p.y - $0.y) <= reach }) { return .size }
        return .move
    }

    /// One finger or the pen on the copybook: a corner sizes it, the knob turns it, anywhere else moves it.
    private func drag(to p: CGPoint) {
        let prev = holdAt
        holdAt = p
        place { center, width, rotation in
            switch grip {
            case .move:
                center.x += p.x - prev.x
                center.y += p.y - prev.y
            case .size:
                let d0 = hypot(prev.x - center.x, prev.y - center.y)
                if d0 > 4 { width *= hypot(p.x - center.x, p.y - center.y) / d0 }
            case .turn:
                rawTurn += atan2(p.y - center.y, p.x - center.x) - atan2(prev.y - center.y, prev.x - center.x)
                rotation = snapped(rawTurn)
            }
        }
    }

    @objc private func handleTurn(_ g: UIRotationGestureRecognizer) {
        guard isPlacing, g.state == .changed else { return }
        let point = g.location(in: self), angle = Double(g.rotation)
        g.rotation = 0
        place { center, _, rotation in
            let dx = center.x - point.x, dy = center.y - point.y
            center = CGPoint(x: point.x + dx * cos(angle) - dy * sin(angle), y: point.y + dx * sin(angle) + dy * cos(angle))
            rotation += angle
        }
    }

    func undo() {
        guard drawingTouch == nil, pendingFingerTouch == nil else { return }
        if let tag = renderer?.undo(now: CACurrentMediaTime()) { recorder.undid(tag) }
        snow?.inkChanged()
        syncController()
        wake()
    }

    func redo() {
        guard drawingTouch == nil, pendingFingerTouch == nil else { return }
        if let tag = renderer?.redo(now: CACurrentMediaTime()) { recorder.redid(tag) }
        snow?.inkChanged()
        syncController()
        wake()
    }

    func syncHistory() { syncController() }

    func redraw() { wake() }

    func clearSheet() {
        guard canUseGPU, player == nil, drawingTouch == nil, pendingFingerTouch == nil else { return }
        renderer?.beginUndoStep(wholeSheet: true, tag: recorder.clear())
        renderer?.clear()
        snow?.inkChanged()
        syncController()
        wake()
    }

    func setSnow(_ size: Double?, settled: Double = 0) {
        guard let size else {
            // It melts over the next few frames, then the layer goes.
            snow?.on = false
            wake(full: false)
            return
        }
        if let snow {
            snow.on = true
            snow.size = size
        } else if let renderer, let layer = SnowLayer(device: renderer.device, size: size) {
            if renderer.width > 0 { layer.layOut(width: renderer.width, height: renderer.height, settled: Float(settled)) }
            snow = layer
        }
        wake(full: false)
    }

    func setRubber(_ rubber: Rubber?) {
        guard self.rubber != rubber else { return }
        cancelPendingFingerTouch()
        self.rubber = rubber
        cursor.isHidden = true
        renderer?.hover = .zero
        wake(full: false)
    }

    // MARK: Seals

    func setSeal(_ hand: SealHand?) {
        sealHand = hand
        sealJob = nil
        cursor.isHidden = true
        renderer?.hover = .zero
        sealAt = nil
        sealHovering = false
        sealSizing = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sealGhost.contents = hand?.face?.ghost
        if let face = hand?.face {
            sealShape = face.aspect
            readyStone()
            // The picture of it from above stands in where there is no shape to turn.
            sealStone.contents = sealSolid ? nil : SealArt.top(aspect: face.aspect)
        } else {
            sealStone.contents = nil
        }
        CATransaction.commit()
        placeSeal()
        flyStone(dt: 0)
        wake(full: false)
    }

    /// While its size is being set the seal's print shows in the middle of what can be seen of
    /// the sheet, so the hand can judge it against the writing.
    func previewSeal(_ on: Bool) {
        guard sealHand != nil, sealJob == nil else { return }
        if on, let renderer, renderer.width > 0, let size = sealSize {
            let middle = sheetRect.intersection(bounds)
            let q = sheetPoint(CGPoint(x: middle.midX, y: middle.midY))
            sealAt = sealCenter(q, size: size, in: renderer)
        }
        sealSizing = on
        placeSeal()
    }
    private var sealSizing = false

    /// The face's size on the sheet, in sheet pixels.
    private var sealSize: SIMD2<Float>? {
        guard let hand = sealHand, let face = hand.face else { return nil }
        let long = Float(hand.sizeCM) * engine.pxPerCM
        return face.aspect >= 1 ? SIMD2(long, long / Float(face.aspect)) : SIMD2(long * Float(face.aspect), long)
    }

    /// Puts the seal's layers where it is on the sheet, which may have been zoomed or slid.
    /// `down` 0…1 is how far it is pressed in, `tilt` how it is rocked.
    private func placeSeal(down: Float = 0, tilt: SIMD2<Float> = .zero) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard sealHand != nil, player == nil, let at = sealAt, let size = sealSize, let renderer, renderer.width > 0 else {
            sealGhost.isHidden = true
            sealStone.isHidden = true
            return
        }
        let r = sheetRect
        let k = r.width / CGFloat(renderer.width)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(size.x) * k, height: CGFloat(size.y) * k)
        let center = CGPoint(x: r.minX + CGFloat(at.x) * k, y: r.minY + CGFloat(at.y) * k)
        let pressing = sealJob != nil
        for layer in [sealGhost, sealStone] {
            layer.bounds = bounds
            layer.position = center
        }
        // A finger gives no warning of where it will land, so there is nothing to show until it
        // does; a pen that hovers does, and under it goes what the seal would leave.
        sealGhost.isHidden = pressing || !(sealHovering || sealSizing)
        sealStone.isHidden = !pressing
        var t = CATransform3DIdentity
        t.m34 = -1 / 500
        t = CATransform3DRotate(t, CGFloat(-tilt.y) * 0.12, 1, 0, 0)
        t = CATransform3DRotate(t, CGFloat(tilt.x) * 0.12, 0, 1, 0)
        let s = CGFloat(1 - 0.05 * down)
        sealStone.transform = CATransform3DScale(t, s, s, 1)
        sealStone.shadowPath = sealStone.contents == nil ? CGPath(rect: bounds, transform: nil) : nil
        if pressing {
            sealPressed = (center, bounds.height, down, tilt)
        }
    }

    /// Makes the stone that lies among the brushes, once, and gives it the shape now in use.
    private func readyStone() {
        if sealModel == nil {
            let model = SealStoneView()
            model.isHidden = true
            let shade = UIImageView(image: SealArt.sideShade)
            shade.isHidden = true
            shade.isUserInteractionEnabled = false
            if let window {
                window.addSubview(sealHolder)
            }
            sealModel = model
            sealShade = shade
            sealHolder.isUserInteractionEnabled = false
            sealShadeHold.clipsToBounds = true
            sealShadeHold.addSubview(shade)
            sealHolder.addSubview(sealShadeHold)
            sealHolder.addSubview(model)
        }
        sealSolid = sealModel?.take(aspect: sealShape) ?? false
    }

    /// The stone lies among the brushes whether or not it is in the hand; it flies to the sheet
    /// when it is pressed there and back when it is lifted. This moves it on by `dt` and puts
    /// it where it now is.
    private func flyStone(dt: Double) {
        guard let model = sealModel else { return }
        if let window {
            let dock = sealDock.isNull ? window.bounds : sealDock.intersection(window.bounds)
            if let said = sealRestsSaid.last(where: { dock.contains(CGPoint(x: $0.minX + 1, y: $0.midY)) }) {
                sealRest = said
            }
        }
        guard player == nil, sealSolid, sealRest.width > 1, window != nil else {
            model.isHidden = true
            sealShade?.isHidden = true
            sealFly = 0
            sealOut = 0
            sealLain = .zero
            sealLainSpeed = .zero
            return
        }
        let pressing = sealJob != nil && sealHand != nil
        // A frame that was long in coming (the first after the view wakes, or the one in which
        // the print was made) moves the stone no further than an ordinary one: it does not jump.
        let dt = min(dt, 1.0 / 60)
        // It is drawn out along the rest until all of it is on the dock before it leaves, and
        // pushed back in only once it has come down: what is cut off at the dock's edge never
        // comes or goes at a stroke.
        if pressing {
            if sealOut < 1 {
                sealOut = min(1, sealOut + Float(dt / 0.1))
            } else {
                sealFly = min(1, sealFly + Float(dt / 0.28))
            }
        } else if sealFly > 0 {
            sealFly = max(0, sealFly - Float(dt / 0.36))
        } else {
            sealOut = max(0, sealOut - Float(dt / 0.14))
        }
        // The row slides out when the seal is taken up and back when it is put down, and the
        // stone goes with it rather than jumping.
        var sliding = false
        if sealLain.width < 1 {
            sealLain = sealRest
            sealLainSpeed = .zero
        } else if sealLain != sealRest || sealLainSpeed != .zero {
            // The same spring the row itself slides on, so the two keep together.
            let w = 2 * Double.pi / 0.35, z = 0.75
            var x = Double(sealLain.minX - sealRest.minX), y = Double(sealLain.minY - sealRest.minY)
            var vx = Double(sealLainSpeed.x), vy = Double(sealLainSpeed.y)
            let steps = max(1, Int((min(dt, 0.1) / 0.002).rounded(.up)))
            let h = min(dt, 0.1) / Double(steps)
            for _ in 0..<steps where h > 0 {
                vx += (-w * w * x - 2 * z * w * vx) * h
                vy += (-w * w * y - 2 * z * w * vy) * h
                x += vx * h
                y += vy * h
            }
            if abs(x) < 0.15, abs(y) < 0.15, abs(vx) < 3, abs(vy) < 3 {
                x = 0; y = 0; vx = 0; vy = 0
            }
            sealLain = CGRect(x: sealRest.minX + CGFloat(x), y: sealRest.minY + CGFloat(y),
                              width: sealRest.width, height: sealRest.height)
            sealLainSpeed = CGPoint(x: vx, y: vy)
            sliding = sealLain != sealRest
        }
        // Lying on the rest it runs off the end of it like the brushes, and is cut off there;
        // on its way to the sheet and back it is whole.
        let all = window?.bounds ?? .zero
        let dock = sealDock.isNull ? all : sealDock.intersection(all)
        if sealHolder.frame != all { sealHolder.frame = all }
        if model.frame != all { model.frame = all }
        if sealShadeHold.frame != dock {
            sealShadeHold.frame = dock
            // The holder ends with the dock and the shadow stays where it is in the window.
            sealShadeHold.bounds.origin = dock.origin
        }
        // Nothing of the views changes as it leaves the rest or comes back to it: the stone
        // itself is drawn only as far as the dock goes while it lies there.
        model.cut(sealOut >= 1 ? nil : dock)
        // How far it has to come out for its head to clear the dock's edge.
        let over = max(0, sealLain.maxX + 3 - dock.maxX)
        let o = CGFloat(sealOut * sealOut * (3 - 2 * sealOut))
        let lain = sealLain.offsetBy(dx: -over * o, dy: 0)
        let rest = model.convert(lain, from: nil)
        let p = sealPressed
        model.pose(rest: rest, at: convert(p.at, to: model), height: p.height,
                   tilt: pressing ? p.tilt : .zero, down: pressing ? p.down : 0, fly: sealFly)
        model.isHidden = false
        // Its shadow on the rest: further off while it is in the hand, gone while it is away.
        if let shade = sealShade {
            let held = sealHand != nil
            let pad = lain.height * SealArt.sideShadePad
            shade.frame = lain.insetBy(dx: -pad, dy: -pad)
                .offsetBy(dx: held ? 5 : 2, dy: held ? 9 : 3)
            shade.alpha = CGFloat(max(0, 1 - sealFly * 4)) * (held ? 0.42 : 0.5)
            shade.isHidden = false
        }
        // And on the sheet only once it is nearly there.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sealStone.opacity = max(0, (sealFly - 0.7) / 0.3)
        CATransaction.commit()
        // Still on its way: the view must not go to sleep under it.
        if sliding || (sealOut > 0 && (sealFly < 1 || !pressing)) {
            lastActivity = CACurrentMediaTime()
            // And at its full rate: left to itself the view slows a third of a second after
            // the last touch, which is while the stone is still coming home.
            lastInput = lastActivity
            if isPaused {
                lastFrame = 0
                isPaused = false
            }
        }
    }

    func setSealDock(_ frame: CGRect) {
        sealDock = frame
        flyStone(dt: 0)
    }

    func setSealRest(_ frame: CGRect) {
        sealRestsSaid.append(frame)
        if sealRestsSaid.count > 8 { sealRestsSaid.removeFirst() }
        // The stone is a scene of its own and slow to make, and it stands in the window, over
        // everything. The rest is first heard of while the desk is being laid, with the sheet
        // still on its way: the stone is made when the desk is up (see `setDeskUp`).
        guard deskUp || sealModel != nil || sealHand != nil else { return }
        readyStone()
        flyStone(dt: 0)
    }

    /// The desk has faded in and is all there, or is on its way out again. The stone is in the
    /// window, where the desk's fading does not reach it: it comes with the desk and goes with it.
    func setDeskUp(_ up: Bool) {
        guard deskUp != up else { return }
        deskUp = up
        if up, sealModel == nil, !sealRestsSaid.isEmpty {
            sealHolder.alpha = 0
            readyStone()
            flyStone(dt: 0)
        }
        UIView.animate(withDuration: up ? 0.3 : 0.16, delay: 0, options: [.beginFromCurrentState]) {
            self.sealHolder.alpha = up ? 1 : 0
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let model = sealModel else { return }
        if let window {
            window.addSubview(sealHolder)
            flyStone(dt: 0)
        } else {
            sealHolder.removeFromSuperview()
        }
    }

    /// The seal comes down where the hand does.
    private func beginSeal(_ touch: UITouch) {
        guard let renderer, let size = sealSize else { return }
        let p = touch.location(in: self)
        sealAt = sealCenter(sheetPoint(p), size: size, in: renderer)
        var job = SealJob(touch: touch, down: p, at: p, from: sealAt ?? .zero, began: touch.timestamp)
        job.press.begin(touch)
        sealJob = job
        sealTap.impactOccurred()
        sealLift.prepare()
        placeSeal()
        wake(full: false)
    }

    /// The whole face stays on the sheet.
    private func sealCenter(_ q: SIMD2<Float>, size: SIMD2<Float>, in renderer: PaperRenderer) -> SIMD2<Float> {
        simd_clamp(q, size / 2, SIMD2(Float(renderer.width), Float(renderer.height)) - size / 2)
    }

    /// A pen hovering with the seal shows where it would print; nil when it has gone.
    private func hoverSeal(at point: CGPoint?) {
        guard sealJob == nil else { return }
        if let point, let renderer, renderer.width > 0, let size = sealSize {
            sealAt = sealCenter(sheetPoint(point), size: size, in: renderer)
            sealHovering = true
        } else {
            sealHovering = false
        }
        placeSeal()
    }

    /// Moves the press on by a frame.
    private func stepSeal(dt: Double) {
        guard var job = sealJob else { return }
        let p = job.press.step(dt: Float(dt), now: ProcessInfo.processInfo.systemUptime)
        let offset = SIMD2(Float(job.at.x - job.down.x), Float(job.at.y - job.down.y))
        job.stamping.press(p, dt: Float(dt), offset: offset)
        sealJob = job
        placeSeal(down: p, tilt: SealStamping.tilt(offset))
    }

    /// The seal lifts off: its print goes on the sheet, as one step of the history.
    private func endSeal() {
        guard let job = sealJob else { return }
        sealJob = nil
        // A touch that was gone before any weight came down was not a press.
        guard job.stamping.sum > 0.01, let hand = sealHand, let renderer, let at = sealAt, let size = sealSize else {
            placeSeal()
            wake(full: false)
            return
        }
        let k = Float(renderer.width) / Float(max(sheetRect.width, 1))
        let prints = hand.lift(job.stamping)
        let pigment = Seal.paste
        let ops = prints.compactMap { print -> (SealPrint, InkRecording.Seal)? in
            // A bare seal leaves nothing, and nothing is not a step to undo.
            guard print.cover.contains(where: { $0 > 0 }), let png = print.png else { return nil }
            let c = at + print.offset * k
            return (print, InkRecording.Seal(x: c.x, y: c.y, width: size.x, height: size.y, rotation: 0, duration: job.stamping.time,
                                             pigment: [pigment.x, pigment.y, pigment.z], print: png))
        }
        guard !ops.isEmpty else {
            placeSeal()
            return
        }
        renderer.beginUndoStep(tag: recorder.sealed(ops.map(\.1)))
        for (print, op) in ops {
            if let box = renderer.printSeal(cover: print.cover, width: print.width, height: print.height,
                                            center: SIMD2(op.x, op.y), size: size, pigment: pigment) {
                rubbedBoxes.append(box)
            }
        }
        sealLift.impactOccurred()
        snow?.inkChanged()
        syncController()
        controller?.onStrokeEnd?()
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

    private func rubAt(_ p: SIMD2<Float>, time: TimeInterval, final: Bool = false) {
        guard let rubber, let renderer else { return }
        switch rubber {
        case .free(let diameter):
            let radius = Float(diameter) / 2 * engine.pxPerCM
            if !eraserStepOpen {
                renderer.beginUndoStep(tag: recorder.beginErase(radius: radius, time: time))
                eraserStepOpen = true
            }
            if !final, let prev = rubbedAt, simd_distance(prev, p) < 0.5 { return }
            if let box = renderer.erase(from: rubbedAt ?? p, to: p, radius: radius) { rubbedBoxes.append(box) }
            recorder.erased(at: p, time: time)
            rubbedAt = p
        case .cell:
            guard let cell = renderer.guideCell(at: p) else { return }
            if let last = rubbedCell, last == cell { return }
            if !eraserStepOpen {
                renderer.beginUndoStep(tag: recorder.beginErase(radius: 0, time: time))
                eraserStepOpen = true
            }
            rubbedCell = cell
            if let box = renderer.erase(box: cell) { rubbedBoxes.append(box) }
            recorder.erased(cell: cell, time: time)
        }
    }

    private func rub(_ touch: UITouch, final: Bool = false) {
        rubAt(sheetPoint(touch.preciseLocation(in: self)), time: touch.timestamp, final: final)
    }

    private func syncController() {
        guard let controller else { return }
        let canUndo = renderer?.canUndo ?? false
        let canRedo = renderer?.canRedo ?? false
        let isZoomed = abs(zoom - 1) > 0.01 || pan != .zero
        let canReplay = player == nil && recorder.isReplayable
        if controller.canUndo != canUndo { controller.canUndo = canUndo }
        if controller.canRedo != canRedo { controller.canRedo = canRedo }
        if controller.isZoomed != isZoomed { controller.isZoomed = isZoomed }
        if controller.canReplay != canReplay { controller.canReplay = canReplay }
    }

    // MARK: Playback

    func play(_ recording: InkRecording) {
        guard let renderer, renderer.width > 0, canUseGPU else { return }
        cancelPendingFingerTouch()
        renderer.clear()
        player = InkPlayer(recording: recording)
        playbackPaused = false
        playSimClock = 0
        #if DEBUG
        if let probe {
            playbackSpeed = probe.speed
            print("REPLAYPROBE play ops=\(recording.ops.count) duration=\(player?.duration ?? 0)")
        }
        #endif
        controller?.playLength = player?.duration ?? 0
        syncPlayhead(force: true)
        wake()
    }

    func restart() {
        guard let recording = player?.recording else { return }
        engine.cancel()
        play(recording)
    }

    func setPaused(_ paused: Bool) {
        guard playbackPaused != paused else { return }
        playbackPaused = paused
        syncPlayhead(force: true)
        if !paused {
            lastFrame = 0
            wake(full: false)
        }
    }

    private func syncPlayhead(force: Bool = false) {
        guard let player else { return }
        let finished = player.isFinished && player.clock >= player.duration
        let playing = !playbackPaused && !finished && player.clock < player.duration
        if controller?.isPlaying != playing { controller?.isPlaying = playing }
        let target = min(player.clock, player.duration)
        let atBoundary = force || target <= 0 || player.clock >= player.duration || playbackPaused
        if let controller, (atBoundary && controller.playhead != target) || abs(controller.playhead - target) > 0.005 {
            controller.playhead = target
        }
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
        let rest = restRect
        let fit = max(0.0001, min((rest.width - 2 * pad) / pw, (rest.height - 2 * pad) / ph))
        let size = CGSize(width: pw * fit * zoom, height: ph * fit * zoom)
        return CGRect(x: rest.midX - size.width / 2 + pan.x, y: rest.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    /// The uncovered part of the view, where the sheet lies at rest.
    var restRect: CGRect {
        let i = restInsets
        return CGRect(x: i.leading, y: i.top,
                      width: max(1, bounds.width - i.leading - i.trailing),
                      height: max(1, bounds.height - i.top - i.bottom))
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

    /// Returns how long the sheet takes to get back to rest, 0 when it is there at once.
    @discardableResult
    func resetZoom(animated: Bool) -> CFTimeInterval {
        let zoomed = abs(zoom - 1) > 0.01 || pan != .zero
        guard animated, zoomed, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            zoomBack = nil
            zoom = 1
            pan = .zero
            syncController()
            wake()
            return 0
        }
        zoomBack = (zoom, pan, CACurrentMediaTime())
        wake()
        return Self.zoomBackDuration
    }

    /// Moves the sheet a frame further back to rest.
    private func stepZoomBack(now: CFTimeInterval) {
        guard let back = zoomBack else { return }
        let t = min(1, max(0, (now - back.start) / Self.zoomBackDuration))
        let e = CGFloat(1 - pow(1 - t, 3))
        zoom = back.zoom + (1 - back.zoom) * e
        pan = CGPoint(x: back.pan.x * (1 - e), y: back.pan.y * (1 - e))
        needsFull = true
        lastActivity = now
        lastInput = now
        if t >= 1 {
            zoomBack = nil
            zoom = 1
            pan = .zero
            syncController()
        }
    }

    @objc private func handleUndoTap() {
        guard player == nil, !placing, drawingTouch == nil, pendingFingerTouch == nil, renderer?.canUndo == true else { return }
        undo()
        controller?.onStrokeEnd?()
    }

    @objc private func handleRedoTap() {
        guard player == nil, !placing, drawingTouch == nil, pendingFingerTouch == nil, renderer?.canRedo == true else { return }
        redo()
        controller?.onStrokeEnd?()
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        let point = g.location(in: self)
        if isPlacing {
            // The copybook grows and shrinks about the fingers; the sheet stays put.
            guard g.state == .changed else { return }
            let k = g.scale
            g.scale = 1
            place { center, width, _ in
                center = CGPoint(x: point.x + (center.x - point.x) * k, y: point.y + (center.y - point.y) * k)
                width *= k
            }
            return
        }
        switch g.state {
        case .began:
            // The fingers take the sheet from wherever it was easing back to.
            zoomBack = nil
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
        if isPlacing {
            guard g.state == .changed else { return }
            let d = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            place { center, _, _ in
                center.x += d.x
                center.y += d.y
            }
            return
        }
        switch g.state {
        case .began:
            zoomBack = nil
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
        guard let renderer, renderer.width > 0, !isPlacing else { return }
        if sealHand != nil {
            let hovering = g.state == .began || g.state == .changed
            hoverSeal(at: hovering ? g.location(in: self) : nil)
            return
        }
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

    private func beginInkStroke(for touch: UITouch, first: BrushSample, trailing: [BrushSample] = []) {
        guard let renderer else { return }
        drawingTouch = touch
        renderer.hover.w = 0
        strokeStartLoad = engine.brush.load
        strokeStartPigment = engine.brush.pigment
        strokeStartMetal = engine.brush.metal
        // A dry brush leaves no mark, so there is nothing to undo.
        strokeHasSnapshot = engine.brush.load > 0.003
        if !strokeHasSnapshot { reportDry(for: touch) }
        let seed = Float.random(in: 0...1)
        if strokeHasSnapshot {
            renderer.beginUndoStep(tag: recorder.beginStroke(brush: engine.brush, paper: engine.paper,
                                                             evaporation: renderer.evaporation, seed: seed, first: first))
        }
        renderer.beginStroke()
        engine.begin(first, seed: seed)
        for s in trailing {
            engine.move(s)
            if strokeHasSnapshot { recorder.add(s) }
        }
        wake(full: false)
    }

    private func cancelPendingFingerTouch() {
        pendingFingerCommit?.cancel()
        pendingFingerCommit = nil
        pendingFingerTouch = nil
        pendingFingerSamples.removeAll()
        dropPendingDry()
        if rubber != nil { showCursor(at: nil) }
    }

    private func commitPendingFingerTouch() {
        pendingFingerCommit?.cancel()
        pendingFingerCommit = nil
        guard let touch = pendingFingerTouch, let first = pendingFingerSamples.first, let renderer else {
            pendingFingerTouch = nil
            pendingFingerSamples.removeAll()
            return
        }
        let samples = pendingFingerSamples
        let lastPoint = pendingFingerLastPoint
        pendingFingerTouch = nil
        pendingFingerSamples.removeAll()
        if rubber != nil {
            drawingTouch = touch
            renderer.hover.w = 0
            eraserStepOpen = false
            rubbedAt = nil
            rubbedCell = nil
            for (idx, s) in samples.enumerated() {
                rubAt(s.position, time: s.time, final: idx == samples.count - 1)
            }
            showCursor(at: lastPoint)
            wake(full: false)
        } else {
            beginInkStroke(for: touch, first: first, trailing: Array(samples.dropFirst()))
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Another finger joined a finger stroke or eraser touch: that is a pinch or multi-finger tap, not writing.
        if pendingFingerTouch != nil {
            cancelPendingFingerTouch()
            return
        }
        if let drawingTouch, drawingTouch.type != .pencil { dropPendingDry() }
        guard player == nil, drawingTouch == nil, let renderer, renderer.width > 0 else { return }
        if sealHand != nil {
            // A second finger means a pinch or a slide: the seal is let go of, and nothing printed.
            if (event?.allTouches?.count ?? 1) > 1 {
                sealJob = nil
                placeSeal()
            } else if sealJob == nil, !isPlacing, let touch = touches.first {
                beginSeal(touch)
            }
            return
        }
        if isPlacing {
            // Alone on the sheet, a finger or the pen takes hold of the copybook; two fingers
            // are left to the pinch, the turn and the slide.
            guard holdTouch == nil, (event?.allTouches?.count ?? 1) == 1, let touch = touches.first else { return }
            holdTouch = touch
            holdAt = touch.location(in: self)
            grip = gripFor(holdAt, finger: touch.type != .pencil)
            rawTurn = renderer.copybook?.rotation ?? 0
            return
        }
        guard let touch = touches.first(where: { $0.type == .pencil }) ?? (pencilSeen ? nil : touches.first) else { return }
        if touch.type == .pencil { pencilSeen = true }
        // Fingers only write or erase when they are alone on the sheet; two fingers zoom/undo, three redo.
        if touch.type != .pencil, (event?.allTouches?.count ?? 1) > 1 { return }
        if touch.type != .pencil {
            // Hold a single finger briefly (both brush and rubber) so staggered 2-finger pinch/undo
            // or 3-finger redo taps never open an undo step or wipe the redo stack, while still
            // flushing automatically after 85 ms if the finger rests stationary on the paper.
            pendingFingerCommit?.cancel()
            pendingFingerTouch = touch
            let loc = touch.location(in: self)
            pendingFingerOrigin = loc
            pendingFingerLastPoint = loc
            pendingFingerSamples = [sample(touch)]
            renderer.hover.w = 0
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.pendingFingerTouch === touch else { return }
                self.commitPendingFingerTouch()
            }
            pendingFingerCommit = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.085, execute: work)
            return
        }
        if rubber != nil {
            drawingTouch = touch
            renderer.hover.w = 0
            eraserStepOpen = false
            rubbedAt = nil
            rubbedCell = nil
            rub(touch, final: true)
            showCursor(at: touch.location(in: self))
            wake(full: false)
            return
        }
        beginInkStroke(for: touch, first: sample(touch))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = holdTouch, touches.contains(touch) {
            let p = touch.location(in: self)
            // Joined by a second finger: the gestures have it from here.
            if (event?.allTouches?.count ?? 1) > 1 { holdAt = p } else { drag(to: p) }
            return
        }
        if var job = sealJob, touches.contains(job.touch) {
            job.at = job.touch.location(in: self)
            job.press.feed(job.touch)
            sealJob = job
            wake(full: false)
            return
        }
        if let pTouch = pendingFingerTouch, touches.contains(pTouch) {
            if (event?.allTouches?.count ?? 1) > 1 {
                cancelPendingFingerTouch()
                return
            }
            for t in event?.coalescedTouches(for: pTouch) ?? [pTouch] {
                pendingFingerSamples.append(sample(t))
            }
            let loc = pTouch.location(in: self)
            pendingFingerLastPoint = loc
            let moved = hypot(loc.x - pendingFingerOrigin.x, loc.y - pendingFingerOrigin.y)
            let elapsed = pTouch.timestamp - (pendingFingerSamples.first?.time ?? pTouch.timestamp)
            if moved > 6 || elapsed > 0.085 {
                commitPendingFingerTouch()
            }
            return
        }
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        let began = CACurrentMediaTime()
        defer { Perf.time("touch", since: began) }
        if rubber != nil {
            let list = event?.coalescedTouches(for: touch) ?? [touch]
            for (idx, t) in list.enumerated() { rub(t, final: idx == list.count - 1) }
            showCursor(at: touch.location(in: self))
            wake(full: false)
            return
        }
        for t in event?.coalescedTouches(for: touch) ?? [touch] {
            let s = sample(t)
            engine.move(s)
            if strokeHasSnapshot { recorder.add(s) }
        }
        // Ran dry partway through and still writing.
        if engine.brush.load <= 0.003 {
            // A second finger on the glass means a pinch is on its way, not writing.
            if touch.type != .pencil, (event?.allTouches?.count ?? 1) > 1 { dropPendingDry() } else { reportDry(for: touch) }
        }
        wake(full: false)
    }

    /// When the dry brush was last reported, so a dry stroke does not report every touch.
    private var dryReportedAt: TimeInterval = -.infinity

    private func reportDry() {
        let now = CACurrentMediaTime()
        guard now - dryReportedAt > 0.5 else { return }
        dryReportedAt = now
        controller?.onDry?()
    }

    /// A dry finger stroke waiting to be reported.
    private var pendingDry: DispatchWorkItem?

    /// The pen is reported at once. A finger may only be the first of a pinch, so it is reported
    /// once it has gone on alone for a moment, or lifted without a second finger joining it.
    private func reportDry(for touch: UITouch) {
        if touch.type == .pencil { reportDry(); return }
        guard pendingDry == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingDry = nil
            if self.drawingTouch === touch { self.reportDry() }
        }
        pendingDry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func dropPendingDry() {
        pendingDry?.cancel()
        pendingDry = nil
    }

    /// The finger lifted on its own: it was writing after all.
    private func flushPendingDry() {
        guard pendingDry != nil else { return }
        dropPendingDry()
        reportDry()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = holdTouch, touches.contains(touch) { holdTouch = nil }
        if let job = sealJob, touches.contains(job.touch) {
            endSeal()
            return
        }
        if let pTouch = pendingFingerTouch, touches.contains(pTouch) {
            pendingFingerLastPoint = pTouch.location(in: self)
            if (event?.allTouches?.count ?? 1) <= 1 {
                commitPendingFingerTouch()
            } else {
                cancelPendingFingerTouch()
                return
            }
        }
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        if rubber != nil {
            rub(touch, final: true)
            let didErase = eraserStepOpen
            if didErase { recorder.finish() }
            eraserStepOpen = false
            drawingTouch = nil
            // A finger takes the outline away with it; a hovering pen brings it back.
            showCursor(at: nil)
            syncController()
            if didErase, renderer?.canUndo == true { controller?.onStrokeEnd?() }
            wake(full: false)
            return
        }
        flushPendingDry()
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
        if let touch = holdTouch, touches.contains(touch) { holdTouch = nil }
        if let job = sealJob, touches.contains(job.touch) {
            sealJob = nil
            placeSeal()
            return
        }
        if let pTouch = pendingFingerTouch, touches.contains(pTouch) {
            cancelPendingFingerTouch()
            return
        }
        guard let touch = drawingTouch, touches.contains(touch) else { return }
        if rubber != nil {
            drawingTouch = nil
            showCursor(at: nil)
            if eraserStepOpen {
                recorder.abandon()
                renderer?.abandonStep(now: CACurrentMediaTime())
            }
            eraserStepOpen = false
            snow?.inkChanged()
            syncController()
            wake()
            return
        }
        // A second finger arrived (pinch) or the palm was rejected: take the stroke and its ink back.
        dropPendingDry()
        engine.cancel()
        engine.brush.load = strokeStartLoad
        engine.brush.pigment = strokeStartPigment
        engine.brush.metal = strokeStartMetal
        if strokeHasSnapshot { recorder.abandon() }
        drawingTouch = nil
        if strokeHasSnapshot { renderer?.abandonStep(now: CACurrentMediaTime()) }
        snow?.inkChanged()
        syncController()
        wake()
    }

    // MARK: Rendering

    /// `full` when anything but the brush changed the picture: the whole view is drawn again,
    /// not just where the ink is moving.
    private func wake(full: Bool = true) {
        if full { needsFull = true }
        guard canUseGPU else { return }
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
        guard canUseGPU else {
            isPaused = true
            return
        }
        guard let renderer, renderer.width > 0 else { return }
        let now = CACurrentMediaTime()
        var dt = lastFrame > 0 ? min(0.1, now - lastFrame) : 1.0 / 60.0
        #if DEBUG
        if let probe, player != nil { dt = probe.frameDT(real: dt) }
        #endif
        defer { Perf.time("draw", since: now) }
        lastFrame = now
        stepZoomBack(now: now)
        // The copybook's frame follows it, and the sheet as it is zoomed and slid about.
        if placing { showCopybookFrame() }
        if sealJob != nil {
            stepSeal(dt: dt)
            lastActivity = now
            lastInput = now
        } else if sealHand != nil {
            placeSeal()
        }
        flyStone(dt: dt)

        let uptime = ProcessInfo.processInfo.systemUptime
        if let demo {
            demo.advance(engine: engine, now: uptime)
            lastActivity = now
            if demo.isFinished { self.demo = nil }
        }

        let frozenPlayback = player != nil && playbackPaused
        var stampBounds: (min: SIMD2<Float>, max: SIMD2<Float>)?
        var retiredBoxes: [PaperRenderer.Box] = []
        let mergeStampBounds = { (bounds: (min: SIMD2<Float>, max: SIMD2<Float>)) in
            if let cur = stampBounds {
                stampBounds = (simd_min(cur.min, bounds.min), simd_max(cur.max, bounds.max))
            } else {
                stampBounds = bounds
            }
        }

        let cb: MTLCommandBuffer
        if let player {
            let playerRunning = !playbackPaused && (!player.isFinished || player.clock < player.duration)
            let totalSim = playbackPaused ? 0 : dt * playbackSpeed
            if totalSim > 0 && (playerRunning || renderer.isWet) {
                let maxSlice = 7.0 / 240.0
                let slices = max(1, Int((totalSim / maxSlice).rounded(.up)))
                let sliceDT = totalSim / Double(slices)
                var finalCB: MTLCommandBuffer?
                for s in 0..<slices {
                    playSimClock += sliceDT
                    if !player.isFinished || player.clock < player.duration {
                        let result = player.advance(dt: sliceDT, engine: engine, renderer: renderer, now: playSimClock)
                        rubbedBoxes += result.rubbed
                        if result.cleared { needsFull = true }
                        lastActivity = now
                        lastInput = now
                    }
                    guard let stepCB = renderer.queue.makeCommandBuffer() else { return }
                    if let bounds = engine.withPendingStamps({ pending -> (min: SIMD2<Float>, max: SIMD2<Float>)? in
                        guard !pending.contact.isEmpty || !pending.seep.isEmpty else { return nil }
                        let b = (min: pending.min, max: pending.max)
                        renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: b, into: stepCB, now: playSimClock)
                        return b
                    }) {
                        mergeStampBounds(bounds)
                    }
                    if !Perf.noSim {
                        renderer.encodeSimulation(into: stepCB, dt: sliceDT, now: playSimClock)
                        retiredBoxes += renderer.retiredRects
                    }
                    if s < slices - 1 {
                        stepCB.commit()
                    } else {
                        finalCB = stepCB
                    }
                }
                guard let built = finalCB else { return }
                cb = built
            } else {
                guard let built = renderer.queue.makeCommandBuffer() else { return }
                cb = built
            }
            if now - lastPlayheadSync > 0.1 || playbackPaused || player.clock >= player.duration {
                lastPlayheadSync = now
                syncPlayhead()
            }
        } else {
            if engine.isActive {
                engine.tick(dt: Float(dt), now: uptime)
            }
            guard let built = renderer.queue.makeCommandBuffer() else { return }
            cb = built
            if let bounds = engine.withPendingStamps({ pending -> (min: SIMD2<Float>, max: SIMD2<Float>)? in
                guard !pending.contact.isEmpty || !pending.seep.isEmpty else { return nil }
                let b = (min: pending.min, max: pending.max)
                renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: b, into: cb, now: now)
                return b
            }) {
                mergeStampBounds(bounds)
            }
            if !Perf.noSim {
                renderer.encodeSimulation(into: cb, dt: dt, now: now)
                retiredBoxes += renderer.retiredRects
            }
        }
        if let fallen = self.snow, !fallen.isLive { self.snow = nil }
        let snow = player == nil ? self.snow : nil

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
            if let b = stampBounds {
                boxes.append((Int(b.min.x) - 24, Int(b.min.y) - 24, Int(b.max.x) + 24, Int(b.max.y) + 24))
            }
            boxes += retiredBoxes
            boxes += rubbedBoxes
            // Drying is slow to the eye: 15 to 20 times a second is plenty; skip when playback is paused.
            if !frozenPlayback, frameCount % (preferredFramesPerSecond > 60 ? 6 : 2) == 0, !Perf.noDamp { boxes += renderer.wetRects }
            if renderer.hover != drawnHover {
                for h in [drawnHover, renderer.hover] where h.w > 0 {
                    let cx = Int(h.x * Float(renderer.width)), cy = Int(h.y * Float(renderer.height))
                    let reach = Int(0.15 * Float(renderer.height)) + 4
                    boxes.append((cx - reach, cy - reach, cx + reach, cy + reach))
                }
            }
        }
        drawnHover = renderer.hover
        if let snow {
            // Where the ink changed, the snow looks again at what it lies on. Wet ink creeps,
            // slowly: a few looks a second do.
            if let b = stampBounds { snow.inkChanged((Int(b.min.x) - 24, Int(b.min.y) - 24, Int(b.max.x) + 24, Int(b.max.y) + 24)) }
            for box in rubbedBoxes + retiredBoxes { snow.inkChanged(box) }
            if frameCount % 20 == 0 { for box in renderer.wetRects { snow.inkChanged(box) } }
            let r = sheetRect
            let kx = CGFloat(renderer.width) / max(r.width, 1), ky = CGFloat(renderer.height) / max(r.height, 1)
            snow.advance(dt: dt, now: now,
                         visible: (SIMD2(Float(-r.minX * kx), Float(-r.minY * ky)),
                                   SIMD2(Float((bounds.width - r.minX) * kx), Float((bounds.height - r.minY) * ky))),
                         renderer: renderer, into: cb)
        }
        rubbedBoxes.removeAll(keepingCapacity: true)
        let sx = rect.z / Float(renderer.width), sy = rect.w / Float(renderer.height)
        let scissors: [MTLScissorRect] = boxes.compactMap { b in
            let x0 = max(0, Int((rect.x + Float(b.x0) * sx).rounded(.down)) - 2), y0 = max(0, Int((rect.y + Float(b.y0) * sy).rounded(.down)) - 2)
            let x1 = min(dw, Int((rect.x + Float(b.x1) * sx).rounded(.up)) + 2), y1 = min(dh, Int((rect.y + Float(b.y1) * sy).rounded(.up)) + 2)
            return x1 > x0 && y1 > y0 ? MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil
        }
        // Nothing on screen changed: the simulation still moves on, but there is no picture to
        // draw or present, and what is on screen stays.
        let repainted = needsFull || !scissors.isEmpty
        // The snow is drawn over the kept picture each frame, which itself stays as it was.
        let changed = repainted || snow != nil
        if repainted {
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = cache
            cp.colorAttachments[0].loadAction = needsFull ? .dontCare : .load
            cp.colorAttachments[0].storeAction = .store
            renderer.encodeComposite(into: cb, pass: cp, rect: rect, shadow: true, scissors: needsFull ? nil : scissors)
            #if DEBUG
            if let probe, player != nil { probe.capture(cb: cb, renderer: renderer, cache: cache, rect: rect) }
            #endif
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
            snow?.encode(into: cb, target: drawable.texture, rect: rect)
            cb.present(drawable)
        } else if repainted {
            // No drawable this time: draw it all again on the next frame.
            needsFull = true
        }
        Perf.track("paper", cb)
        #if DEBUG
        if let probe, let player { probe.schedule(cb: cb, clock: player.clock, op: player.opIndex) }
        #endif
        cb.commit()
        #if DEBUG
        if let probe, let player, player.isFinished, player.clock >= player.duration, probe.loopFinished() { restart() }
        #endif

        // Stop the display link once the ink has dried and nothing is moving (or while playback is paused).
        if !frozenPlayback, (engine.isActive || renderer.isWet) { lastActivity = now }
        // Full rate only while the brush is down; drying ink does not need it.
        // Full rate while something is being moved by hand; drying alone gets by on 30.
        var rate = (!frozenPlayback && engine.isActive) || renderer.hover.w > 0 || now - lastInput < 0.3 ? 120 : 30
        if snow != nil {
            // Falling snow keeps the view drawing, at a rate that shows it falling smoothly.
            lastActivity = now
            rate = max(rate, 60)
        }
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

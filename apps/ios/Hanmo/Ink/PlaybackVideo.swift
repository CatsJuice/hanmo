import AVFoundation
import Metal
import UIKit

/// Writes a recording out as a video: the same playback as on screen, but on a sheet of its own
/// and a clock of its own, frame by frame and as fast as the GPU allows.
final class PlaybackVideo: @unchecked Sendable {
    enum Quality: String, CaseIterable, Identifiable {
        case hd = "1080p"
        case uhd = "4K"
        var id: Self { self }
        /// Long side of the picture, in pixels.
        var longSide: Int { self == .hd ? 1920 : 3840 }
    }

    enum Failure: Error { case setup, writing }

    private let recording: InkRecording
    private let artwork: Artwork
    private let speed: Double
    private let quality: Quality
    private let fps: Int32 = 30
    /// The finished sheet stays on screen this long at the end.
    private let hold = 2.0

    private let lock = NSLock()
    private var cancelled = false
    private var bgObserver: NSObjectProtocol?

    init(recording: InkRecording, artwork: Artwork, speed: Double, quality: Quality) {
        self.recording = recording
        self.artwork = artwork
        self.speed = speed
        self.quality = quality
        if !GPULifecycle.isAllowed {
            self.cancelled = true
        }
        self.bgObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.cancel()
        }
    }

    deinit {
        removeObserver()
    }

    private func removeObserver() {
        lock.lock()
        let obs = bgObserver
        bgObserver = nil
        lock.unlock()
        if let obs { NotificationCenter.default.removeObserver(obs) }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        let c = cancelled
        lock.unlock()
        return c || Task.isCancelled || !GPULifecycle.isAllowed
    }

    /// Renders the whole video to `url`. `progress` is called with 0…1 from the rendering thread.
    /// Returns false if it was cancelled.
    func render(to url: URL, progress: @escaping (Double) -> Void) throws -> Bool {
        var succeeded = false
        defer {
            removeObserver()
            if !succeeded { try? FileManager.default.removeItem(at: url) }
        }
        guard !isCancelled else { return false }
        guard let device = MTLCreateSystemDefaultDevice(), !isCancelled, let renderer = PaperRenderer(device: device) else {
            if isCancelled { return false }
            throw Failure.setup
        }

        // The sheet, as the desk lays it out.
        let sim = simulationSize(widthCM: artwork.widthCM, heightCM: artwork.heightCM)
        guard sim.width == recording.width, sim.height == recording.height, speed > 0 else { throw Failure.setup }
        var fit = Double(quality.longSide) / Double(max(sim.width, sim.height))

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

        func makeDimensions(_ scale: Double) -> (sheetW: Int, sheetH: Int, frameW: Int, frameH: Int) {
            let sw = max(2, Int((Double(sim.width) * scale / 2).rounded()) * 2)
            let sh = max(2, Int((Double(sim.height) * scale / 2).rounded()) * 2)
            // Hardware video encoders reject dimensions smaller than 128 px; letterbox/pillarbox narrow scrolls.
            return (sw, sh, max(128, sw), max(128, sh))
        }

        var dims = makeDimensions(fit)
        let hevcSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: dims.frameW,
            AVVideoHeightKey: dims.frameH,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: dims.frameW * dims.frameH * 5,
            ],
        ]

        let settings: [String: Any]
        if quality == .uhd, writer.canApply(outputSettings: hevcSettings, forMediaType: .video) {
            settings = hevcSettings
        } else {
            // H.264 Level 5.2 caps total macroblocks at 36,864 (8,912,896 px) and side at 4,096 px.
            let maxH264Pixels = 8_912_896.0
            let rawPixels = Double(dims.frameW * dims.frameH)
            if rawPixels > maxH264Pixels {
                fit *= (maxH264Pixels / rawPixels).squareRoot() * 0.99
                dims = makeDimensions(fit)
            }
            settings = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: dims.frameW,
                AVVideoHeightKey: dims.frameH,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: dims.frameW * dims.frameH * 6,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ]
        }

        let w = dims.frameW, h = dims.frameH
        let sheetRect = SIMD4<Float>(
            Float(w - dims.sheetW) * 0.5,
            Float(h - dims.sheetH) * 0.5,
            Float(dims.sheetW),
            Float(dims.sheetH)
        )
        let diamond = artwork.couplet?.spec.single == true

        renderer.paper = artwork.paper
        renderer.guide = artwork.guide
        renderer.diamond = diamond
        guard !isCancelled else { return false }
        renderer.resize(width: sim.width, height: sim.height, detail: Float(max(1, fit)))

        let engine = StrokeEngine(brush: BrushState())
        engine.paper = artwork.paper
        engine.pxPerCM = Float(sim.pxPerCM)
        renderer.pxPerCM = Float(sim.pxPerCM)
        if let decor = artwork.printedDecor {
            guard !isCancelled else { return false }
            renderer.setDecorImage(DecorPainter.image(
                decor, widthCM: artwork.widthCM, heightCM: artwork.heightCM,
                layout: artwork.guide.layout(widthCM: artwork.widthCM, heightCM: artwork.heightCM),
                longSide: min(6144, max(dims.sheetW, dims.sheetH)),
                diamond: diamond
            ))
        }
        guard !isCancelled else { return false }
        let player = InkPlayer(recording: recording)

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { throw Failure.setup }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.writing }
        writer.startSession(atSourceTime: .zero)

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let frame = device.makeTexture(descriptor: d) else { throw Failure.setup }

        let frameTime = 1.0 / Double(fps)
        let playFrames = Int((player.duration / speed / frameTime).rounded(.up))
        let total = playFrames + Int(hold / frameTime)
        // Several small steps a frame, as the screen's 120 Hz would take them.
        let substeps = max(1, Int((120 * frameTime * max(1, speed)).rounded(.up)))
        var clock: Double = 0
        let hasMat = diamond || dims.sheetW != w || dims.sheetH != h
        let matColor = hasMat ? MTLClearColor(red: 0.14, green: 0.135, blue: 0.13, alpha: 1)
                              : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        for index in 0..<total {
            if isCancelled {
                writer.cancelWriting()
                return false
            }
            for _ in 0..<substeps {
                if isCancelled {
                    writer.cancelWriting()
                    return false
                }
                let dt = frameTime / Double(substeps)
                let simDT = dt * speed
                clock += simDT
                // The player commits work of its own (a new stroke layer, the rubber), so each
                // step gets its own command buffer, committed in order.
                if !player.isFinished || player.clock < player.duration {
                    _ = player.advance(dt: simDT, engine: engine, renderer: renderer, now: clock)
                }
                if isCancelled {
                    writer.cancelWriting()
                    return false
                }
                guard let step = renderer.queue.makeCommandBuffer() else { throw Failure.writing }
                let pending = engine.takeStamps()
                renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: step, now: clock)
                renderer.encodeSimulation(into: step, dt: simDT, now: clock)
                step.commit()
            }
            if isCancelled {
                writer.cancelWriting()
                return false
            }
            guard let cb = renderer.queue.makeCommandBuffer() else { throw Failure.writing }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = frame
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = matColor
            pass.colorAttachments[0].storeAction = .store
            renderer.encodeComposite(into: cb, pass: pass, rect: sheetRect, shadow: hasMat)
            cb.commit()
            cb.waitUntilCompleted()

            while !input.isReadyForMoreMediaData {
                if isCancelled { break }
                Thread.sleep(forTimeInterval: 0.002)
            }
            if isCancelled {
                writer.cancelWriting()
                return false
            }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Failure.writing }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.writing }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                frame.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps)) else {
                throw writer.error ?? Failure.writing
            }
            if index % 5 == 0 { progress(Double(index + 1) / Double(total)) }
        }

        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if isCancelled { return false }
        guard writer.status == .completed else { throw writer.error ?? Failure.writing }
        succeeded = true
        progress(1)
        return true
    }
}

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

    init(recording: InkRecording, artwork: Artwork, speed: Double, quality: Quality) {
        self.recording = recording
        self.artwork = artwork
        self.speed = speed
        self.quality = quality
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Renders the whole video to `url`. `progress` is called with 0…1 from the rendering thread.
    /// Returns false if it was cancelled.
    func render(to url: URL, progress: @escaping (Double) -> Void) throws -> Bool {
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = PaperRenderer(device: device) else { throw Failure.setup }

        // The sheet, as the desk lays it out.
        let sim = simulationSize(widthCM: artwork.widthCM, heightCM: artwork.heightCM)
        guard sim.width == recording.width, sim.height == recording.height else { throw Failure.setup }
        let fit = Double(quality.longSide) / Double(max(sim.width, sim.height))
        // Even sizes, which the encoder wants.
        let w = Int((Double(sim.width) * fit / 2).rounded()) * 2
        let h = Int((Double(sim.height) * fit / 2).rounded()) * 2
        renderer.paper = artwork.paper
        renderer.guide = artwork.guide
        renderer.resize(width: sim.width, height: sim.height, detail: Float(max(1, fit)))

        let engine = StrokeEngine(brush: BrushState())
        engine.paper = artwork.paper
        engine.pxPerCM = Float(sim.pxPerCM)
        renderer.pxPerCM = Float(sim.pxPerCM)
        let player = InkPlayer(recording: recording)

        // Output.
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: w * h * 6,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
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

        for index in 0..<total {
            if isCancelled {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                return false
            }
            for _ in 0..<substeps {
                let dt = frameTime / Double(substeps)
                clock += dt
                // The player commits work of its own (a new stroke layer, the rubber), so each
                // step gets its own command buffer, committed in order.
                if !player.isFinished || player.clock < player.duration {
                    _ = player.advance(dt: dt * speed, engine: engine, renderer: renderer, now: clock)
                }
                guard let step = renderer.queue.makeCommandBuffer() else { throw Failure.writing }
                let pending = engine.takeStamps()
                renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: step, now: clock)
                renderer.encodeSimulation(into: step, dt: dt, now: clock)
                step.commit()
            }
            guard let cb = renderer.queue.makeCommandBuffer() else { throw Failure.writing }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = frame
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            renderer.encodeComposite(into: cb, pass: pass, rect: SIMD4(0, 0, Float(w), Float(h)), shadow: false)
            cb.commit()
            cb.waitUntilCompleted()

            while !input.isReadyForMoreMediaData {
                if isCancelled { break }
                Thread.sleep(forTimeInterval: 0.002)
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
        guard writer.status == .completed else { throw writer.error ?? Failure.writing }
        progress(1)
        return true
    }
}

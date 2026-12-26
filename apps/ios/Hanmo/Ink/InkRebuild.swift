import Metal
import UIKit

/// Writes a recording onto a blank sheet of its own, off screen and as fast as the GPU allows,
/// and hands back the settled ink. This is how the sample works get their ink: only the
/// recordings come with the app, and the ink is written the first time a sample is opened.
enum InkRebuild {
    struct Result {
        var ink: Data
        var fine: Data?
        var width: Int
        var height: Int
        var renderer: PaperRenderer
    }

    /// `detail` is the display layer's resolution over the simulation's, as `PaperRenderer.resize`
    /// takes it. `progress` is told how far along it is, 0…1, now and then.
    static func run(_ recording: InkRecording, paper: PaperKind, guide: GuideConfig, widthCM: Double, heightCM: Double,
                    detail: Float, progress: ((Double) -> Void)? = nil) -> Result? {
        let size = simulationSize(widthCM: widthCM, heightCM: heightCM)
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = PaperRenderer(device: device) else { return nil }
        renderer.paper = paper
        renderer.guide = guide
        renderer.resize(width: size.width, height: size.height, detail: detail)
        let engine = StrokeEngine(brush: BrushState())
        engine.paper = paper
        engine.pxPerCM = Float(size.pxPerCM)
        renderer.pxPerCM = Float(size.pxPerCM)
        let player = InkPlayer(recording: recording)
        var clock: Double = 0
        var frames = 0
        func step(_ dt: Double) {
            if !player.isFinished || player.clock < player.duration {
                _ = player.advance(dt: dt, engine: engine, renderer: renderer, now: clock)
            }
            guard let cb = renderer.queue.makeCommandBuffer() else { return }
            let pending = engine.takeStamps()
            renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: clock)
            renderer.encodeSimulation(into: cb, dt: dt, now: clock)
            cb.commit()
            frames += 1
            // Keep the GPU from running too far ahead of the CPU.
            if frames % 30 == 0 { cb.waitUntilCompleted() }
            clock += dt
        }
        // Drying takes the last fifth of the bar.
        while !player.isFinished || player.clock < player.duration {
            step(1.0 / 120.0)
            if frames % 120 == 0 { progress?(0.8 * player.clock / max(player.duration, 0.01)) }
        }
        // Let every last drop settle and dry (step <= 1/30s so capillary steps are never dropped).
        let dryDT = 1.0 / 30.0
        var waited = 0.0
        while renderer.isWet, waited < 150 {
            step(dryDT)
            waited += dryDT
            if frames % 60 == 0 { progress?(0.8 + 0.2 * min(1, waited / 30)) }
        }
        guard let ink = renderer.inkData() else { return nil }
        progress?(1)
        return Result(ink: ink, fine: renderer.fineData(), width: renderer.width, height: renderer.height, renderer: renderer)
    }
}

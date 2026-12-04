import Foundation
import Metal
import QuartzCore

/// Frame and GPU-time counters, printed once a second. Launch with `-perf`.
final class Perf {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-perf")
    // Switches for taking the frame apart when measuring.
    static let noSim = ProcessInfo.processInfo.arguments.contains("-perfNoSim")
    static let noDamp = ProcessInfo.processInfo.arguments.contains("-perfNoDamp")
    static let noFine = ProcessInfo.processInfo.arguments.contains("-perfNoFine")
    static let awake = ProcessInfo.processInfo.arguments.contains("-perfAwake")
    // A jolt every few seconds in place of the motion sensors, which the simulator lacks.
    static let sway = ProcessInfo.processInfo.arguments.contains("-perfSway")
    // Switches for what the system's compositor has to do with the canvas: plain fills in place
    // of glass and materials over it, and a canvas layer nothing shows through.
    static let noGlass = ProcessInfo.processInfo.arguments.contains("-perfNoGlass")
    static let opaque = ProcessInfo.processInfo.arguments.contains("-perfOpaque")
    // The ink stepped 240 times a second, as it used to be, instead of 120.
    static let step240 = ProcessInfo.processInfo.arguments.contains("-perfStep240")
    private static let lock = NSLock()
    private static var frames: [String: Int] = [:]
    private static var gpu: [String: Double] = [:]
    private static var last = CFAbsoluteTimeGetCurrent()
    private static var lastCPU = cpuSeconds()

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private static var cpuTime: [String: Double] = [:]
    private static var woke: CFTimeInterval = 0

    /// Measures how long the main run loop is busy between waits.
    static func watchMainThread() {
        guard enabled else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, activity in
            if activity == .afterWaiting {
                woke = CACurrentMediaTime()
            } else if activity == .beforeWaiting, woke > 0 {
                time("main", since: woke)
                woke = 0
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Adds main-thread time spent on `name`.
    static func time(_ name: String, since start: CFTimeInterval) {
        guard enabled else { return }
        lock.lock()
        cpuTime[name, default: 0] += CACurrentMediaTime() - start
        lock.unlock()
    }

    /// Counts a frame of `name` and adds the GPU time its command buffer takes.
    static func track(_ name: String, _ cb: MTLCommandBuffer) {
        guard enabled else { return }
        cb.addCompletedHandler { done in
            lock.lock()
            defer { lock.unlock() }
            frames[name, default: 0] += 1
            gpu[name, default: 0] += done.gpuEndTime - done.gpuStartTime
            let now = CFAbsoluteTimeGetCurrent()
            guard now - last >= 1 else { return }
            let cpu = cpuSeconds()
            var line = String(format: "PERF cpu %3.0f%%", (cpu - lastCPU) / (now - last) * 100)
            var total = 0.0
            for key in frames.keys.sorted() {
                let n = frames[key] ?? 0, g = gpu[key] ?? 0
                total += g
                line += String(format: " | %@ %dfps %.2fms", key, n, n > 0 ? g / Double(n) * 1000 : 0)
            }
            line += String(format: " | gpu busy %.0f%%", total / (now - last) * 100)
            for key in cpuTime.keys.sorted() {
                line += String(format: " | %@ %.0f%%", key, (cpuTime[key] ?? 0) / (now - last) * 100)
            }
            cpuTime = [:]
            print(line)
            frames = [:]
            gpu = [:]
            last = now
            lastCPU = cpu
        }
    }
}

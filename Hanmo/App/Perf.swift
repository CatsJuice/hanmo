import Foundation
import Metal

/// Frame and GPU-time counters, printed once a second. Launch with `-perf`.
final class Perf {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-perf")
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
            print(line)
            frames = [:]
            gpu = [:]
            last = now
            lastCPU = cpu
        }
    }
}

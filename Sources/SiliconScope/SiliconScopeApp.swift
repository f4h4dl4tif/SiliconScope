import SiliconScopeCore
import SwiftUI

@main
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--probe") {
            Probe.run()
        } else if args.contains("--headless") {
            // Engine + store with no UI; for measuring sampler overhead.
            let engine = MetricsEngine()
            engine.start()
            dispatchMain()
        } else if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            RenderMode.run(outputDirectory: URL(fileURLWithPath: args[i + 1]))
        } else {
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                let delegate = AppDelegate()
                app.delegate = delegate
                app.setActivationPolicy(.accessory)
                withExtendedLifetime(delegate) { app.run() }
            }
        }
    }
}

/// `SiliconScope --probe` prints a few samples to stdout and exits.
/// Handy for verifying sampler output without the UI.
enum Probe {
    static func run() {
        let engine = MetricsEngine()
        let ticks = Counter()
        engine.onUpdate = { update in
            let s = update.system
            func w(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "-" }
            let power = s.power.map { "system \(w($0.system))W (cpu \(w($0.cpu)) gpu \(w($0.gpu)) ane \(w($0.ane)) dram \(w($0.dram)))" } ?? "n/a"
            print(String(format: "cpu %.1f%% (P %.1f%% E %.1f%%, %d cores) gpu %@ mem %.1f/%.1f GB pressure %@ swap %.2f GB power %@ thermal %d",
                         s.cpu.total * 100, s.cpu.performance * 100, s.cpu.efficiency * 100, s.cpu.perCore.count,
                         s.gpu.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a",
                         Double(s.memory.used) / 1_073_741_824, Double(s.memory.total) / 1_073_741_824,
                         s.memory.pressure.label, Double(s.memory.swapUsed) / 1_073_741_824, power, s.thermal.rawValue))
            if let procs = update.processes {
                print("  processes sampled: \(procs.count); with GPU data: \(procs.filter { $0.gpu != nil }.count)")
                for p in procs.prefix(5) {
                    print(String(format: "  %-28@ cpu %6.1f%%  mem %8.1f MB  %.3f W  gpu %@  wakeups %.0f/s",
                                 p.name as NSString, p.cpu, Double(p.memory) / 1_048_576, p.powerWatts,
                                 p.gpu.map { String(format: "%.1f%%", $0 * 100) } ?? "-", p.wakeupsPerSecond))
                }
            }
            if ticks.increment() >= 11 { exit(0) }
        }
        engine.start()
        dispatchMain()
    }
}

private final class Counter: @unchecked Sendable {
    private var value = 0
    func increment() -> Int { value += 1; return value }   // only called on the sampler queue
}

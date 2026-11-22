import Foundation
import IOKit

/// GPU utilisation from the IOAccelerator's `PerformanceStatistics`, plus per-process
/// GPU time from the accelerator's user clients (best effort).
final class GPUSampler {
    private var previousGPUTime: [Int32: UInt64] = [:]   // pid → accumulated ns
    private var previousTimestamp: UInt64 = 0

    /// 0…1, or nil when no accelerator reports utilisation.
    func utilization() -> Double? {
        var result: Double?
        IORegistry.forEachService(matching: "IOAccelerator") { entry in
            guard result == nil,
                  let stats = IORegistry.property(entry, "PerformanceStatistics") as? [String: Any] else { return }
            if let value = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber {
                result = min(1, max(0, value.doubleValue / 100))
            }
        }
        return result
    }

    /// Fraction of GPU time each pid consumed since the previous call.
    func perProcessUsage() -> [Int32: Double] {
        var current: [Int32: UInt64] = [:]
        IORegistry.forEachService(matching: "IOAccelerator") { accelerator in
            IORegistry.forEachChild(of: accelerator) { client in
                guard let creator = IORegistry.property(client, "IOUserClientCreator") as? String,
                      let pid = GPUSampler.parsePID(creator) else { return }
                guard let usage = IORegistry.property(client, "AppUsage") as? [[String: Any]] else { return }
                let ns = usage.reduce(UInt64(0)) { sum, item in
                    sum + ((item["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0)
                }
                current[pid, default: 0] += ns
            }
        }

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { previousGPUTime = current; previousTimestamp = now }
        guard previousTimestamp > 0, now > previousTimestamp else { return [:] }
        let elapsed = Double(now - previousTimestamp)

        var fractions: [Int32: Double] = [:]
        for (pid, ns) in current {
            guard let before = previousGPUTime[pid], ns >= before else { continue }
            let fraction = Double(ns - before) / elapsed
            if fraction > 0 { fractions[pid] = min(1, fraction) }
        }
        return fractions
    }

    /// "pid 1234, WindowServer" → 1234
    private static func parsePID(_ creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return Int32(digits)
    }
}

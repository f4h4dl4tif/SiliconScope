import Darwin
import Foundation

/// Per-process CPU, memory, energy, and wakeups via `proc_pid_rusage(RUSAGE_INFO_V6)`.
/// Processes owned by other users (e.g. root daemons) return EPERM and are skipped.
final class ProcessSampler {
    private struct Previous {
        var startTime: UInt64
        var cpuTicks: UInt64
        var energyNJ: UInt64
        var wakeups: UInt64
    }

    private struct Identity {
        var startTime: UInt64
        var name: String
        var bundleID: String?
    }

    private var previous: [Int32: Previous] = [:]
    private var identities: [Int32: Identity] = [:]
    private var previousTime: UInt64 = 0

    func sample(gpuUsage: [Int32: Double]) -> [ProcessSample] {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsedNanos = previousTime > 0 && now > previousTime ? Double(now - previousTime) : 0
        previousTime = now

        var next: [Int32: Previous] = [:]
        var results: [ProcessSample] = []

        for pid in Self.allPIDs() where pid > 0 {
            var info = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard ok == 0 else { continue }

            let cpuTicks = info.ri_user_time + info.ri_system_time
            let wakeups = info.ri_pkg_idle_wkups + info.ri_interrupt_wkups
            let current = Previous(startTime: info.ri_proc_start_abstime, cpuTicks: cpuTicks,
                                   energyNJ: info.ri_energy_nj, wakeups: wakeups)
            next[pid] = current

            // Need a previous sample of the *same* process (pids get reused).
            guard elapsedNanos > 0, let before = previous[pid], before.startTime == current.startTime else { continue }

            let cpuNanos = Double(cpuTicks &- before.cpuTicks) * MachTime.ticksToNanos
            let cpuPercent = cpuNanos / elapsedNanos * 100
            let watts = Double(info.ri_energy_nj &- before.energyNJ) / elapsedNanos   // nJ/ns == W
            let wakeupRate = Double(wakeups &- before.wakeups) / (elapsedNanos / 1e9)
            let identity = identity(for: pid, startTime: current.startTime)

            results.append(ProcessSample(
                pid: pid, name: identity.name, bundleID: identity.bundleID,
                cpu: max(0, cpuPercent), memory: info.ri_phys_footprint,
                powerWatts: max(0, watts), gpu: gpuUsage[pid],
                wakeupsPerSecond: max(0, wakeupRate)))
        }

        previous = next
        identities = identities.filter { next[$0.key] != nil }
        return results
    }

    // MARK: Helpers

    private static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<Int32>.size))
        }
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    private func identity(for pid: Int32, startTime: UInt64) -> Identity {
        if let cached = identities[pid], cached.startTime == startTime { return cached }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = pathLength > 0 ? String(cString: pathBuffer) : ""

        var name = path.isEmpty ? "" : (path as NSString).lastPathComponent
        var bundleID: String?
        // Executables inside an .app → use the bundle's display name and identifier.
        if let range = path.range(of: ".app/Contents/MacOS/", options: .backwards) {
            let bundlePath = String(path[..<range.lowerBound]) + ".app"
            if let bundle = Bundle(path: bundlePath) {
                bundleID = bundle.bundleIdentifier
                let display = (bundle.localizedInfoDictionary?["CFBundleDisplayName"]
                    ?? bundle.infoDictionary?["CFBundleDisplayName"]
                    ?? bundle.infoDictionary?["CFBundleName"]) as? String
                if let display, !display.isEmpty { name = display }
            }
        }
        if name.isEmpty {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            name = String(cString: nameBuffer)
        }
        if name.isEmpty { name = "pid \(pid)" }

        let identity = Identity(startTime: startTime, name: name, bundleID: bundleID)
        identities[pid] = identity
        return identity
    }
}

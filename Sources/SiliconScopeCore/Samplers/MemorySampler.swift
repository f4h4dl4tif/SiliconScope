import Darwin
import Foundation

/// System memory using the same formula Activity Monitor uses for "Memory Used".
final class MemorySampler {
    private let total: UInt64 = Sysctl.uint64("hw.memsize") ?? 0
    private let pageSize: UInt64 = {
        var size: vm_size_t = 0
        host_page_size(mach_host_self(), &size)
        return UInt64(size)
    }()

    func sample() -> MemorySample {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        var app: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0, cached: UInt64 = 0
        if result == KERN_SUCCESS {
            let internalPages = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            app = (internalPages > purgeable ? internalPages - purgeable : 0) * pageSize
            wired = UInt64(stats.wire_count) * pageSize
            compressed = UInt64(stats.compressor_page_count) * pageSize
            cached = (purgeable + UInt64(stats.external_page_count)) * pageSize
        }

        let swap = Sysctl.swapUsage()
        let rawPressure = Sysctl.int("kern.memorystatus_vm_pressure_level") ?? 1
        return MemorySample(
            total: total,
            used: min(total, app + wired + compressed),
            app: app, wired: wired, compressed: compressed, cached: cached,
            swapUsed: swap.map { UInt64($0.xsu_used) } ?? 0,
            swapTotal: swap.map { UInt64($0.xsu_total) } ?? 0,
            pressure: MemoryPressure(rawValue: rawPressure) ?? .normal)
    }
}

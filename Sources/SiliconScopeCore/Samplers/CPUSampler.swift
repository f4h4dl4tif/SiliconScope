import Darwin
import Foundation
import IOKit

/// Per-core CPU utilisation from `host_processor_info`, split into P and E clusters.
final class CPUSampler {
    private var previous: [(busy: UInt64, total: UInt64)] = []
    private let coreKinds: [CoreKind]

    init() {
        coreKinds = CPUSampler.detectCoreKinds()
    }

    func sample() -> CPUSample {
        var cpuCount: natural_t = 0
        var infoArray: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &infoArray, &infoCount)
        guard result == KERN_SUCCESS, let info = infoArray else {
            return CPUSample(total: 0, performance: 0, efficiency: 0, perCore: [], coreKinds: [])
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }

        var current: [(busy: UInt64, total: UInt64)] = []
        current.reserveCapacity(Int(cpuCount))
        for core in 0..<Int(cpuCount) {
            let base = core * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            current.append((user + system + nice, user + system + nice + idle))
        }

        var perCore = [Double](repeating: 0, count: current.count)
        if previous.count == current.count {
            for i in current.indices {
                // Tick counters are 32-bit and wrap; &- handles that.
                let busy = Double(UInt32(truncatingIfNeeded: current[i].busy &- previous[i].busy))
                let total = Double(UInt32(truncatingIfNeeded: current[i].total &- previous[i].total))
                perCore[i] = total > 0 ? min(1, busy / total) : 0
            }
        }
        previous = current

        let kinds = coreKinds.count == perCore.count
            ? coreKinds
            : CPUSampler.fallbackKinds(count: perCore.count)
        func mean(_ kind: CoreKind) -> Double {
            let values = zip(perCore, kinds).filter { $0.1 == kind }.map(\.0)
            return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
        }
        let total = perCore.isEmpty ? 0 : perCore.reduce(0, +) / Double(perCore.count)
        return CPUSample(total: total, performance: mean(.performance), efficiency: mean(.efficiency),
                         perCore: perCore, coreKinds: kinds)
    }

    // MARK: Core topology

    /// Reads `cluster-type` ("E"/"P") for each logical CPU from the device tree.
    private static func detectCoreKinds() -> [CoreKind] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }

        var byID: [Int: CoreKind] = [:]
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        while case let cpu = IOIteratorNext(iterator), cpu != 0 {
            defer { IOObjectRelease(cpu) }
            guard let typeData = IORegistry.property(cpu, "cluster-type") as? Data,
                  let first = typeData.first else { continue }
            var logicalID = byID.count
            if let idData = IORegistry.property(cpu, "logical-cpu-id") as? Data, idData.count >= 4 {
                logicalID = Int(idData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            }
            byID[logicalID] = (first == UInt8(ascii: "E")) ? .efficiency : .performance
        }
        guard !byID.isEmpty, byID.keys.sorted() == Array(0..<byID.count) else { return [] }
        return (0..<byID.count).map { byID[$0]! }
    }

    /// Fallback when the device tree isn't readable: E cores are numbered first on Apple Silicon.
    private static func fallbackKinds(count: Int) -> [CoreKind] {
        let eCount = Sysctl.int("hw.perflevel1.logicalcpu") ?? 0
        return (0..<count).map { $0 < eCount ? .efficiency : .performance }
    }
}

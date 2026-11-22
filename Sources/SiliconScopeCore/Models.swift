import Foundation

/// Memory pressure as reported by `kern.memorystatus_vm_pressure_level`.
public enum MemoryPressure: Int, Sendable, Codable, CaseIterable {
    case normal = 1, warning = 2, critical = 4

    public var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

public struct CPUSample: Sendable {
    public var total: Double          // 0…1
    public var performance: Double    // 0…1, P-cluster mean
    public var efficiency: Double     // 0…1, E-cluster mean
    public var perCore: [Double]      // 0…1
    public var coreKinds: [CoreKind]  // parallel to perCore
}

public enum CoreKind: Sendable { case performance, efficiency }

public struct MemorySample: Sendable {
    public var total: UInt64
    public var used: UInt64           // app + wired + compressed (Activity Monitor "Memory Used")
    public var app: UInt64
    public var wired: UInt64
    public var compressed: UInt64
    public var cached: UInt64         // purgeable + file-backed
    public var swapUsed: UInt64
    public var swapTotal: UInt64
    public var pressure: MemoryPressure

    public var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

/// Power in watts. Every field is optional because availability depends on the chip and macOS version:
/// on macOS 27, IOReport only exposes the GPU rail to unprivileged processes, while the SMC still
/// reports whole-system power. Rails that never update are reported as nil rather than 0.
public struct PowerSample: Sendable {
    public var system: Double?        // whole machine, SMC "PSTR"
    public var cpu: Double?
    public var gpu: Double?
    public var ane: Double?
    public var dram: Double?

    public init(system: Double? = nil, cpu: Double? = nil, gpu: Double? = nil, ane: Double? = nil, dram: Double? = nil) {
        self.system = system; self.cpu = cpu; self.gpu = gpu; self.ane = ane; self.dram = dram
    }

    /// Best available total: system power if known, else the sum of live rails.
    public var total: Double? {
        if let system { return system }
        let rails = [cpu, gpu, ane, dram].compactMap { $0 }
        return rails.isEmpty ? nil : rails.reduce(0, +)
    }

    public var isEmpty: Bool { system == nil && cpu == nil && gpu == nil && ane == nil && dram == nil }
}

public struct ProcessSample: Sendable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public var cpu: Double            // % of one core (may exceed 100)
    public var memory: UInt64         // phys_footprint
    public var powerWatts: Double     // attributed estimate
    public var gpu: Double?           // 0…1
    public var wakeupsPerSecond: Double
}

/// One tick of system-wide metrics.
public struct SystemSample: Sendable {
    public var timestamp: Date
    public var cpu: CPUSample
    public var memory: MemorySample
    public var gpu: Double?           // 0…1, nil if unavailable
    public var power: PowerSample?    // nil if IOReport unavailable
    public var thermal: ProcessInfo.ThermalState
}

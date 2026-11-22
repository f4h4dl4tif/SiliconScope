import Foundation

/// Small JSON document the app writes every few seconds and the widget reads.
/// Kept dependency-free so the sandboxed widget extension can link it.
public struct WidgetSnapshot: Codable, Sendable {
    public var timestamp: Date
    public var cpu: Double            // 0…1
    public var gpu: Double?           // 0…1
    public var memoryUsed: UInt64     // bytes
    public var memoryTotal: UInt64    // bytes
    public var pressure: Int          // 1 normal · 2 warning · 4 critical
    public var powerWatts: Double?    // CPU+GPU+ANE+DRAM
    public var thermal: Int           // ProcessInfo.ThermalState rawValue
    /// Last hour, one point per minute (oldest first).
    public var cpuHistory: [Double]
    public var powerHistory: [Double]

    public init(timestamp: Date, cpu: Double, gpu: Double?, memoryUsed: UInt64, memoryTotal: UInt64,
                pressure: Int, powerWatts: Double?, thermal: Int, cpuHistory: [Double], powerHistory: [Double]) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.gpu = gpu
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.pressure = pressure
        self.powerWatts = powerWatts
        self.thermal = thermal
        self.cpuHistory = cpuHistory
        self.powerHistory = powerHistory
    }

    public var memoryFraction: Double {
        memoryTotal == 0 ? 0 : Double(memoryUsed) / Double(memoryTotal)
    }

    public static let placeholder = WidgetSnapshot(
        timestamp: Date(), cpu: 0.18, gpu: 0.07, memoryUsed: 11 << 30, memoryTotal: 16 << 30,
        pressure: 1, powerWatts: 4.2, thermal: 0,
        cpuHistory: (0..<60).map { 0.15 + 0.1 * sin(Double($0) / 6) },
        powerHistory: (0..<60).map { 4 + 2 * sin(Double($0) / 8) })
}

public enum SharedPaths {
    /// The user's real home directory, even when called from inside the sandboxed widget
    /// (where `NSHomeDirectory()` points at the container).
    public static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    public static var supportDirectory: URL {
        realHome.appendingPathComponent("Library/Application Support/SiliconScope", isDirectory: true)
    }

    public static var database: URL { supportDirectory.appendingPathComponent("history.sqlite") }
    public static var widgetSnapshot: URL { supportDirectory.appendingPathComponent("widget-snapshot.json") }

    public static func readSnapshot() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: widgetSnapshot) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    public static func writeSnapshot(_ snapshot: WidgetSnapshot) throws {
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(snapshot).write(to: widgetSnapshot, options: .atomic)
    }
}

import Foundation
import SiliconScopeShared

/// Owns all samplers and drives the 1 Hz tick on a private serial queue.
///
/// Cadence (see docs/SPEC.md §5.1):
/// - system metrics sampled every 1 s, persisted every 2 s (average of 2 samples)
/// - processes sampled every 5 s, persisted every 10 s (top-N union)
/// - widget snapshot every 5 s; retention pruning hourly
public final class MetricsEngine: @unchecked Sendable {
    public struct Update: Sendable {
        public var system: SystemSample
        /// Present on ticks where processes were sampled (every 5 s), sorted by CPU.
        public var processes: [ProcessSample]?
    }

    public let store: HistoryStore?
    public var onUpdate: (@Sendable (Update) -> Void)?
    /// Called after the widget snapshot is written, so the app can ask WidgetKit to reload (throttled by the app).
    public var onSnapshotWritten: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "dev.siliconscope.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?

    // Samplers — only touched on `queue`.
    private let cpu = CPUSampler()
    private let memory = MemorySampler()
    private let gpu = GPUSampler()
    private let power = PowerSampler()
    private let processes = ProcessSampler()

    /// Debug switches for profiling, e.g. SILICONSCOPE_SKIP=processes,gpuproc,power,gpu,store
    private let skip = Set((ProcessInfo.processInfo.environment["SILICONSCOPE_SKIP"] ?? "").split(separator: ",").map(String.init))

    private var tick = 0
    /// Seconds between process scans (≈500 proc_pid_rusage calls each). 10 s matches the persistence cadence;
    /// the app lowers it to 5 s while the live process list is on screen.
    private var processInterval = 10
    private var pendingSystem: [SystemSample] = []
    private var minuteBuckets: [(minute: Int, cpu: Double, power: Double, count: Int)] = []
    private var lastPrune = Date.distantPast

    public init() {
        do {
            store = try HistoryStore()
        } catch {
            NSLog("SiliconScope: history store unavailable: \(error)")
            store = nil
        }
    }

    public var powerAvailable: Bool { power != nil }

    public func start() {
        queue.async { [self] in
            // Prime delta-based samplers so the first real tick has a baseline.
            _ = cpu.sample(); _ = power?.sample(); _ = gpu.perProcessUsage(); _ = processes.sample(gpuUsage: [:])
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.step() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Sets how often processes are sampled: 5 s when a live process list is visible, 10 s otherwise.
    public func setLiveProcessList(_ visible: Bool) {
        queue.async { [self] in processInterval = visible ? 5 : 10 }
    }

    public func stop() {
        queue.sync { timer?.cancel(); timer = nil }
    }

    // MARK: Tick

    private func step() {
        tick += 1
        let now = Date()
        let system = SystemSample(
            timestamp: now,
            cpu: cpu.sample(),
            memory: memory.sample(),
            gpu: skip.contains("gpu") ? nil : gpu.utilization(),
            power: skip.contains("power") ? nil : power?.sample(),
            thermal: ProcessInfo.processInfo.thermalState)

        var processList: [ProcessSample]?
        if tick % processInterval == 0, !skip.contains("processes") {
            let gpuUsage = skip.contains("gpuproc") ? [:] : gpu.perProcessUsage()
            processList = processes.sample(gpuUsage: gpuUsage).sorted { $0.cpu > $1.cpu }
        }

        onUpdate?(Update(system: system, processes: processList))
        persist(system: system, processes: processList, now: now)
        updateMinuteBuckets(system)
        if tick % 5 == 0 { writeSnapshot(system) }
    }

    private func persist(system: SystemSample, processes processList: [ProcessSample]?, now: Date) {
        guard let store, !skip.contains("store") else { return }
        pendingSystem.append(system)
        if pendingSystem.count >= 2 {
            let averaged = Self.average(pendingSystem)
            pendingSystem.removeAll(keepingCapacity: true)
            try? store.insert(averaged)
        }
        if tick % 10 == 0, let processList {
            try? store.insert(Self.topUnion(processList), at: now)
        }
        if now.timeIntervalSince(lastPrune) > 3600 {
            lastPrune = now
            try? store.prune(now: now)
        }
    }

    /// Top 20 by CPU ∪ top 10 by memory ∪ top 10 by power.
    static func topUnion(_ list: [ProcessSample]) -> [ProcessSample] {
        var chosen: [Int32: ProcessSample] = [:]
        for p in list.sorted(by: { $0.cpu > $1.cpu }).prefix(20) { chosen[p.pid] = p }
        for p in list.sorted(by: { $0.memory > $1.memory }).prefix(10) { chosen[p.pid] = p }
        for p in list.sorted(by: { $0.powerWatts > $1.powerWatts }).prefix(10) { chosen[p.pid] = p }
        return Array(chosen.values)
    }

    public static func average(_ samples: [SystemSample]) -> SystemSample {
        guard var result = samples.last else { fatalError("average of empty list") }
        let n = Double(samples.count)
        func avg(_ f: (SystemSample) -> Double) -> Double { samples.map(f).reduce(0, +) / n }
        result.cpu.total = avg { $0.cpu.total }
        result.cpu.performance = avg { $0.cpu.performance }
        result.cpu.efficiency = avg { $0.cpu.efficiency }
        let gpus = samples.compactMap(\.gpu)
        result.gpu = gpus.isEmpty ? nil : gpus.reduce(0, +) / Double(gpus.count)
        let powers = samples.compactMap(\.power)
        if !powers.isEmpty {
            func mean(_ f: (PowerSample) -> Double?) -> Double? {
                let values = powers.compactMap(f)
                return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            }
            result.power = PowerSample(system: mean(\.system), cpu: mean(\.cpu), gpu: mean(\.gpu),
                                       ane: mean(\.ane), dram: mean(\.dram))
        }
        result.memory.pressure = samples.map(\.memory.pressure).max { $0.rawValue < $1.rawValue } ?? .normal
        return result
    }

    // MARK: Widget snapshot

    private func updateMinuteBuckets(_ s: SystemSample) {
        let minute = Int(s.timestamp.timeIntervalSince1970 / 60)
        let watts = s.power?.total ?? 0
        if let last = minuteBuckets.last, last.minute == minute {
            minuteBuckets[minuteBuckets.count - 1] = (minute, last.cpu + s.cpu.total, last.power + watts, last.count + 1)
        } else {
            minuteBuckets.append((minute, s.cpu.total, watts, 1))
            minuteBuckets.removeAll { $0.minute <= minute - 60 }
        }
    }

    private func writeSnapshot(_ s: SystemSample) {
        let snapshot = WidgetSnapshot(
            timestamp: s.timestamp, cpu: s.cpu.total, gpu: s.gpu,
            memoryUsed: s.memory.used, memoryTotal: s.memory.total, pressure: s.memory.pressure.rawValue,
            powerWatts: s.power?.total, thermal: s.thermal.rawValue,
            cpuHistory: minuteBuckets.map { $0.cpu / Double($0.count) },
            powerHistory: minuteBuckets.map { $0.power / Double($0.count) })
        if (try? SharedPaths.writeSnapshot(snapshot)) != nil { onSnapshotWritten?() }
    }
}

import Foundation
import Observation
import SiliconScopeCore
import WidgetKit

/// A point in a live sparkline.
struct LivePoint: Identifiable {
    let id: Int
    let time: Date
    let value: Double
}

/// Main-actor state the menu bar and popover render from.
@MainActor
@Observable
final class LiveModel {
    static let sparklineLength = 120   // 2 minutes at 1 Hz
    static let freezeLabel = ProcessInfo.processInfo.environment["SILICONSCOPE_FREEZE_LABEL"] != nil   // profiling only

    let engine = MetricsEngine()

    // Published state. Popover-only properties are refreshed only while the popover is open:
    // republishing them every second to a hidden view was most of the app's idle CPU cost.
    private(set) var latest: SystemSample?
    /// What the menu-bar title shows: the average over the user's refresh interval (Settings → Menu bar).
    private(set) var menuBarSample: SystemSample?
    private(set) var processes: [ProcessSample] = []
    private(set) var cpuHistory: [LivePoint] = []
    private(set) var gpuHistory: [LivePoint] = []
    private(set) var memoryHistory: [LivePoint] = []
    private(set) var powerHistory: [LivePoint] = []

    /// Called once per refresh interval with the sample the menu-bar title should show.
    @ObservationIgnored var onMenuBarSample: ((SystemSample) -> Void)?

    /// Set by the popover's onAppear / onDisappear.
    var popoverVisible = false {
        didSet {
            inbox.setImmediate(popoverVisible)
            engine.setLiveProcessList(popoverVisible)
            if popoverVisible && !oldValue { publish() }
        }
    }

    // Unobserved buffers, always current.
    @ObservationIgnored private var bufferLatest: SystemSample?
    @ObservationIgnored private var bufferProcesses: [ProcessSample] = []
    @ObservationIgnored private var bufferCPU: [LivePoint] = []
    @ObservationIgnored private var bufferGPU: [LivePoint] = []
    @ObservationIgnored private var bufferMemory: [LivePoint] = []
    @ObservationIgnored private var bufferPower: [LivePoint] = []
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var pendingTitleSamples: [SystemSample] = []
    @ObservationIgnored private var refreshInterval = MenuBarPrefs.refreshInterval
    @ObservationIgnored private var lastWidgetReload = Date.distantPast

    var store: HistoryStore? { engine.store }
    var powerAvailable: Bool { engine.powerAvailable }

    /// Updates are batched on the sampler queue and delivered to the main thread every second while the
    /// popover is open, and once per menu-bar refresh interval otherwise.
    private let inbox = UpdateInbox()

    init() {
        let inbox = self.inbox
        engine.onUpdate = { [weak self] update in
            guard let batch = inbox.add(update) else { return }
            Task { @MainActor in
                for item in batch { self?.apply(item) }
            }
        }
        inbox.setBatchSize(refreshInterval)
        engine.onSnapshotWritten = { [weak self] in
            Task { @MainActor in self?.reloadWidgetsIfDue() }
        }
        engine.start()
    }

    private func apply(_ update: MetricsEngine.Update) {
        let s = update.system
        counter += 1
        bufferLatest = s
        append(&bufferCPU, s.cpu.total, s.timestamp)
        append(&bufferGPU, s.gpu ?? 0, s.timestamp)
        append(&bufferMemory, s.memory.usedFraction, s.timestamp)
        append(&bufferPower, s.power?.total ?? 0, s.timestamp)
        if let list = update.processes { bufferProcesses = list }

        pendingTitleSamples.append(s)
        if (pendingTitleSamples.count >= refreshInterval || menuBarSample == nil), !Self.freezeLabel {
            let averaged = MetricsEngine.average(pendingTitleSamples)
            pendingTitleSamples.removeAll(keepingCapacity: true)
            menuBarSample = averaged
            onMenuBarSample?(averaged)
        }
        if popoverVisible { publish() }
    }

    /// Re-reads preferences that affect sampling delivery (called when UserDefaults change).
    func preferencesChanged() {
        let interval = MenuBarPrefs.refreshInterval
        guard interval != refreshInterval else { return }
        refreshInterval = interval
        inbox.setBatchSize(interval)
    }

    private func publish() {
        latest = bufferLatest
        processes = bufferProcesses
        cpuHistory = bufferCPU
        gpuHistory = bufferGPU
        memoryHistory = bufferMemory
        powerHistory = bufferPower
    }

    private func append(_ series: inout [LivePoint], _ value: Double, _ time: Date) {
        series.append(LivePoint(id: counter, time: time, value: value))
        if series.count > Self.sparklineLength { series.removeFirst(series.count - Self.sparklineLength) }
    }

    /// WidgetKit budgets reloads; the menu bar is the live view, widgets refresh every ~5 minutes.
    private func reloadWidgetsIfDue() {
        guard Date().timeIntervalSince(lastWidgetReload) > 300 else { return }
        lastWidgetReload = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Thread-safe batching of engine updates (written on the sampler queue, flag set from the main thread).
private final class UpdateInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [MetricsEngine.Update] = []
    private var immediate = false
    private var batchSize = 2

    func setBatchSize(_ value: Int) {
        lock.lock(); batchSize = max(1, value); lock.unlock()
    }

    func setImmediate(_ value: Bool) {
        lock.lock(); immediate = value; lock.unlock()
    }

    /// Returns a batch to deliver, or nil to keep accumulating.
    func add(_ update: MetricsEngine.Update) -> [MetricsEngine.Update]? {
        lock.lock(); defer { lock.unlock() }
        pending.append(update)
        guard immediate || pending.count >= batchSize else { return nil }
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        return batch
    }
}

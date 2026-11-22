import CoreFoundation
import Foundation
import SMCBridge

/// Power from two unprivileged sources:
/// - SMC key `PSTR`: whole-system power (W).
/// - IOReport "Energy Model": per-rail energy (CPU / GPU / ANE / DRAM).
///
/// Some IOReport rails are throttled for unprivileged callers on newer macOS releases: on macOS 27 the
/// mJ rails (CPU, ANE, DRAM) sit still for minutes and then jump by thousands of joules at once, while
/// "GPU Energy" advances steadily (and legitimately reads 0 W when the GPU is idle). Rules:
/// - a rail is reported once its counter has moved at least once (so a never-updating rail shows "—");
/// - a rail that ever reports more power than the whole machine draws (SMC system power, or 300 W if
///   unknown) is a batched counter and is dropped for the rest of the session.
///
/// IOReport sampling is a comparatively expensive kernel call (~0.35 % CPU at 1 Hz even with four
/// channels), so rails are read every `railInterval` seconds and reused in between. SMC system power
/// is cheap and read every tick.
final class PowerSampler {
    private enum Rail: CaseIterable { case cpu, gpu, ane, dram }

    private let smc: io_connect_t
    private let report: IOReportSubscription?
    private var everMoved: Set<Rail> = []
    private var unreliable: Set<Rail> = []
    private var lastRails = PowerSample()
    private var calls = 0
    static let railInterval = 5
    static let maxPlausibleWatts = 300.0

    init?() {
        smc = smc_open()
        report = IOReportSubscription()
        if smc == 0 && report == nil { return nil }
    }

    deinit { smc_close(smc) }

    /// Average power since the previous call. The first call primes IOReport and returns system power only.
    func sample() -> PowerSample? {
        var result = PowerSample()

        var system = 0.0
        let skip = ProcessInfo.processInfo.environment["SILICONSCOPE_SKIP"] ?? ""
        if smc != 0, !skip.contains("smc"), smc_read_double(smc, "PSTR", &system), system.isFinite, system >= 0 {
            result.system = system
        }

        calls += 1
        if calls % Self.railInterval == 1, !skip.contains("ioreport"), let rails = report?.sampleRails(), !rails.isEmpty {
            var fresh = PowerSample()
            var sums: [Rail: Double] = [:]
            for (channel, watts) in rails {
                guard let rail = Self.rail(for: channel) else { continue }
                sums[rail, default: 0] += watts
            }
            let ceiling = (result.system.map { $0 * 1.5 + 2 }) ?? Self.maxPlausibleWatts
            for (rail, watts) in sums {
                if watts > ceiling { unreliable.insert(rail) }
                if watts > 0 { everMoved.insert(rail) }
                guard everMoved.contains(rail), !unreliable.contains(rail) else { continue }
                switch rail {
                case .cpu: fresh.cpu = watts
                case .gpu: fresh.gpu = watts
                case .ane: fresh.ane = watts
                case .dram: fresh.dram = watts
                }
            }
            lastRails = fresh
        }
        result.cpu = lastRails.cpu
        result.gpu = lastRails.gpu
        result.ane = lastRails.ane
        result.dram = lastRails.dram
        return result.isEmpty ? nil : result
    }

    /// Maps aggregate IOReport channel names to rails. Per-core channels ("PACC0_CPU0") are ignored to avoid double counting.
    private static func rail(for channel: String) -> Rail? {
        if channel == "GPU Energy" { return .gpu }
        if channel == "CPU Energy" { return .cpu }
        if channel == "ANE" || channel.hasPrefix("ANE ") { return .ane }
        if channel == "DRAM" || channel.hasPrefix("DRAM ") { return .dram }
        return nil
    }
}

/// Subscription to the IOReport "Energy Model" group.
final class IOReportSubscription {
    private let lib: IOReportLibrary
    private let subscription: OpaquePointer
    private let channels: CFMutableDictionary
    private var previous: CFDictionary?
    private var previousTime: UInt64 = 0

    private static let debug = ProcessInfo.processInfo.environment["SILICONSCOPE_DEBUG_POWER"] != nil

    /// Only these aggregate channels are subscribed. The group has ~240 channels (per-core, SRAM, display…);
    /// subscribing to all of them made sampling cost ~0.5 % CPU on its own.
    static let wantedChannels: Set<String> = ["CPU Energy", "GPU Energy", "ANE", "DRAM"]

    init?() {
        guard let lib = IOReportLibrary.shared,
              let group = lib.copyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, group)
        else { return nil }
        // Filter the channel list in place before subscribing.
        if let all = (group as NSDictionary)["IOReportChannels"] as? [CFDictionary] {
            let wanted = all.filter { channel in
                guard let name = lib.channelGetName(channel)?.takeUnretainedValue() as String? else { return false }
                return Self.wantedChannels.contains(name)
            }
            if !wanted.isEmpty {
                (mutable as NSMutableDictionary)["IOReportChannels"] = wanted
            }
        }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = lib.createSubscription(nil, mutable, &subscribed, 0, nil),
              let channels = subscribed?.takeRetainedValue()
        else { return nil }
        self.lib = lib
        self.subscription = sub
        self.channels = channels
    }

    /// Watts per channel name since the previous call (empty on the first call).
    func sampleRails() -> [(String, Double)] {
        guard let current = lib.createSamples(subscription, channels, nil)?.takeRetainedValue() else { return [] }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { previous = current; previousTime = now }
        guard let previous, now > previousTime,
              let delta = lib.createSamplesDelta(previous, current, nil)?.takeRetainedValue(),
              let items = (delta as? [String: Any])?["IOReportChannels"] as? [CFDictionary]
        else { return [] }

        let seconds = Double(now - previousTime) / 1e9
        var out: [(String, Double)] = []
        for channel in items {
            guard let name = lib.channelGetName(channel)?.takeUnretainedValue() as String? else { continue }
            let unit = (lib.channelGetUnitLabel(channel)?.takeUnretainedValue() as String? ?? "mJ")
                .trimmingCharacters(in: .whitespaces)
            let watts = Double(lib.simpleGetIntegerValue(channel, 0)) * Self.joulesPerUnit(unit) / seconds
            if Self.debug {
                FileHandle.standardError.write("[power] \(name) = \(String(format: "%.3f", watts)) W (\(unit))\n".data(using: .utf8)!)
            }
            out.append((name, watts))
        }
        return out
    }

    private static func joulesPerUnit(_ unit: String) -> Double {
        switch unit {
        case "nJ": 1e-9
        case "uJ", "µJ": 1e-6
        case "mJ": 1e-3
        case "J": 1
        default: 1e-3
        }
    }
}

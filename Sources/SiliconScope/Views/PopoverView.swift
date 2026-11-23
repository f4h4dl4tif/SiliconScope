import Charts
import SiliconScopeCore
import SwiftUI

struct PopoverView: View {
    let model: LiveModel
    var openHistory: () -> Void = {}
    var openSettings: () -> Void = {}
    @State private var sort: ProcessSort = .cpu
    @AppStorage(GlassPrefs.key) private var glassTheme = GlassPrefs.defaultValue
    private var glass: Bool { glassTheme && GlassPrefs.isSupported }

    enum ProcessSort: String, CaseIterable, Identifiable {
        case cpu = "CPU", memory = "Memory", energy = "Energy"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let s = model.latest {
                GlassGroup(glass: glass) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    MetricTile(title: "CPU", value: Format.percent(s.cpu.total),
                               detail: "P \(Format.percent(s.cpu.performance)) · E \(Format.percent(s.cpu.efficiency))",
                               points: model.cpuHistory, maxValue: 1, tint: .blue, glass: glass)
                    MetricTile(title: "GPU", value: Format.percent(s.gpu),
                               detail: s.gpu == nil ? "Unavailable" : "Utilisation",
                               points: model.gpuHistory, maxValue: 1, tint: .purple, glass: glass)
                    MetricTile(title: "Memory", value: Format.percent(s.memory.usedFraction),
                               detail: "\(Format.bytes(s.memory.used)) of \(Format.bytes(s.memory.total))",
                               points: model.memoryHistory, maxValue: 1, tint: s.memory.pressure.color,
                               badge: s.memory.pressure == .normal ? nil : s.memory.pressure.label, glass: glass)
                    MetricTile(title: "Power", value: Format.watts(s.power?.total),
                               detail: powerDetail(s.power),
                               points: model.powerHistory, maxValue: nil, tint: .orange, glass: glass)
                }
                }
                memoryDetail(s.memory)
                processList
            } else {
                ProgressView("Collecting first sample…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
        .onAppear { model.popoverVisible = true }
        .onDisappear { model.popoverVisible = false }
    }

    private var header: some View {
        HStack {
            Image(systemName: "cpu").foregroundStyle(.tint)
            Text("SiliconScope").font(.headline)
            Spacer()
            if let thermal = model.latest?.thermal {
                Label(Format.thermal(thermal), systemImage: "thermometer.medium")
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .modifier(CapsuleBadge(glass: glass, tint: thermal.color))
                    .accessibilityLabel("Thermal state \(Format.thermal(thermal))")
            }
        }
    }

    private func powerDetail(_ power: PowerSample?) -> String {
        guard let p = power else { return model.powerAvailable ? "Measuring…" : "Unavailable" }
        var parts: [String] = []
        if p.system != nil { parts.append("System") }
        if let cpu = p.cpu { parts.append("CPU \(Format.watts(cpu))") }
        if let gpu = p.gpu { parts.append("GPU \(Format.watts(gpu))") }
        if let ane = p.ane, ane > 0.05 { parts.append("ANE \(Format.watts(ane))") }
        return parts.joined(separator: " · ")
    }

    private func memoryDetail(_ m: MemorySample) -> some View {
        HStack(spacing: 14) {
            stat("Pressure", m.pressure.label, color: m.pressure.color)
            stat("Compressed", Format.bytes(m.compressed))
            stat("Swap", Format.bytes(m.swapUsed))
            stat("Wired", Format.bytes(m.wired))
        }
        .font(.caption)
    }

    private func stat(_ title: String, _ value: String, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if let color { Circle().fill(color).frame(width: 6, height: 6) }
                Text(value).monospacedDigit()
            }
        }
    }

    private var sortedProcesses: [ProcessSample] {
        let list: [ProcessSample]
        switch sort {
        case .cpu: list = model.processes.sorted { $0.cpu > $1.cpu }
        case .memory: list = model.processes.sorted { $0.memory > $1.memory }
        case .energy: list = model.processes.sorted { $0.powerWatts > $1.powerWatts }
        }
        return Array(list.prefix(6))
    }

    private var processList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Top processes").font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Sort", selection: $sort) {
                    ForEach(ProcessSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)
            }
            if model.processes.isEmpty {
                Text("Sampling processes…").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ForEach(sortedProcesses) { p in
                    HStack(spacing: 8) {
                        ProcessIcon(bundleID: p.bundleID)
                        Text(p.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Format.corePercent(p.cpu)).frame(width: 52, alignment: .trailing)
                            .fontWeight(sort == .cpu ? .semibold : .regular)
                        Text(Format.bytes(p.memory)).frame(width: 70, alignment: .trailing)
                            .fontWeight(sort == .memory ? .semibold : .regular)
                        Text(Format.watts(p.powerWatts)).frame(width: 48, alignment: .trailing)
                            .fontWeight(sort == .energy ? .semibold : .regular)
                    }
                    .font(.caption)
                    .monospacedDigit()
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("History…") { openHistory() }
            Button("Settings…") { openSettings() }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .controlSize(.small)
        .modifier(GlassButtons(glass: glass))
    }

}

struct MetricTile: View {
    let title: String
    let value: String
    let detail: String
    let points: [LivePoint]
    let maxValue: Double?
    let tint: Color
    var badge: String? = nil
    var glass = false

    /// Vibrant `.secondary` loses contrast on glass, so glass tiles use a fixed-opacity primary instead.
    private var secondaryStyle: AnyShapeStyle {
        glass ? AnyShapeStyle(Color.primary.opacity(0.72)) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption).foregroundStyle(secondaryStyle)
                Spacer()
                if let badge {
                    Text(badge).font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(tint.opacity(0.25), in: Capsule())
                }
            }
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(detail).font(.caption2).foregroundStyle(secondaryStyle).lineLimit(1)
            Chart(points) { point in
                AreaMark(x: .value("Time", point.time), y: .value(title, point.value))
                    .foregroundStyle(tint.opacity(0.2).gradient)
                LineMark(x: .value("Time", point.time), y: .value(title, point.value))
                    .foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: 0...(maxValue ?? max(1, (points.map(\.value).max() ?? 1) * 1.2)))
            .frame(height: 34)
        }
        .padding(10)
        .modifier(CardBackground(glass: glass))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value), \(detail)")
    }
}

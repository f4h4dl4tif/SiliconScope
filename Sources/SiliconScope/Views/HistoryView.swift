import Charts
import Combine
import SiliconScopeCore
import SwiftUI
import UniformTypeIdentifiers

enum HistoryRange: String, CaseIterable, Identifiable {
    case hour = "1 h", sixHours = "6 h", day = "24 h", week = "7 d", month = "30 d"
    var id: String { rawValue }
    var seconds: TimeInterval {
        switch self {
        case .hour: 3600
        case .sixHours: 6 * 3600
        case .day: 24 * 3600
        case .week: 7 * 24 * 3600
        case .month: 30 * 24 * 3600
        }
    }
}

private struct RailPoint: Identifiable {
    let id = UUID()
    let time: Date
    let rail: String
    let watts: Double
}

struct HistoryView: View {
    let model: LiveModel
    @State private var range: HistoryRange = .hour
    @State private var points: [SeriesPoint] = []
    @State private var processes: [ProcessSummary] = []
    @State private var selection: Date?
    @State private var sortOrder = [KeyPathComparator(\ProcessSummary.averageCPU, order: .reverse)]
    @State private var loading = false

    private let refresh = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    init(model: LiveModel, preloaded: ([SeriesPoint], [ProcessSummary])? = nil) {
        self.model = model
        if let preloaded {
            _points = State(initialValue: preloaded.0)
            _processes = State(initialValue: preloaded.1)
        }
    }

    /// False only for offscreen rendering (ImageRenderer can't draw AppKit-backed scroll views).
    var scrollable = true

    var body: some View {
        Group {
            if scrollable { ScrollView { content } } else { content }
        }
        .frame(minWidth: 760, minHeight: 600)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Range", selection: $range) {
                    ForEach(HistoryRange.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
            }
            ToolbarItem {
                Button { exportCSV() } label: { Label("Export CSV", systemImage: "square.and.arrow.up") }
                    .help("Export the visible range as CSV")
            }
        }
        .navigationTitle("SiliconScope History")
        .task(id: range) { await load() }
        .onReceive(refresh) { _ in
            if range.seconds <= 24 * 3600 { Task { await load() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
                if model.store == nil {
                    ContentUnavailableView("History unavailable", systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text("The history database could not be opened."))
                } else if points.isEmpty && !loading {
                    ContentUnavailableView("No history yet", systemImage: "chart.xyaxis.line",
                                           description: Text("SiliconScope records a sample every 2 seconds. Check back in a minute."))
                } else {
                    cpuChart
                    gpuChart
                    memoryChart
                    powerChart
                    processTable
                }
        }
        .padding(20)
    }

    // MARK: Data

    private func load() async {
        guard let store = model.store else { return }
        loading = true
        let to = Date(), from = to.addingTimeInterval(-range.seconds)
        let result = await Task.detached(priority: .userInitiated) { () -> ([SeriesPoint], [ProcessSummary]) in
            let series = (try? store.series(from: from, to: to)) ?? []
            let summaries = (try? store.processSummaries(from: from, to: to)) ?? []
            return (series, summaries)
        }.value
        points = result.0
        processes = result.1.sorted(using: sortOrder)
        loading = false
    }

    private func exportCSV() {
        guard let store = model.store else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "siliconscope-\(range.rawValue.replacingOccurrences(of: " ", with: "")).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let to = Date(), from = to.addingTimeInterval(-range.seconds)
        try? store.exportCSV(from: from, to: to, to: url)
    }

    /// Segment number per point: a new segment starts after a gap (app not running, Mac asleep),
    /// so lines break instead of drawing a straight bridge across missing data.
    private var segments: [Date: Int] {
        guard points.count > 1 else { return [:] }
        let bucket = max(2, range.seconds / 720)
        var result: [Date: Int] = [:]
        var segment = 0
        var previous: Date?
        for p in points {
            if let previous, p.time.timeIntervalSince(previous) > bucket * 3 { segment += 1 }
            result[p.time] = segment
            previous = p.time
        }
        return result
    }

    private func seriesKey(_ name: String, _ time: Date, _ segments: [Date: Int]) -> String {
        "\(name)#\(segments[time] ?? 0)"
    }

    private var xDomain: ClosedRange<Date> {
        let to = Date()
        return to.addingTimeInterval(-range.seconds)...to
    }

    private var selectedPoint: SeriesPoint? {
        guard let selection else { return nil }
        return points.min { abs($0.time.timeIntervalSince(selection)) < abs($1.time.timeIntervalSince(selection)) }
    }

    // MARK: Charts

    private func section<Content: View>(_ title: String, value: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if let value { Text(value).font(.callout).monospacedDigit().foregroundStyle(.secondary) }
            }
            content().frame(height: 160)
        }
    }

    private var cpuChart: some View {
        section("CPU", value: selectedPoint.map { "\(timeLabel($0.time)) · \(Format.percent($0.cpu)) (P \(Format.percent($0.cpuP)) · E \(Format.percent($0.cpuE)))" }) {
            let seg = segments
            Chart {
                ForEach(points) { p in
                    LineMark(x: .value("Time", p.time), y: .value("%", p.cpuP * 100), series: .value("Line", seriesKey("P", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "P-cores"))
                    LineMark(x: .value("Time", p.time), y: .value("%", p.cpuE * 100), series: .value("Line", seriesKey("E", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "E-cores"))
                    LineMark(x: .value("Time", p.time), y: .value("%", p.cpu * 100), series: .value("Line", seriesKey("T", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "Total"))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
                selectionRule
            }
            .chartForegroundStyleScale(["Total": Color.blue, "P-cores": Color.indigo.opacity(0.6), "E-cores": Color.teal.opacity(0.6)])
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in AxisGridLine(); AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") } } }
            .modifier(SharedChartStyle(domain: xDomain, selection: $selection))
        }
    }

    private var gpuChart: some View {
        section("GPU", value: selectedPoint.map { "\(timeLabel($0.time)) · \(Format.percent($0.gpu))" }) {
            let seg = segments
            Chart {
                ForEach(points) { p in
                    if let gpu = p.gpu {
                        AreaMark(x: .value("Time", p.time), y: .value("%", gpu * 100), series: .value("Line", seriesKey("GA", p.time, seg)))
                            .foregroundStyle(Color.purple.opacity(0.25).gradient)
                        LineMark(x: .value("Time", p.time), y: .value("%", gpu * 100), series: .value("Line", seriesKey("G", p.time, seg)))
                            .foregroundStyle(Color.purple)
                    }
                }
                selectionRule
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in AxisGridLine(); AxisValueLabel { Text("\(value.as(Int.self) ?? 0)%") } } }
            .modifier(SharedChartStyle(domain: xDomain, selection: $selection))
        }
    }

    private var memoryChart: some View {
        let total = (points.map(\.memTotal).max() ?? 0) / 1_073_741_824
        let bucket = points.count > 1 ? points[1].time.timeIntervalSince(points[0].time) : 2
        return section("Memory", value: selectedPoint.map {
            "\(timeLabel($0.time)) · \(Format.gigabytes($0.memUsed)) used · \(Format.gigabytes($0.memCompressed)) compressed · swap \(Format.gigabytes($0.swapUsed))"
        }) {
            let seg = segments
            return Chart {
                // Background bands where pressure was elevated.
                ForEach(points.filter { $0.pressure > 1 }) { p in
                    RectangleMark(xStart: .value("Start", p.time), xEnd: .value("End", p.time.addingTimeInterval(bucket)),
                                  yStart: .value("GB", 0), yEnd: .value("GB", total))
                        .foregroundStyle((p.pressure >= 4 ? Color.red : Color.yellow).opacity(0.15))
                }
                ForEach(points) { p in
                    AreaMark(x: .value("Time", p.time), y: .value("GB", p.memUsed / 1_073_741_824), series: .value("Line", seriesKey("U", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "Used"))
                    LineMark(x: .value("Time", p.time), y: .value("GB", p.memCompressed / 1_073_741_824), series: .value("Line", seriesKey("C", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "Compressed"))
                    LineMark(x: .value("Time", p.time), y: .value("GB", p.swapUsed / 1_073_741_824), series: .value("Line", seriesKey("S", p.time, seg)))
                        .foregroundStyle(by: .value("Series", "Swap"))
                }
                selectionRule
            }
            .chartForegroundStyleScale(["Used": Color.green.opacity(0.35), "Compressed": Color.orange, "Swap": Color.red])
            .chartYScale(domain: 0...max(1, total))
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text("\(Int(value.as(Double.self) ?? 0)) GB") } } }
            .modifier(SharedChartStyle(domain: xDomain, selection: $selection))
        }
    }

    /// Only rails that were actually recorded in this range (unavailable rails are NULL in the database).
    private var railPoints: [RailPoint] {
        points.flatMap { p -> [RailPoint] in
            [("CPU", p.cpuW), ("GPU", p.gpuW), ("ANE", p.aneW), ("DRAM", p.dramW)].compactMap { rail, watts in
                watts.map { RailPoint(time: p.time, rail: rail, watts: $0) }
            }
        }
    }

    private var powerChart: some View {
        section("Power", value: selectedPoint.map { p in
            var parts = ["\(timeLabel(p.time)) · \(Format.watts(p.totalW))"]
            for (label, value) in [("CPU", p.cpuW), ("GPU", p.gpuW), ("ANE", p.aneW), ("DRAM", p.dramW)] {
                if let value { parts.append("\(label) \(Format.watts(value))") }
            }
            return parts.joined(separator: " · ")
        }) {
            let seg = segments
            let rails = railPoints
            let present = ["System", "CPU", "GPU", "ANE", "DRAM"].filter { name in
                name == "System" ? points.contains { $0.sysW != nil } : rails.contains { $0.rail == name }
            }
            let palette: [String: Color] = ["System": .orange, "CPU": .blue, "GPU": .purple, "ANE": .pink, "DRAM": .gray]
            return Chart {
                ForEach(rails) { r in
                    AreaMark(x: .value("Time", r.time), y: .value("W", r.watts))
                        .foregroundStyle(by: .value("Series", r.rail))
                }
                ForEach(points) { p in
                    if let sys = p.sysW {
                        LineMark(x: .value("Time", p.time), y: .value("W", sys), series: .value("Line", seriesKey("SYS", p.time, seg)))
                            .foregroundStyle(by: .value("Series", "System"))
                            .lineStyle(StrokeStyle(lineWidth: 1.6))
                    }
                }
                selectionRule
            }
            .chartForegroundStyleScale(domain: present, range: present.map { palette[$0] ?? .gray })
            .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text(String(format: "%.0f W", value.as(Double.self) ?? 0)) } } }
            .modifier(SharedChartStyle(domain: xDomain, selection: $selection))
        }
    }

    @ChartContentBuilder
    private var selectionRule: some ChartContent {
        if let point = selectedPoint {
            RuleMark(x: .value("Selected", point.time))
                .foregroundStyle(.secondary.opacity(0.6))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
    }

    private func timeLabel(_ date: Date) -> String {
        range.seconds > 24 * 3600
            ? date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            : date.formatted(date: .omitted, time: .standard)
    }

    // MARK: Process table

    private var processTable: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Processes (\(range.rawValue))").font(.headline)
            Table(processes, sortOrder: $sortOrder) {
                TableColumn("Process", value: \.name) { p in
                    HStack(spacing: 6) {
                        ProcessIcon(bundleID: p.bundleID)
                        Text(p.name).lineLimit(1)
                    }
                }
                .width(min: 180, ideal: 240)
                TableColumn("Avg CPU", value: \.averageCPU) { Text(Format.corePercent($0.averageCPU)).monospacedDigit() }
                TableColumn("Peak Memory", value: \.peakMemory) { Text(Format.bytes($0.peakMemory)).monospacedDigit() }
                TableColumn("Energy", value: \.energyWh) { Text(Format.energy($0.energyWh)).monospacedDigit() }
                TableColumn("Avg GPU", value: \.averageGPUSortKey) { Text(Format.percent($0.averageGPU)).monospacedDigit() }
                TableColumn("Wakeups/s", value: \.averageWakeups) { Text(String(format: "%.1f", $0.averageWakeups)).monospacedDigit() }
            }
            .frame(minHeight: 320)
            .onChange(of: sortOrder) { _, order in processes.sort(using: order) }
            Text("Averages cover the whole range; processes are recorded when they rank in the top 20 by CPU or top 10 by memory or energy.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension ProcessSummary {
    var averageGPUSortKey: Double { averageGPU ?? 0 }
}

/// Shared x-axis domain and hover selection for all history charts.
private struct SharedChartStyle: ViewModifier {
    let domain: ClosedRange<Date>
    @Binding var selection: Date?

    func body(content: Content) -> some View {
        content
            .chartXScale(domain: domain)
            .chartXSelection(value: $selection)
            .chartLegend(position: .top, alignment: .leading)
    }
}

import SiliconScopeShared
import SwiftUI
import WidgetKit

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: Date(), snapshot: context.isPreview ? .placeholder : SharedPaths.readSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        // The app asks WidgetKit to reload every ~5 minutes; this is the fallback schedule.
        let entry = SnapshotEntry(date: Date(), snapshot: SharedPaths.readSnapshot())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15 * 60))))
    }
}

@main
struct SiliconScopeWidgets: WidgetBundle {
    var body: some Widget {
        SystemWidget()
    }
}

struct SystemWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.siliconscope.system", provider: SnapshotProvider()) { entry in
            SystemWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("System Performance")
        .description("CPU, GPU, memory, and power from SiliconScope.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SystemWidgetView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let s = entry.snapshot {
            switch family {
            case .systemMedium:
                HStack(spacing: 14) {
                    metrics(s)
                    VStack(alignment: .leading, spacing: 6) {
                        Sparkline(title: "CPU · 1 h", values: s.cpuHistory, maxValue: 1, tint: .blue)
                        Sparkline(title: "Power · 1 h", values: s.powerHistory, maxValue: nil, tint: .orange)
                    }
                }
            default:
                metrics(s)
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "cpu").font(.title2)
                Text("Open SiliconScope to start monitoring").font(.caption).multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
        }
    }

    private func metrics(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Image(systemName: "cpu").foregroundStyle(.tint)
                Text("SiliconScope").font(.caption.weight(.semibold))
            }
            row("CPU", percent(s.cpu))
            row("GPU", s.gpu.map(percent) ?? "—")
            row("MEM", percent(s.memoryFraction), dot: pressureColor(s.pressure))
            row("PWR", s.powerWatts.map { String(format: $0 >= 10 ? "%.0f W" : "%.1f W", $0) } ?? "—")
            Spacer(minLength: 0)
            Text(s.timestamp, style: .relative).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func row(_ label: String, _ value: String, dot: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
        }
    }

    private func percent(_ f: Double) -> String { "\(Int((f * 100).rounded()))%" }

    private func pressureColor(_ level: Int) -> Color {
        level >= 4 ? .red : (level >= 2 ? .yellow : .green)
    }
}

/// Lightweight sparkline drawn with a Path (no Charts dependency in the extension).
struct Sparkline: View {
    let title: String
    let values: [Double]
    let maxValue: Double?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            GeometryReader { geo in
                let top = maxValue ?? max(1, (values.max() ?? 1) * 1.2)
                Path { path in
                    guard values.count > 1 else { return }
                    for (i, v) in values.enumerated() {
                        let x = geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
                        let y = geo.size.height * (1 - CGFloat(min(v, top) / top))
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}

import AppKit
import SiliconScopeCore
import SwiftUI

/// `SiliconScope --render <dir>` collects ~12 s of live data, then renders the popover and the
/// history window (last hour from the database) to PNG files. Used for visual checks and README screenshots.
@MainActor
enum RenderMode {
    static func run(outputDirectory: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let model = LiveModel()
        model.popoverVisible = true   // offscreen render has no onAppear
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            for scheme in [ColorScheme.light, .dark] {
                let suffix = scheme == .dark ? "dark" : "light"
                render(PopoverView(model: model), scheme: scheme, to: outputDirectory.appendingPathComponent("popover-\(suffix).png"))

                let to = Date(), from = to.addingTimeInterval(-3600)
                let series: [SeriesPoint]
                do { series = try model.store?.series(from: from, to: to) ?? [] } catch { print("series error: \(error)"); series = [] }
                print("history points: \(series.count)")
                let procs = (try? model.store?.processSummaries(from: from, to: to)) ?? []
                var history = HistoryView(model: model, preloaded: (series, procs))
                history.scrollable = false
                render(history.frame(width: 900),
                       scheme: scheme, to: outputDirectory.appendingPathComponent("history-\(suffix).png"))
            }
            print("Rendered to \(outputDirectory.path)")
            exit(0)
        }
        app.run()
    }

    private static func render<V: View>(_ view: V, scheme: ColorScheme, to url: URL) {
        let content = view
            .environment(\.colorScheme, scheme)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.97))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("Failed to render \(url.lastPathComponent)")
            return
        }
        try? png.write(to: url)
    }
}

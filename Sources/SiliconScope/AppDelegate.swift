import AppKit
import SiliconScopeCore
import SwiftUI

/// AppKit shell: status item + popover + windows hosting the SwiftUI views.
///
/// The menu bar uses a plain `NSStatusItem` title rather than SwiftUI's `MenuBarExtra`: a SwiftUI
/// label is re-rendered into a bitmap for every display on every update, which made the label the
/// app's largest idle CPU cost. Setting an attributed title only when the text changes is far cheaper.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = LiveModel()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var historyWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var lastTitle = ""
    private var lastSample: SystemSample?
    private static let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular),
        .baselineOffset: 0.5,
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: "SiliconScope")
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.setAccessibilityLabel("SiliconScope")
        }

        let content = PopoverView(model: model,
                                  openHistory: { [weak self] in self?.showHistory() },
                                  openSettings: { [weak self] in self?.showSettings() })
        let host = NSHostingController(rootView: content)
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        model.onMenuBarSample = { [weak self] sample in self?.updateTitle(sample) }
        // Re-render immediately when the user toggles metrics in Settings.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.preferencesChanged()
                self?.updateTitle(self?.lastSample)
            }
        }
        runSelfTestIfRequested()
        #if DEBUG
        runGlassSnapshotIfRequested()
        #endif
    }

    #if DEBUG
    // MARK: Glass snapshot (debug only)

    /// `--glass-snapshot <dir>`: after collecting data, opens the popover, history and settings windows with the
    /// Liquid Glass theme off and on, in light and dark, captures each on-screen window (real glass rendering) to PNG,
    /// restores the user's glass preference and appearance, then quits.
    private func runGlassSnapshotIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--glass-snapshot"), i + 1 < args.count else { return }
        let out = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let defaults = UserDefaults.standard
        let savedGlass = defaults.object(forKey: GlassPrefs.key)
        var steps: [(scheme: String, glass: Bool)] = []
        for scheme in ["light", "dark"] { for glass in [false, true] { steps.append((scheme, glass)) } }

        func restore() {
            if let savedGlass { defaults.set(savedGlass, forKey: GlassPrefs.key) } else { defaults.removeObject(forKey: GlassPrefs.key) }
            NSApp.appearance = nil
            popover.appearance = nil
        }
        func after(_ s: Double, _ body: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { MainActor.assumeIsolated { body() } }
        }
        func run(_ index: Int) {
            guard index < steps.count else { restore(); after(0.3) { NSApp.terminate(nil) }; return }
            let step = steps[index]
            let name = { (screen: String) in "\(screen)-\(step.glass ? "glass" : "plain")-\(step.scheme).png" }
            NSApp.appearance = NSAppearance(named: step.scheme == "dark" ? .darkAqua : .aqua)
            popover.appearance = NSApp.appearance   // the popover otherwise follows the menu bar appearance
            defaults.set(step.glass, forKey: GlassPrefs.key)
            after(0.5) { [self] in
                showHistory()
                historyWindow?.setFrameOrigin(NSPoint(x: 40, y: 40))
                after(2.0) { [self] in
                    captureWindow(historyWindow, to: out.appendingPathComponent(name("history")))
                    showSettings()
                    after(1.2) { [self] in
                        captureWindow(settingsWindow, to: out.appendingPathComponent(name("settings")))
                        settingsWindow?.orderOut(nil)
                        historyWindow?.orderOut(nil)
                        togglePopover(statusItem.button!)
                        after(1.2) { [self] in
                            capturePopover(to: out.appendingPathComponent(name("popover")), attempts: 4) {
                                self.popover.performClose(nil)
                                after(0.6) { run(index + 1) }
                            }
                        }
                    }
                }
            }
        }
        popover.behavior = .applicationDefined   // keep it open while other windows come and go
        after(12) { run(0) }
    }

    /// Popover windows sometimes come back blank on the first capture (still compositing); retry until content appears.
    private func capturePopover(to url: URL, attempts: Int, then done: @escaping @MainActor () -> Void) {
        if !popover.isShown { togglePopover(statusItem.button!) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in MainActor.assumeIsolated {
            if self.captureWindow(self.popover.contentViewController?.view.window, to: url) || attempts <= 1 { done() }
            else { self.capturePopover(to: url, attempts: attempts - 1, then: done) }
        } }
    }

    @discardableResult
    private func captureWindow(_ window: NSWindow?, to url: URL) -> Bool {
        typealias CapFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window, let sym = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return false }
        let capture = unsafeBitCast(sym, to: CapFn.self)
        guard let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("capture failed: \(url.lastPathComponent)"); return false
        }
        // Reject fully transparent captures (window not composited yet).
        let rep = NSBitmapImageRep(cgImage: image)
        let opaque = stride(from: 0, to: rep.pixelsHigh, by: 16).contains { y in
            stride(from: 0, to: rep.pixelsWide, by: 16).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        guard opaque else { print("blank capture: \(url.lastPathComponent)"); return false }
        try? png.write(to: url)
        print("wrote \(url.path)")
        return true
    }
    #endif

    // MARK: Self-test

    /// `SILICONSCOPE_SELFTEST=<dir>`: after collecting data, report the status item, open the popover and both
    /// windows through the real code paths, snapshot them to PNG, then quit. Used to smoke-test the UI shell.
    private func runSelfTestIfRequested() {
        guard let dir = ProcessInfo.processInfo.environment["SILICONSCOPE_SELFTEST"] else { return }
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [self] in
            var report: [String] = []
            if let button = statusItem.button {
                let frame = button.window?.frame ?? .zero
                report.append("status item title: \"\(button.attributedTitle.string)\" frame: \(frame) visible: \(statusItem.isVisible)")
            }
            togglePopover(statusItem.button!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                report.append("popover shown: \(popover.isShown) size: \(popover.contentSize)")
                snapshot(popover.contentViewController?.view, to: out.appendingPathComponent("selftest-popover.png"))
                showHistory()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
                    report.append("history window: \(historyWindow?.isVisible ?? false) toolbar: \(historyWindow?.toolbar != nil) frame: \(historyWindow?.frame ?? .zero)")
                    snapshot(historyWindow?.contentView, to: out.appendingPathComponent("selftest-history.png"))
                    showSettings()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
                        report.append("settings window: \(settingsWindow?.isVisible ?? false) frame: \(settingsWindow?.frame ?? .zero)")
                        snapshot(settingsWindow?.contentView, to: out.appendingPathComponent("selftest-settings.png"))
                        try? report.joined(separator: "\n").write(to: out.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8)
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    private func snapshot(_ view: NSView?, to url: URL) {
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    // MARK: Status item

    private func updateTitle(_ sample: SystemSample?) {
        lastSample = sample
        let title = MenuBarPrefs.title(for: sample)
        guard title != lastTitle, let button = statusItem?.button else { return }
        lastTitle = title

        // Width only changes when the set of metrics changes (numbers are padded to fixed width), so the
        // status item is resized rarely; a resize re-lays out the whole menu bar and was the main per-update cost.
        let showIcon = title.isEmpty
        if showIcon != (button.image != nil) {
            button.image = showIcon ? NSImage(systemSymbolName: "cpu", accessibilityDescription: "SiliconScope") : nil
        }
        let attributed = NSAttributedString(string: title, attributes: Self.titleAttributes)
        let width = showIcon ? NSStatusItem.squareLength : ceil(attributed.size().width) + 10
        if abs(statusItem.length - width) > 0.5 { statusItem.length = width }
        button.attributedTitle = attributed
        button.setAccessibilityValue(title.replacingOccurrences(of: MenuBarPrefs.figureSpace, with: ""))
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func popoverDidShow(_ notification: Notification) { model.popoverVisible = true }
    func popoverDidClose(_ notification: Notification) { model.popoverVisible = false }

    // MARK: Windows

    private func showHistory() {
        popover.performClose(nil)
        if historyWindow == nil {
            historyWindow = makeWindow(title: "SiliconScope History",
                                       content: HistoryView(model: model),
                                       size: NSSize(width: 900, height: 820), resizable: true)
        }
        present(historyWindow)
    }

    private func showSettings() {
        popover.performClose(nil)
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "SiliconScope Settings",
                                        content: SettingsView(model: model),
                                        size: NSSize(width: 460, height: 420), resizable: false)
        }
        present(settingsWindow)
    }

    private func makeWindow<V: View>(title: String, content: V, size: NSSize, resizable: Bool) -> NSWindow {
        let host = NSHostingController(rootView: content)
        host.sceneBridgingOptions = [.toolbars, .title]
        if !resizable { host.sizingOptions = .preferredContentSize }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
        window.contentViewController = host
        window.title = title
        window.isReleasedWhenClosed = false
        window.setContentSize(size)
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

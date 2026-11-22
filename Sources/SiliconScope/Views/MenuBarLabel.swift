import AppKit
import SiliconScopeCore

/// User-selectable metrics shown in the menu bar.
enum MenuBarPrefs {
    static let showCPU = "menubar.cpu"
    static let showGPU = "menubar.gpu"
    static let showMemory = "menubar.memory"
    static let showPower = "menubar.power"
    static let interval = "menubar.interval"

    /// Allowed refresh intervals (seconds) and the default. Each title refresh costs main-thread time
    /// on every display, so longer intervals lower SiliconScope's own CPU use.
    static let intervalChoices = [1, 2, 3, 5, 10]
    static let defaultInterval = 3

    static var refreshInterval: Int {
        let value = UserDefaults.standard.integer(forKey: interval)
        return intervalChoices.contains(value) ? value : defaultInterval
    }

    static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// U+2007 FIGURE SPACE: same width as a digit, used to pad numbers so the title width stays constant.
    static let figureSpace = "\u{2007}"

    private static func padded(_ value: Int, digits: Int) -> String {
        let text = String(value)
        return String(repeating: figureSpace, count: max(0, digits - text.count)) + text
    }

    private static func percent(_ fraction: Double) -> String {
        padded(Int((min(max(fraction, 0), 1) * 100).rounded()), digits: 3) + "%"
    }

    private static func watts(_ value: Double) -> String {
        // One decimal below 10 W keeps the same width as "  12 W"/"123 W": always 4 characters + " W".
        let text = value < 10 ? String(format: "%.1f", value) : String(Int(value.rounded()))
        return String(repeating: figureSpace, count: max(0, 4 - text.count)) + text + " W"
    }

    /// The menu-bar title for a sample, honouring the user's metric choices. Numbers are padded with
    /// figure spaces so the width only depends on which metrics are shown.
    static func title(for s: SystemSample?) -> String {
        guard let s else { return "SiliconScope" }
        var parts: [String] = []
        if isOn(showCPU) { parts.append("CPU" + percent(s.cpu.total)) }
        if isOn(showGPU) { parts.append("GPU" + (s.gpu.map(percent) ?? figureSpace + figureSpace + "—" + figureSpace)) }
        if isOn(showMemory) {
            // Pressure is signalled with a marker since the title is plain text; padded to keep width.
            let marker = s.memory.pressure == .normal ? "  " : (s.memory.pressure == .warning ? "! " : "!!")
            parts.append("MEM" + percent(s.memory.usedFraction) + marker)
        }
        if isOn(showPower) { parts.append(s.power?.total.map(watts) ?? figureSpace + figureSpace + figureSpace + "— W") }
        return parts.isEmpty ? "" : parts.joined(separator: "  ")
    }
}

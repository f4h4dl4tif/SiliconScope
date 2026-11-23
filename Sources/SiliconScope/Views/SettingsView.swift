import ServiceManagement
import SiliconScopeCore
import SiliconScopeShared
import SwiftUI

struct SettingsView: View {
    let model: LiveModel
    @AppStorage(MenuBarPrefs.showCPU) private var showCPU = true
    @AppStorage(MenuBarPrefs.showGPU) private var showGPU = true
    @AppStorage(MenuBarPrefs.showMemory) private var showMemory = true
    @AppStorage(MenuBarPrefs.showPower) private var showPower = true
    @AppStorage(MenuBarPrefs.interval) private var refreshInterval = MenuBarPrefs.defaultInterval
    @AppStorage(GlassPrefs.key) private var glassTheme = GlassPrefs.defaultValue
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var databaseSize: UInt64 = 0
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section("Menu bar") {
                Toggle("CPU utilisation", isOn: $showCPU)
                Toggle("GPU utilisation", isOn: $showGPU)
                Toggle("Memory (\"!\" = pressure warning, \"!!\" = critical)", isOn: $showMemory)
                Toggle("Power (watts)", isOn: $showPower)
                    .disabled(!model.powerAvailable)
                Picker("Refresh every", selection: $refreshInterval) {
                    ForEach(MenuBarPrefs.intervalChoices, id: \.self) { Text("\($0) s").tag($0) }
                }
                Text("Values are averaged over the interval. Longer intervals use less CPU; history is always recorded every 2 s.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Toggle("Liquid Glass theme", isOn: $glassTheme)
                    .disabled(!GlassPrefs.isSupported)
                Text(GlassPrefs.isSupported
                     ? "Shows the menu bar panel's tiles and controls in Apple's Liquid Glass style."
                     : "Requires macOS 26.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("History") {
                LabeledContent("Retention", value: "30 days")
                LabeledContent("Database size", value: Format.bytes(databaseSize))
                HStack {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([SharedPaths.database])
                    }
                    Spacer()
                    Button("Delete All History…", role: .destructive) { confirmDelete = true }
                }
            }

            Section {
                Text("SiliconScope is free and open source. It makes no network connections; all history stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .navigationTitle("SiliconScope Settings")
        .onAppear { databaseSize = model.store?.fileSize() ?? 0 }
        .confirmationDialog("Delete all recorded history?", isPresented: $confirmDelete) {
            Button("Delete History", role: .destructive) {
                try? model.store?.deleteAll()
                databaseSize = model.store?.fileSize() ?? 0
            }
        } message: {
            Text("This permanently removes every stored sample. It can't be undone.")
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't update login item: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

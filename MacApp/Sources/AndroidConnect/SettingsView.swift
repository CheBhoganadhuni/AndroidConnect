import SwiftUI
import BridgeCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: $settings.openAtLogin)
                LabeledContent("Save files to") {
                    HStack {
                        Text(settings.saveFolder.lastPathComponent).foregroundStyle(.secondary)
                        Button("Change…", action: chooseFolder)
                    }
                }
                Toggle(isOn: .init(get: { settings.useCable }, set: model.setUseCable)) {
                    Text("Use a USB cable when plugged in")
                    Text("Needs USB debugging on the phone and Android's adb tool on this Mac.")
                }
            }
            Section("Sharing") {
                Toggle(isOn: .init(get: { settings.syncClipboard }, set: model.setClipboardSync)) {
                    Text("Sync clipboard")
                    Text("Passwords copied from a password manager stay on this Mac.")
                }
                Toggle("Show phone notifications", isOn: $settings.phoneNotifications)
                Toggle("Tell me about new photos and files", isOn: $settings.fileAlerts)
            }
            if !settings.mutedApps.isEmpty {
                Section("Muted apps") {
                    ForEach(settings.mutedApps.sorted { $0.value < $1.value }, id: \.key) { app in
                        LabeledContent(app.value) { Button("Unmute") { settings.unmute(app.key) } }
                    }
                }
            }
            Section("Phones") {
                if model.paired.isEmpty { Text("No phones yet").foregroundStyle(.secondary) }
                ForEach(model.paired) { phone in
                    LabeledContent(phone.name) { Button("Forget") { model.forget(phone) } }
                }
            }
            Section("About") {
                LabeledContent("Version \(UpdateChecker.version)") {
                    HStack {
                        if let s = updates.status { Text(s).foregroundStyle(.secondary).lineLimit(2) }
                        if let r = updates.available { Button("Update to \(r.version)") { Task { await updates.install() } }.disabled(updates.busy) }
                        else { Button("Check for Updates") { Task { await updates.check(quietly: false) } }.disabled(updates.busy) }
                    }
                }
                Toggle("Check every day", isOn: $settings.checkForUpdates)
                LabeledContent("Made by") { Link("Pericardium", destination: URL(string: "https://myself.pericardium.in")!) }
            }
        }
        .formStyle(.grouped).frame(width: 480, height: 620)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.prompt = "Choose"
        if p.runModal() == .OK, let url = p.url { settings.saveFolder = url }
    }
}

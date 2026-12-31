import Foundation
import ServiceManagement

/// The user's choices, kept in standard preferences.
@MainActor final class Settings: ObservableObject {
    private let d = UserDefaults.standard
    @Published var syncClipboard: Bool { didSet { d.set(syncClipboard, forKey: "syncClipboard") } }
    @Published var phoneNotifications: Bool { didSet { d.set(phoneNotifications, forKey: "phoneNotifications") } }
    @Published var fileAlerts: Bool { didSet { d.set(fileAlerts, forKey: "fileAlerts") } }
    @Published var checkForUpdates: Bool { didSet { d.set(checkForUpdates, forKey: "checkForUpdates") } }
    @Published var useCable: Bool { didSet { d.set(useCable, forKey: "useCable") } }
    @Published var saveFolder: URL { didSet { d.set(saveFolder.path, forKey: "saveFolder") } }
    @Published private(set) var mutedApps: [String: String] { didSet { d.set(mutedApps, forKey: "mutedApps") } }
    @Published var openAtLogin: Bool {
        didSet {
            guard openAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do { openAtLogin ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { openAtLogin = SMAppService.mainApp.status == .enabled }
        }
    }

    init() {
        d.register(defaults: ["syncClipboard": true, "phoneNotifications": true, "fileAlerts": true, "checkForUpdates": true, "useCable": true])
        syncClipboard = d.bool(forKey: "syncClipboard")
        phoneNotifications = d.bool(forKey: "phoneNotifications")
        fileAlerts = d.bool(forKey: "fileAlerts")
        checkForUpdates = d.bool(forKey: "checkForUpdates")
        useCable = d.bool(forKey: "useCable")
        mutedApps = d.dictionary(forKey: "mutedApps") as? [String: String] ?? [:]
        openAtLogin = SMAppService.mainApp.status == .enabled
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        saveFolder = d.string(forKey: "saveFolder").map { URL(fileURLWithPath: $0) } ?? downloads
    }

    func mute(_ package: String, name: String) { mutedApps[package] = name }
    func unmute(_ package: String) { mutedApps[package] = nil }
}

#if DEBUG
import AppKit
import UserNotifications
import BridgeCore

/// Lets a test script drive the app through stdin and save pictures of its windows. Not in release builds.
@MainActor final class DebugDriver {
    private let updates: UpdateChecker
    private let model: AppModel, open: (String) -> NSView?
    init(model: AppModel, updates: UpdateChecker, open: @escaping (String) -> NSView?) {
        self.model = model; self.updates = updates; self.open = open
        Thread.detachNewThread { while let line = readLine() { DispatchQueue.main.async { MainActor.assumeIsolated { self.run(line) } } } }
        var last = ""
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in MainActor.assumeIsolated {
            let now = "phase=\(model.phase) route=\(model.route.map { "\($0)" } ?? "-") strangers=\(model.strangers.map(\.name)) code=\(model.pairing?.code ?? "-") error=\(model.pairing?.error ?? "-") notice=\(model.notice ?? "-") battery=\(model.battery?.level ?? -1) recents=\(model.recents.count) transfers=\(model.transfers.all.map { "\($0.title):\($0.state)" })"
            if now != last { last = now; print(String(format: "%.1f ", ProcessInfo.processInfo.systemUptime) + now); fflush(stdout) }
        } }
    }
    private func run(_ line: String) {
        let p = line.split(separator: " ", maxSplits: 1).map(String.init), arg = p.count > 1 ? p[1] : ""
        switch p.first {
        case "pair": if let s = model.strangers.first { model.pair(s) }
        case "ok": model.cancelPairing()
        case "send": model.send([URL(fileURLWithPath: arg)])
        case "sendmany": model.send(arg.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
        case "save": let f = arg.split(separator: "|").map(String.init); model.transfers.save([RemoteFile(name: (f[0] as NSString).lastPathComponent, path: f[0], isFolder: f[1] == "dir", size: Int64(f[1]) ?? 0, modified: Date(timeIntervalSince1970: 0))], to: URL(fileURLWithPath: f[2]))
        case "open": if let f = model.recents.first(where: { $0.kind == .image }) { model.open(f) }
        case "cancel": model.transfers.active.forEach(model.transfers.cancel)
        case "disconnect": model.disconnect()
        case "resume": model.resume()
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "go": NotificationCenter.default.post(name: .init("debugGo"), object: arg)
        case "search": NotificationCenter.default.post(name: .init("debugSearch"), object: arg)
        case "show": _ = open(arg)
        case "snap":
            let a = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let v = open(a[0]), let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("no view"); return }
            v.cacheDisplay(in: v.bounds, to: r)
            let picture = NSImage(size: v.bounds.size)
            picture.addRepresentation(r)
            // Window backgrounds are drawn by the system, so put one behind.
            let out = NSImage(size: v.bounds.size)
            v.effectiveAppearance.performAsCurrentDrawingAppearance {
                out.lockFocus(); NSColor.windowBackgroundColor.setFill(); v.bounds.fill()
                picture.draw(in: v.bounds); out.unlockFocus()
            }
            try? NSBitmapImageRep(data: out.tiffRepresentation!)!.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[1])); print("snapped"); fflush(stdout)
        case "wifi": model.pretendNoWiFi(arg == "off")
        case "blocked": model.pretendBlocked()
        case "reply": let a = arg.components(separatedBy: "=>"); model.link?.reply(to: a[0], text: a[1])
        case "dismiss": model.link?.dismissNotification(arg)
        case "notes":
            UNUserNotificationCenter.current().getNotificationSettings { print("NOTIFY status=\($0.authorizationStatus.rawValue) alerts=\($0.alertSetting.rawValue)"); fflush(stdout) }
            UNUserNotificationCenter.current().getDeliveredNotifications { n in print("SHOWN \(n.filter { $0.request.identifier.contains("actest") }.map { $0.request.content.title + "/" + $0.request.content.subtitle + "/" + $0.request.content.body + "/" + $0.request.content.categoryIdentifier })"); fflush(stdout) }
        case "check": Task { await updates.check(quietly: false); print("UPDATE \(UpdateChecker.version) -> \(updates.available?.version ?? "none") status=\(updates.status ?? "-")"); fflush(stdout) }
        case "install": Task { await updates.install(); print("INSTALL status=\(updates.status ?? "-")"); fflush(stdout) }
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
}
#endif

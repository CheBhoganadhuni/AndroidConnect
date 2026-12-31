import AppKit
import BridgeCore
import UserNotifications

/// Mac notifications for things that happen on the phone.
@MainActor final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onReply: ((String, String) -> Void)?
    var onDismiss: ((String) -> Void)?
    var onMute: ((String, String) -> Void)?
    var onSave: (([RemoteFile]) -> Void)?
    private var center: UNUserNotificationCenter { .current() }

    func start() {
        center.delegate = self
        let mute = UNNotificationAction(identifier: "mute", title: "Mute This App")
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Message")
        center.setNotificationCategories([
            .init(identifier: "phone", actions: [mute], intentIdentifiers: [], options: .customDismissAction),
            .init(identifier: "phone-reply", actions: [reply, mute], intentIdentifiers: [], options: .customDismissAction),
            .init(identifier: "files", actions: [.init(identifier: "save", title: "Save to Mac")], intentIdentifiers: []),
            .init(identifier: "saved", actions: [], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func post(_ id: String, _ title: String, _ body: String, subtitle: String = "", category: String = "", info: [String: Any] = [:], sound: Bool = true, image: Data? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title; c.subtitle = subtitle; c.body = body; c.categoryIdentifier = category; c.userInfo = info
        if sound { c.sound = .default }
        if let image {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            if (try? image.write(to: url)) != nil, let a = try? UNNotificationAttachment(identifier: "", url: url) { c.attachments = [a] }
        }
        center.add(.init(identifier: id, content: c, trigger: nil))
    }

    func show(_ n: PhoneNotification) {
        post("phone:" + n.key, n.app, n.text, subtitle: n.title, category: n.canReply ? "phone-reply" : "phone",
             info: ["key": n.key, "package": n.package, "app": n.app])
    }
    func remove(key: String) { center.removeDeliveredNotifications(withIdentifiers: ["phone:" + key]) }

    func newFiles(_ files: [RemoteFile], preview: Data?) {
        guard let first = files.first else { return }
        let size = ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + $1.size }, countStyle: .file)
        post("files:" + first.path, files.count == 1 ? "New on your phone" : "\(files.count) new files on your phone",
             files.count == 1 ? "\(first.name), \(size)" : size, category: "files",
             info: ["files": files.map { ["name": $0.name, "path": $0.path, "size": $0.size, "modified": $0.modified.timeIntervalSince1970] as [String: Any] }], image: preview)
    }

    func finished(_ t: Transfer) {
        if case .failed(let why) = t.state { post(t.id.uuidString, "Couldn't transfer \(t.title)", why); return }
        post(t.id.uuidString, t.direction == .toMac ? "Saved to your Mac" : "Sent to your phone", t.title,
             category: "saved", info: ["paths": t.results.map(\.path)], sound: false)
    }
    func replyFailed(_ text: String) { post(UUID().uuidString, "Your reply wasn't sent", "The notification is gone from your phone. You wrote: \(text)") }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        let info = r.notification.request.content.userInfo
        let action = r.actionIdentifier, typed = (r as? UNTextInputNotificationResponse)?.userText
        let files = (info["files"] as? [[String: Any]] ?? []).compactMap { d -> RemoteFile? in
            guard let name = d["name"] as? String, let path = d["path"] as? String else { return nil }
            return RemoteFile(name: name, path: path, isFolder: false, size: (d["size"] as? NSNumber)?.int64Value ?? 0, modified: Date(timeIntervalSince1970: d["modified"] as? Double ?? 0))
        }
        let key = info["key"] as? String, package = info["package"] as? String, app = info["app"] as? String, paths = info["paths"] as? [String] ?? []
        await MainActor.run {
            if let key {
                switch action {
                case "reply": if let typed, !typed.isEmpty { onReply?(key, typed) }
                case "mute": if let package { onMute?(package, app ?? package) }
                case UNNotificationDismissActionIdentifier: onDismiss?(key)
                default: break
                }
            } else if !files.isEmpty { onSave?(files) }
            else if !paths.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) }) }
        }
    }
}

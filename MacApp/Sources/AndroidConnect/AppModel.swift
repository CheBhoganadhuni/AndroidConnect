import AppKit
import BridgeCore
import Network

/// Ties everything together: finds the phone, keeps the link alive and hands events to the right place.
@MainActor final class AppModel: ObservableObject {
    enum Phase: Equatable { case looking, connecting(String), connected, paused }
    struct Pairing: Equatable { let name: String; var code: String?; var error: String? }

    @Published private(set) var phase = Phase.looking
    @Published private(set) var link: PhoneLink?
    @Published private(set) var phoneName = ""
    @Published private(set) var battery: (level: Int, charging: Bool)?
    @Published private(set) var volumes: [Volume] = []
    @Published private(set) var recents: [RemoteFile] = []
    /// The phone's home screen picture, kept while the app runs so a quick reconnect doesn't flash.
    @Published private(set) var wallpaper: NSImage?
    private var wallpaperId = -1, wallpaperPhone = ""
    /// Phones nearby that haven't said yes to this Mac.
    @Published private(set) var strangers: [FoundPhone] = []
    @Published private(set) var paired: [PairedPhone] = []
    @Published var pairing: Pairing?
    @Published private(set) var notice: String?
    /// macOS is keeping us off the local network. Only the user can change that, in System Settings.
    @Published private(set) var blocked = false
    private var failures = 0
    @Published private(set) var route: FoundPhone.Route?

    enum Banner { case connected(String), disconnected(String), copied }
    var onBanner: ((Banner) -> Void)?
    let settings = Settings()
    let transfers: TransferCenter
    let previews = Previews()
    private let store: PairedPhones
    private let finder: PhoneFinder
    private let clipboard = MacClipboard()
    private let notifier = Notifier()
    private let network = NWPathMonitor()
    private var watchCable: Task<Void, Never>?
    private var switching = false
    private var attempt: Task<Void, Never>?
    private var pairTask: Task<Void, Never>?

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Android Connect", isDirectory: true)
        store = PairedPhones(folder: folder)
        finder = PhoneFinder(store: store)
        transfers = TransferCenter(settings: settings, folder: folder)
        paired = store.all

        finder.onChange = { [weak self] in self?.consider($0) }
        finder.onBlocked = { [weak self] in if self?.blocked != $0 { self?.blocked = $0 } }
        clipboard.onCopy = { [weak self] text in guard let self, self.settings.syncClipboard else { return }; self.link?.sendClipboard(text) }
        transfers.onFinished = { [weak self] t in self?.notifier.finished(t) }
        transfers.onUploaded = { [weak self] in self?.refreshRecents() }
        notifier.onReply = { [weak self] key, text in
            guard let self else { return }
            if let link = self.link { link.reply(to: key, text: text) } else { self.notifier.replyFailed(text) }
        }
        notifier.onDismiss = { [weak self] in self?.link?.dismissNotification($0) }
        notifier.onMute = { [weak self] in self?.settings.mute($0, name: $1) }
        notifier.onSave = { [weak self] in self?.transfers.save($0) }
        notifier.start()

        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let link = self.link { await link.checkAfterWake() } else { self.finder.lookNow() }
            }
        }
        // The network just changed, so find out now whether the phone is still there instead of waiting for silence.
        network.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, let link = self.link, self.route != .usb else { return }
                await link.checkAfterWake()
            }
        }
        network.start(queue: .global(qos: .utility))
        finder.useCable = settings.useCable
        finder.start()
        // Files opened for a quick look last time aren't needed any more.
        try? FileManager.default.removeItem(at: Self.quickLook)
    }
    private static let quickLook = FileManager.default.temporaryDirectory.appendingPathComponent("Android Connect Previews", isDirectory: true)
    private var lost: Task<Void, Never>?

    // MARK: Connecting

    func setUseCable(_ on: Bool) { settings.useCable = on; finder.useCable = on; finder.lookNow() }
    #if DEBUG
    func pretendBlocked() { blocked = true }
    func pretendNoWiFi(_ on: Bool) {
        finder.pretendNoWiFi = on
        if on, route != .usb { link?.close() }
    }
    #endif

    private func consider(_ found: [FoundPhone]) {
        let known = Set(store.all.map(\.id))
        strangers = found.filter { !known.contains($0.id) }
        guard phase == .looking, attempt == nil, pairing == nil else { return }
        guard var next = found.filter({ known.contains($0.id) }).min(by: { $0.route.rawValue < $1.route.rawValue }), let phone = store.find(next.id) else { return }
        attempt = Task {
            if next.route != .usb, finder.canUseCable {
                // Wi-Fi often answers first, but a cable is much faster. Give it a moment to show up.
                try? await Task.sleep(nanoseconds: 700_000_000)
                next = finder.phones.first { $0.id == next.id } ?? next
            }
            // Don't flash "Connecting" over and over when it can't work yet.
            if next.route == .usb || (!blocked && failures < 3) { phase = .connecting(phone.name) }
            do {
                let link = try await PhoneLink.connect(phone, at: next.endpoint, store: store)
                if phase == .paused { link.close() } else { attached(link, next.route) }
            } catch {
                if phase != .paused { phase = .looking }
                failures += 1
                switch error as? BridgeError {
                case .networkBlocked?: blocked = true
                case .refused("unpaired", _)?, .wrongPhone?:
                    store.forget(phone.id); paired = store.all
                    notice = "\(phone.name) needs to allow this Mac again"
                case .refused(_, let message)?: notice = message
                default: if failures >= 3 { notice = "Found \(phone.name) but couldn't reach it. A VPN or firewall may be in the way." }
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            attempt = nil
            if link == nil { consider(finder.phones) }
        }
    }

    /// While on Wi-Fi, moves to the cable once one is plugged in and nothing is being copied.
    private func lookForCable() {
        watchCable?.cancel()
        guard route != .usb else { return }
        watchCable = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled, let old = link, let phone = store.find(old.phone.id) else { return }
                guard transfers.active.isEmpty, let cable = await finder.onCable(phone.id), !Task.isCancelled, link === old, transfers.active.isEmpty else { continue }
                switching = true
                let new = try? await PhoneLink.connect(phone, at: cable.endpoint, store: store)
                switching = false
                if let new, phase != .paused {
                    attached(new, .usb); old.close()
                    return
                }
                new?.close()
                // The phone may already have dropped the old connection for the new one.
                if link === old, await !old.isAlive(within: 14) { detached(); return }
            }
        }
    }

    private func attached(_ link: PhoneLink, _ route: FoundPhone.Route) {
        let moved = self.link != nil
        finder.stop()
        self.link = link; self.route = route
        phase = .connected; failures = 0; if route != .usb { blocked = false }; phoneName = link.info.name; notice = nil; strangers = []; paired = store.all
        transfers.link = link
        // A quick drop and return isn't worth interrupting anyone about.
        if lost == nil, !moved { onBanner?(.connected(phoneName)) }
        lost?.cancel(); lost = nil
        if settings.syncClipboard { clipboard.start() }
        Task {
            for await event in link.events { handle(event) }
            if self.link === link, !switching { detached() }
        }
        Task { if let v = try? await link.volumes(), self.link === link { volumes = v } }
        refreshRecents()
        refreshWallpaper()
        lookForCable()
    }

    /// Also runs when the panel opens, so a new wallpaper shows up without reconnecting.
    func refreshWallpaper() {
        guard let link else { return }
        if wallpaperPhone != link.phone.id { wallpaper = nil; wallpaperId = -1; wallpaperPhone = link.phone.id }
        Task {
            do {
                let new = try await link.wallpaper(have: wallpaperId)
                guard self.link === link, let data = new.data else { return }
                wallpaper = NSImage(data: data); wallpaperId = wallpaper == nil ? -1 : new.id
            } catch BridgeError.refused {
                // None to show, or an older phone app. The logo stands in.
                if self.link === link { wallpaper = nil; wallpaperId = -1 }
            } catch {}
        }
    }

    private func detached() {
        watchCable?.cancel()
        link = nil; route = nil; transfers.link = nil; battery = nil; volumes = []; recents = []
        clipboard.stop()
        guard phase != .paused else { return }
        phase = .looking; finder.start()
        lost = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            lost = nil; onBanner?(.disconnected(phoneName))
        }
    }

    func disconnect() {
        phase = .paused
        finder.stop(); strangers = []
        link?.close()
        if link == nil { attempt?.cancel() }
    }
    func resume() {
        notice = nil; failures = 0
        if phase == .paused { phase = .looking; finder.start() } else { finder.lookNow() }
    }

    func pair(_ phone: FoundPhone) {
        pairing = Pairing(name: phone.name)
        pairTask = Task {
            do {
                _ = try await PhoneLink.pair(phone.endpoint, store: store) { code in Task { @MainActor in self.pairing?.code = code } }
                paired = store.all
                pairing = nil
                consider(finder.phones.isEmpty ? [phone] : finder.phones)
            } catch {
                if !Task.isCancelled { pairing?.error = error.localizedDescription }
            }
        }
    }
    func cancelPairing() { pairTask?.cancel(); pairing = nil }

    func forget(_ phone: PairedPhone) {
        store.forget(phone.id); paired = store.all
        if link?.phone.id == phone.id { link?.close() }
    }

    // MARK: Events

    private func handle(_ event: PhoneEvent) {
        #if DEBUG
        if case .notification(let n) = event { print("NOTE \(n.package)|\(n.canReply)|\(n.key)"); fflush(stdout) }
        #endif
        switch event {
        case .battery(let level, let charging): battery = (level, charging)
        case .clipboard(let text): if settings.syncClipboard && !text.isEmpty { clipboard.set(text); onBanner?(.copied) }
        case .shared(let items): transfers.receive(items)
        case .notification(let n): if settings.phoneNotifications && settings.mutedApps[n.package] == nil { notifier.show(n) }
        case .notificationRemoved(let key): notifier.remove(key: key)
        case .replyFailed(let text): notifier.replyFailed(text)
        case .newFiles(let files):
            refreshRecents()
            guard settings.fileAlerts else { return }
            Task {
                let image = files.count == 1 ? try? await link?.thumbnail(files[0].path, size: 512) : nil
                notifier.newFiles(files, preview: image)
            }
        }
    }

    func refreshRecents() {
        guard let link else { return }
        Task { if let r = try? await link.recent(12), self.link === link { recents = r } }
    }
    func setClipboardSync(_ on: Bool) { settings.syncClipboard = on; on && link != nil ? clipboard.start() : clipboard.stop() }

    /// Where files land when the user hasn't picked a folder.
    var inbox: String { (volumes.first?.path ?? "/storage/emulated/0") + "/AndroidConnect" }
    func send(_ urls: [URL]) { transfers.send(urls, to: inbox) }

    /// Saves a file to the user's folder and opens it from there. If it was saved before and hasn't changed, opens that copy.
    func open(_ file: RemoteFile) {
        let saved = settings.saveFolder.appendingPathComponent(TransferCenter.safe(file.name))
        if let v = try? saved.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), v.fileSize.map(Int64.init) == file.size,
           let date = v.contentModificationDate, abs(date.timeIntervalSince(file.modified)) < 2 {
            NSWorkspace.shared.open(saved); return
        }
        guard link != nil else { return }
        transfers.save([file]) { if let url = $0.results.first { NSWorkspace.shared.open(url) } }
    }
    /// Fetches a file to a temporary place, for dragging it out to Finder.
    func fetch(_ file: RemoteFile, then: @escaping (URL?) -> Void) {
        guard link != nil else { return then(nil) }
        transfers.save([file], to: Self.quickLook.appendingPathComponent(UUID().uuidString, isDirectory: true)) { then($0.results.first) }
    }
}

/// Previews already fetched, so scrolling back is instant.
@MainActor final class Previews {
    private let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 800; return c }()
    private var missing = Set<String>()
    private func key(_ f: RemoteFile) -> String { "\(f.path)|\(f.modified.timeIntervalSince1970)" }

    func cached(_ f: RemoteFile) -> NSImage? { cache.object(forKey: key(f) as NSString) }
    func load(_ f: RemoteFile, from link: PhoneLink?) async -> NSImage? {
        let k = key(f)
        if let hit = cache.object(forKey: k as NSString) { return hit }
        guard let link, f.kind.hasPreview, !missing.contains(k) else { return nil }
        do {
            guard let image = NSImage(data: try await link.thumbnail(f.path, size: 320)) else { return nil }
            cache.setObject(image, forKey: k as NSString)
            return image
        } catch {
            if (error as? BridgeError)?.code == "no_thumb" { missing.insert(k) }
            return nil
        }
    }
}

enum FileKind {
    case folder, image, video, audio, document, archive, app, other
    var symbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "music.note"
        case .document: return "doc.text"
        case .archive: return "doc.zipper"
        case .app: return "app.badge"
        case .other: return "doc"
        }
    }
    var hasPreview: Bool { self == .image || self == .video || self == .audio }
}
extension RemoteFile {
    var kind: FileKind {
        if isFolder { return .folder }
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "bmp", "dng": return .image
        case "mp4", "mov", "mkv", "avi", "wmv", "3gp", "webm", "m4v": return .video
        case "mp3", "m4a", "flac", "wav", "ogg", "aac", "opus", "amr": return .audio
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "rtf", "epub", "md": return .document
        case "zip", "rar", "7z", "tar", "gz": return .archive
        case "apk": return .app
        default: return .other
        }
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
}

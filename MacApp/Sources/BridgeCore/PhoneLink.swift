import Foundation
import Network

public struct PhoneInfo: Sendable { public let id: String, name: String, model: String; let hardwareId: String? }

/// A live, trusted connection to one phone.
public final class PhoneLink: @unchecked Sendable {
    public let phone: PairedPhone
    public let info: PhoneInfo
    public let host: String?
    public let events: AsyncStream<PhoneEvent>

    private let control: SecureChannel
    private let feed: AsyncStream<PhoneEvent>.Continuation
    // Separate lanes, so a long transfer or a screen full of previews never holds up opening a folder.
    private let browsing: ChannelPool, previews: ChannelPool, transfers: ChannelPool
    private let lock = NSLock()
    private var lastHeard = Date()
    private var tasks: [Task<Void, Never>] = []

    // MARK: Before pairing

    private static func hello(_ role: String, _ store: PairedPhones, token: String = "") -> JSON {
        ["v": 2, "role": role, "macId": store.macId, "macName": Host.current().localizedName ?? "Mac", "token": token]
    }

    /// Asks an address whether it's a phone running Android Connect, and which one.
    public static func probe(_ endpoint: NWEndpoint, store: PairedPhones) async throws -> PhoneInfo {
        let c = try await SecureChannel.open(endpoint, pinned: nil, timeout: 2.5)
        defer { c.close() }
        return info(try await c.ask(hello("probe", store), timeout: 2.5))
    }
    private static func info(_ j: JSON) -> PhoneInfo { .init(id: j.string("id"), name: j.string("name"), model: j.string("model"),
        hardwareId: j.string("hardwareId").isEmpty ? nil : j.string("hardwareId")) }

    /// Asks the phone's owner to allow this Mac. `showCode` gets the digits that must match the phone's.
    public static func pair(_ endpoint: NWEndpoint, store: PairedPhones, showCode: @escaping @Sendable (String) -> Void) async throws -> PairedPhone {
        let c = try await SecureChannel.open(endpoint, pinned: nil)
        defer { c.close() }
        let commit = try await c.ask(hello("pair", store)).string("commit")
        var mine = Data(count: 16)
        guard mine.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess else {
            throw BridgeError.local("Couldn't start pairing")
        }
        guard let theirs = Data(hex: try await c.ask(["nonce": mine.hex]).string("nonce")),
              sha256([theirs]).hex == commit else { throw BridgeError.badReply }
        showCode(pairCode(fingerprint: c.fingerprint, mac: mine, phone: theirs, macId: store.macId))
        let reply = try await c.limited(75) { try await c.answer() }
        let about = info(reply)
        let phone = PairedPhone(id: about.id, name: about.name, token: reply.string("token"), fingerprint: c.fingerprint, lastHost: c.remoteHost, hardwareId: about.hardwareId)
        store.save(phone)
        return phone
    }

    static func pairCode(fingerprint: Data, mac: Data, phone: Data, macId: String) -> String {
        let h = sha256([Data("ac-pair-v2".utf8), fingerprint, mac, phone, Data(macId.utf8)])
        return String(format: "%06llu", h.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000)
    }

    // MARK: Connecting

    public static func connect(_ paired: PairedPhone, at endpoint: NWEndpoint, store: PairedPhones) async throws -> PhoneLink {
        let c = try await SecureChannel.open(endpoint, pinned: paired.fingerprint)
        do {
            let about = info(try await c.ask(hello("control", store, token: paired.token), timeout: 8))
            var phone = paired
            phone.name = about.name; phone.lastHost = c.remoteHost ?? paired.lastHost
            phone.hardwareId = about.hardwareId ?? paired.hardwareId
            store.save(phone)
            return PhoneLink(control: c, phone: phone, info: about, endpoint: endpoint, store: store)
        } catch { c.close(); throw error }
    }

    private init(control: SecureChannel, phone: PairedPhone, info: PhoneInfo, endpoint: NWEndpoint, store: PairedPhones) {
        self.control = control; self.phone = phone; self.info = info; host = control.remoteHost
        let open: @Sendable () async throws -> SecureChannel = {
            let c = try await SecureChannel.open(endpoint, pinned: phone.fingerprint)
            do { _ = try await c.ask(Self.hello("data", store, token: phone.token), timeout: 8); return c } catch { c.close(); throw error }
        }
        browsing = ChannelPool(limit: 2, opener: open)
        previews = ChannelPool(limit: 3, opener: open)
        transfers = ChannelPool(limit: 2, opener: open)
        (events, feed) = AsyncStream.makeStream(of: PhoneEvent.self)

        tasks.append(Task { [weak self] in
            while let message = try? await control.receive() {
                guard let self else { return }
                self.lock.withLock { self.lastHeard = Date() }
                if let event = PhoneEvent(message) { self.feed.yield(event) }
            }
            self?.close()
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, await self.isAlive(within: 14) else { return }
            }
        })
    }

    /// Pings the phone, and closes the link if it has been silent for too long.
    @discardableResult public func isAlive(within seconds: TimeInterval) async -> Bool {
        if lock.withLock({ Date().timeIntervalSince(lastHeard) }) > seconds { close(); return false }
        try? await control.send(["type": "ping"])
        return !control.isClosed
    }

    /// After the Mac wakes, finds out within two seconds whether the old connection survived.
    public func checkAfterWake() async {
        let before = Date()
        try? await control.send(["type": "ping"])
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        if lock.withLock({ lastHeard }) < before { close() }
    }

    /// Ends the link; `events` finishes too, which is how the app hears about it.
    public func close() {
        control.close()
        tasks.forEach { $0.cancel() }
        feed.finish()
        Task { await browsing.closeAll(); await previews.closeAll(); await transfers.closeAll() }
    }

    // MARK: Small messages

    private func tell(_ json: JSON) { Task { try? await control.send(json) } }
    public func sendClipboard(_ text: String) { tell(["type": "clipboard", "text": text]) }
    public func dismissNotification(_ key: String) { tell(["type": "notification_dismiss", "key": key]) }
    public func reply(to key: String, text: String) { tell(["type": "notification_reply", "key": key, "text": text]) }

    // MARK: Browsing

    public func volumes() async throws -> [Volume] { Volume.list(try await browse(["op": "info"])["volumes"]) }
    public func list(_ path: String) async throws -> [RemoteFile] { RemoteFile.list(try await browse(["op": "list", "path": path])["items"]) }
    public func recent(_ limit: Int) async throws -> [RemoteFile] { RemoteFile.list(try await browse(["op": "recent", "limit": limit])["items"]) }
    public func files(ofType type: String) async throws -> [RemoteFile] { RemoteFile.list(try await browse(["op": "type", "type": type, "limit": 2000])["items"]) }
    public func search(_ text: String) async throws -> [RemoteFile] { RemoteFile.list(try await browse(["op": "search", "query": text, "limit": 500])["items"]) }
    public func createFolder(_ name: String, in dir: String) async throws -> String { try await browse(["op": "mkdir", "dir": dir, "name": name]).string("path") }
    public func tree(_ path: String) async throws -> [TreeFile] {
        (try await browse(["op": "tree", "path": path], timeout: 90)["files"] as? [JSON] ?? []).map {
            .init(path: $0.string("path"), relative: $0.string("rel"), size: $0.int64("size"), modified: $0.int64("modified"))
        }
    }
    private func browse(_ json: JSON, timeout: TimeInterval = 25) async throws -> JSON {
        try await browsing.use { try await $0.ask(json, timeout: timeout) }
    }

    public func thumbnail(_ path: String, size: Int) async throws -> Data {
        try await previews.use { c in
            try await c.limited(20) {
                let head = try await c.ask(["op": "thumb", "path": path, "size": size])
                let count = Int(head.int64("size"))
                guard (1...8_000_000).contains(count) else { throw BridgeError.badReply }
                return try await c.read(exactly: count)
            }
        }
    }

    /// The phone's home screen picture. `data` is nil if `have` is still the current one. Throws if there's nothing to show.
    public func wallpaper(have: Int) async throws -> (id: Int, data: Data?) {
        try await previews.use { c in
            try await c.limited(20) {
                let head = try await c.ask(["op": "wallpaper", "have": have])
                let count = Int(head.int64("size"))
                guard (0...4_000_000).contains(count) else { throw BridgeError.badReply }
                return (Int(head.int64("id")), count == 0 ? nil : try await c.read(exactly: count))
            }
        }
    }

    // MARK: Transfers

    public typealias ProgressHandler = @Sendable (_ done: Int64, _ total: Int64) -> Void
    private static let chunk = 1 << 20
    /// If no bytes move for this long, the transfer has stalled.
    private static let stall: TimeInterval = 25

    /// Downloads into `partial`, carrying on from whatever is already there.
    public func download(_ path: String, into partial: URL, progress: @escaping ProgressHandler) async throws -> (name: String, modified: Date?) {
        try await transfers.use { c in
            if !FileManager.default.fileExists(atPath: partial.path) { FileManager.default.createFile(atPath: partial.path, contents: nil) }
            let file = try FileHandle(forWritingTo: partial)
            defer { try? file.close() }
            var done = Int64(try file.seekToEnd())
            let head: JSON
            do { head = try await c.ask(["op": "get", "path": path, "offset": done]) }
            catch BridgeError.refused("bad_offset", _) {
                try file.truncate(atOffset: 0); done = 0
                head = try await c.ask(["op": "get", "path": path, "offset": 0])
            }
            let total = head.int64("size")
            progress(done, total)
            while done < total {
                let want = Int(min(Int64(Self.chunk), total - done))
                let data = try await c.limited(Self.stall) { try await c.read(atLeast: min(want, 256 << 10), atMost: want) }
                do { try file.write(contentsOf: data) } catch { throw BridgeError.local("Couldn't save to this Mac. Is the disk full?") }
                done += Int64(data.count)
                progress(done, total)
            }
            let stamp = head.int64("modified")
            return (head.string("name"), stamp > 0 ? Date(timeIntervalSince1970: Double(stamp) / 1000) : nil)
        }
    }

    /// Uploads one file. The same `id` lets a broken upload carry on later. Returns its path on the phone.
    public func upload(_ url: URL, to dir: String, id: String, progress: @escaping ProgressHandler) async throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
        // Check it can be read before promising the phone any bytes.
        guard values.isRegularFile == true, let file = try? FileHandle(forReadingFrom: url) else {
            throw BridgeError.local("Couldn't read \(url.lastPathComponent)")
        }
        defer { try? file.close() }
        let total = Int64(try file.seekToEnd())
        return try await transfers.use { c in
            let head = try await c.ask(["op": "put", "dir": dir, "name": url.lastPathComponent.precomposedStringWithCanonicalMapping, "size": total, "id": id,
                                        "modified": Int64((values.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000)])
            var done = head.int64("offset")
            try file.seek(toOffset: UInt64(done))
            progress(done, total)
            while done < total {
                guard let data = try file.read(upToCount: Int(min(Int64(Self.chunk), total - done))), !data.isEmpty else {
                    throw BridgeError.local("\(url.lastPathComponent) changed while it was being sent")
                }
                try await c.limited(Self.stall) { try await c.write(data) }
                done += Int64(data.count)
                progress(done, total)
            }
            return try await c.limited(60) { try await c.answer() }.string("path")
        }
    }
}

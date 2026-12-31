import AppKit
import BridgeCore

/// One thing the user asked to move: a file, a folder or a whole selection.
@MainActor final class Transfer: ObservableObject, Identifiable {
    enum Direction { case toMac, toPhone }
    enum State: Equatable { case queued, running, waitingForPhone, done, failed(String), cancelled }

    let id = UUID()
    let direction: Direction
    let title: String
    let phoneId: String
    @Published fileprivate(set) var state = State.queued
    @Published fileprivate(set) var done: Int64 = 0
    @Published fileprivate(set) var total: Int64 = 0
    @Published fileprivate(set) var bytesPerSecond: Double = 0
    /// What to show in Finder once it has arrived.
    fileprivate(set) var results: [URL] = []
    var isActive: Bool { [.queued, .running, .waitingForPhone].contains(state) }
    var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : (state == .done ? 1 : 0) }

    fileprivate var task: Task<Void, Never>?
    fileprivate var run: @MainActor (Transfer, PhoneLink) async throws -> Void
    /// Called once it's over, however it ended. `results` is empty unless something arrived.
    fileprivate var onDone: ((Transfer) -> Void)?
    private var sample: (at: Date, bytes: Int64)?

    fileprivate init(_ title: String, _ direction: Direction, phoneId: String, run: @escaping @MainActor (Transfer, PhoneLink) async throws -> Void) {
        self.title = title; self.direction = direction; self.phoneId = phoneId; self.run = run
    }

    fileprivate func moved(to bytes: Int64) {
        done = bytes
        let now = Date()
        guard let s = sample else { sample = (now, bytes); return }
        let gap = now.timeIntervalSince(s.at)
        guard gap >= 0.5 else { return }
        let speed = Double(max(0, bytes - s.bytes)) / gap
        bytesPerSecond = bytesPerSecond == 0 ? speed : bytesPerSecond * 0.6 + speed * 0.4
        sample = (now, bytes)
    }
    fileprivate func resetSpeed() { sample = nil; bytesPerSecond = 0 }
}

/// Runs transfers two at a time. If the phone drops out they wait, then carry on where they stopped.
@MainActor final class TransferCenter: ObservableObject {
    @Published private(set) var all: [Transfer] = []
    var link: PhoneLink? { didSet { if link != nil { wake() } } }
    var onFinished: ((Transfer) -> Void)?
    var onUploaded: (() -> Void)?
    private let settings: Settings
    private let partials: URL

    var active: [Transfer] { all.filter(\.isActive) }

    init(settings: Settings, folder: URL) {
        self.settings = settings
        partials = folder.appendingPathComponent("Partial", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: partials, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-7 * 86400)
        for f in (try? fm.contentsOfDirectory(at: partials, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where ((try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) < old { try? fm.removeItem(at: f) }
    }

    // MARK: Starting

    func save(_ files: [RemoteFile], to folder: URL? = nil, onDone: ((Transfer) -> Void)? = nil) {
        guard let link, !files.isEmpty else { return }
        let folder = folder ?? settings.saveFolder
        var finished = Set<String>()           // survives a reconnect, so nothing is fetched twice
        var folders: [String: URL] = [:]
        let t = Transfer(files.count == 1 ? files[0].name : "\(files.count) items", .toMac, phoneId: link.phone.id) { [partials] t, link in
            struct Job { let path: String, key: String, size: Int64, folder: String?, relative: String }
            var jobs: [Job] = []
            for f in files {
                if f.isFolder {
                    jobs += try await link.tree(f.path).map { Job(path: $0.path, key: "\($0.path)|\($0.size)|\($0.modified)", size: $0.size, folder: f.path, relative: $0.relative) }
                } else {
                    jobs.append(Job(path: f.path, key: "\(f.path)|\(f.size)|\(f.modified.timeIntervalSince1970)", size: f.size, folder: nil, relative: f.name))
                }
            }
            t.total = jobs.reduce(0) { $0 + $1.size }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for f in files where f.isFolder && folders[f.path] == nil {
                let made = Self.free(folder.appendingPathComponent(Self.safe(f.name), isDirectory: true))
                try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
                folders[f.path] = made; t.results.append(made)
            }
            var base = jobs.filter { finished.contains($0.path) }.reduce(0) { $0 + $1.size }
            for job in jobs where !finished.contains(job.path) {
                let partial = partials.appendingPathComponent(String(sha256Hex(Data((link.phone.id + job.key).utf8)).prefix(40)))
                let start = base
                let got = try await link.download(job.path, into: partial) { done, _ in Task { @MainActor in if t.state == .running { t.moved(to: max(t.done, start + done)) } } }
                var target = folder
                if let root = job.folder { target = folders[root]!; job.relative.split(separator: "/").dropLast().forEach { target.appendPathComponent(Self.safe(String($0)), isDirectory: true) } }
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let wanted = target.appendingPathComponent(Self.safe(job.folder == nil ? got.name : (job.relative as NSString).lastPathComponent))
                // Off the main thread: moving to another disk means copying the whole file.
                let final = try await Task.detached { try Self.place(partial, at: wanted, modified: got.modified) }.value
                if job.folder == nil { t.results.append(final) }
                finished.insert(job.path); base += job.size
            }
        }
        t.onDone = onDone
        add(t)
    }

    func send(_ urls: [URL], to dir: String) {
        guard let link, !urls.isEmpty else { return }
        var finished = Set<URL>()
        var folders: [URL: String] = [:]
        let t = Transfer(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items", .toPhone, phoneId: link.phone.id) { t, link in
            struct Job { let url: URL, size: Int64, stamp: Double, root: URL?, folder: String }
            let jobs: [Job] = try await Task.detached {
                var jobs: [Job] = []
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
                func add(_ u: URL, root: URL?, folder: String) throws {
                    let v = try u.resourceValues(forKeys: keys)
                    guard v.isRegularFile == true else { return }
                    jobs.append(Job(url: u, size: Int64(v.fileSize ?? 0), stamp: v.contentModificationDate?.timeIntervalSince1970 ?? 0, root: root, folder: folder))
                }
                for url in urls {
                    if try url.resourceValues(forKeys: keys).isDirectory == true {
                        let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
                        while let f = walk?.nextObject() as? URL {
                            // Count up from the file: the same folder can be spelled more than one way (/tmp and /private/tmp).
                            let inside = f.pathComponents.suffix(walk!.level).dropLast()
                            try add(f, root: url, folder: inside.joined(separator: "/").precomposedStringWithCanonicalMapping)
                        }
                    } else { try add(url, root: nil, folder: "") }
                }
                return jobs
            }.value
            guard !jobs.isEmpty else { throw BridgeError.local("There's nothing in there to send") }
            t.total = jobs.reduce(0) { $0 + $1.size }
            var base = jobs.filter { finished.contains($0.url) }.reduce(0) { $0 + $1.size }
            for job in jobs where !finished.contains(job.url) {
                var target = dir
                if let root = job.root {
                    if folders[root] == nil { folders[root] = try await link.createFolder(root.lastPathComponent.precomposedStringWithCanonicalMapping, in: dir) }
                    target = folders[root]! + (job.folder.isEmpty ? "" : "/" + job.folder)
                }
                let id = String(sha256Hex(Data("\(job.url.path)|\(job.size)|\(job.stamp)|\(target)".utf8)).prefix(40))
                let start = base
                _ = try await link.upload(job.url, to: target, id: id) { done, _ in Task { @MainActor in if t.state == .running { t.moved(to: max(t.done, start + done)) } } }
                finished.insert(job.url); base += job.size
            }
        }
        add(t)
    }

    /// Fetches something shared from the phone's Share menu.
    func receive(_ items: [SharedItem]) {
        save(items.map { RemoteFile(name: $0.name, path: "share:" + $0.id, isFolder: false, size: $0.size, modified: .init(timeIntervalSince1970: 0)) })
    }

    // MARK: Controls

    func cancel(_ t: Transfer) { guard t.isActive else { return }
        t.state = .cancelled; t.task?.cancel(); t.onDone?(t); wake()
    }
    func retry(_ t: Transfer) { t.state = .queued; t.resetSpeed(); wake() }
    func clearFinished() { all.removeAll { !$0.isActive } }

    // MARK: Running

    private func add(_ t: Transfer) {
        all.insert(t, at: 0)
        if all.count > 60 { all.removeAll { !$0.isActive } }
        wake()
    }

    private func wake() {
        objectWillChange.send()
        guard let link else { return }
        for t in all where t.state == .waitingForPhone { t.state = .queued }
        for t in all.reversed() where t.state == .queued && t.phoneId == link.phone.id {
            guard all.filter({ $0.state == .running }).count < 2 else { return }
            start(t, link)
        }
    }

    private func start(_ t: Transfer, _ link: PhoneLink) {
        t.state = .running; t.resetSpeed()
        t.task = Task {
            var outcome = Transfer.State.done
            do { try await t.run(t, link) } catch {
                switch error {
                case BridgeError.disconnected, BridgeError.timedOut: outcome = .waitingForPhone
                case is CancellationError: outcome = .cancelled
                default: outcome = .failed(error.localizedDescription)
                }
            }
            if t.state == .cancelled { objectWillChange.send(); return }
            t.state = outcome; t.bytesPerSecond = 0
            if outcome == .done {
                t.done = t.total
                if t.direction == .toPhone { onUploaded?() }
                if let hook = t.onDone { hook(t) } else { onFinished?(t) }
            } else if case .failed = outcome { t.onDone?(t); onFinished?(t) }
            else if outcome == .waitingForPhone, self.link === link {
                // The link itself looks fine, so this was a hiccup. Give it a moment and carry on.
                Task { try? await Task.sleep(nanoseconds: 3_000_000_000); wake() }
            }
            wake()
        }
    }

    // MARK: Names

    /// A name from the phone must never be able to point outside the folder it's meant for.
    nonisolated static func safe(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\0", with: "")
        return s.isEmpty || s == "." || s == ".." ? "Untitled" : s
    }
    /// Moves a finished download into place. Never replaces a file that's already there.
    nonisolated static func place(_ partial: URL, at wanted: URL, modified: Date?) throws -> URL {
        while true {
            let spot = free(wanted)
            do { try FileManager.default.moveItem(at: partial, to: spot) }
            catch CocoaError.fileWriteFileExists { continue }       // something else took the name just now
            if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: spot.path) }
            return spot
        }
    }
    nonisolated static func free(_ url: URL) -> URL {
        let ext = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
        var out = url, n = 1
        while FileManager.default.fileExists(atPath: out.path) {
            out = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"); n += 1
        }
        return out
    }
}

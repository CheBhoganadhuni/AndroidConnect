import Foundation
import Network
import SystemConfiguration

public struct FoundPhone: Identifiable, Hashable, Sendable {
    public enum Route: Int, Sendable { case usb, wifi, direct }
    public let id: String, name: String, route: Route
    public let endpoint: NWEndpoint
}

/**
 Looks for phones every way that might work, all at once:

  - Bonjour, on shared Wi-Fi
  - the router's address, because on a phone's hotspot the router *is* the phone, and Android
    doesn't announce itself there
  - the address each paired phone had last time
  - a USB cable, if the Android developer tool `adb` is installed
 */
@MainActor public final class PhoneFinder {
    public var onChange: (([FoundPhone]) -> Void)?

    /// Told whether macOS is keeping this app off the local network.
    public var onBlocked: ((Bool) -> Void)?
    /// Whether to look for a phone on a USB cable.
    public var useCable = true
    public var canUseCable: Bool { useCable && adb.tool != nil }

    private let store: PairedPhones
    private var browser: NWBrowser?
    private var monitor: NWPathMonitor?
    private var loop: Task<Void, Never>?
    private var announced: [String: FoundPhone] = [:]
    private var probed: [String: (phone: FoundPhone, seen: Date)] = [:]
    private var since = Date()
    private let adb = ADB()

    public init(store: PairedPhones) { self.store = store }

    public var phones: [FoundPhone] {
        var best: [String: FoundPhone] = [:]
        for p in probed.values.map(\.phone) + announced.values where p.route.rawValue < (best[p.id]?.route.rawValue ?? 9) { best[p.id] = p }
        return best.values.sorted { $0.name < $1.name }
    }

    public func start() {
        guard loop == nil else { return }
        since = Date()
        startBrowser()
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in Task { @MainActor in self?.lookNow() } }
        m.start(queue: .global(qos: .utility))
        monitor = m
        runLoop()
    }

    public func stop() {
        loop?.cancel(); loop = nil
        browser?.cancel(); browser = nil
        monitor?.cancel(); monitor = nil
        announced = [:]; probed = [:]
    }

    /// Something changed (network, wake, the user asked), so look again right away.
    public func lookNow() {
        guard loop != nil else { return }
        since = Date()
        runLoop()
    }

    /// The given phone, if it's on a cable right now. Works whether or not the search is running.
    public func onCable(_ id: String) async -> FoundPhone? {
        guard canUseCable, await adb.forward() else { return nil }
        let at = NWEndpoint.hostPort(host: "127.0.0.1", port: .init(rawValue: bridgePort)!)
        guard let about = try? await PhoneLink.probe(at, store: store), about.id == id else { return nil }
        return FoundPhone(id: id, name: about.name, route: .usb, endpoint: at)
    }

    private func startBrowser() {
        #if DEBUG
        if pretendNoWiFi { return }
        #endif
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: bridgeServiceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let phones: [FoundPhone] = results.compactMap { r in
                guard case .service(let name, _, _, _) = r.endpoint, case .bonjour(let txt) = r.metadata, let id = txt["id"] else { return nil }
                return FoundPhone(id: id, name: name, route: .wifi, endpoint: r.endpoint)
            }
            Task { @MainActor in
                guard let self, self.loop != nil else { return }
                self.announced = Dictionary(phones.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                self.onChange?(self.phones)
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.loop != nil else { return }
                self.browser?.cancel(); self.startBrowser()
            }
        }
        b.start(queue: .global(qos: .userInitiated))
        browser = b
    }

    #if DEBUG
    /// Pretends Wi-Fi and the hotspot are gone, so tests don't have to cut the Mac's internet.
    public var pretendNoWiFi = false { didSet { probed = [:]; announced = [:]; browser?.cancel(); if loop != nil, !pretendNoWiFi { startBrowser() }; lookNow() } }
    #endif

    private func runLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.probeKnownPlaces()
                // Eager at first, then relaxed, so an idle Mac isn't kept busy.
                let wait: UInt64 = Date().timeIntervalSince(self.since) < 60 ? 2 : 6
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            }
        }
    }

    private func probeKnownPlaces() async {
        let store = self.store
        var places = Self.routers().map { ($0, FoundPhone.Route.direct) }
        places += store.all.compactMap(\.lastHost).filter { h in h != "127.0.0.1" && !places.contains { $0.0 == h } }.map { ($0, .direct) }
        #if DEBUG
        if pretendNoWiFi { places = [] }
        #endif
        if useCable, await adb.forward() { places.append(("127.0.0.1", .usb)) }
        guard !Task.isCancelled else { return }
        var blocked = false, answered = false
        await withTaskGroup(of: Result<FoundPhone, Error>?.self) { group in
            for (host, route) in places {
                group.addTask {
                    let at = NWEndpoint.hostPort(host: .init(host), port: .init(rawValue: bridgePort)!)
                    do {
                        let about = try await PhoneLink.probe(at, store: store)
                        return about.id.isEmpty ? nil : .success(FoundPhone(id: about.id, name: about.name, route: route, endpoint: at))
                    } catch { return .failure(error) }
                }
            }
            for await result in group {
                if case .failure(BridgeError.networkBlocked)? = result { blocked = true }
                guard case .success(let found)? = result, !Task.isCancelled else { continue }
                if found.route != .usb { answered = true }
                probed["\(found.id)\(found.route)"] = (found, Date())
                onChange?(phones)
            }
        }
        guard !Task.isCancelled else { return }
        if blocked || answered { onBlocked?(blocked && !answered) }
        let count = probed.count
        probed = probed.filter { Date().timeIntervalSince($0.value.seen) < 15 }
        if probed.count != count { onChange?(phones) }
    }

    /// Router addresses of every active network, not only the main one, so a VPN doesn't hide the phone.
    private nonisolated static func routers() -> [String] {
        guard let s = SCDynamicStoreCreate(nil, "AndroidConnect" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(s, "State:/Network/Service/.*/IPv4" as CFString) as? [String] else { return [] }
        return Array(Set(keys.compactMap { (SCDynamicStoreCopyValue(s, $0 as CFString) as? [String: Any])?["Router"] as? String }))
    }
}

/// USB through Android's developer tool. Does nothing on Macs that don't have it.
private actor ADB {
    nonisolated let tool: String? = {
        let env = ProcessInfo.processInfo.environment
        let sdks: [String?] = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], NSHomeDirectory() + "/Library/Android/sdk"]
        var folders: [String] = sdks.compactMap { $0 }.map { $0 + "/platform-tools" }
        folders += ["/opt/homebrew/bin", "/usr/local/bin"]
        return folders.map { $0 + "/adb" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// Links a local port to the phone on the cable. True if there is one.
    func forward() async -> Bool {
        guard let tool, let list = await run(tool, ["devices"]) else { return false }
        var serial: String?
        for line in list.split(separator: "\n").dropFirst() {
            let parts: [String] = line.split(separator: "\t").map(String.init)
            guard parts.count == 2, parts[1] == "device" else { continue }
            // Emulators and phones attached over Wi-Fi aren't on the cable.
            let name = parts[0]
            if name.hasPrefix("emulator-") || name.contains(":") || name.contains("._") { continue }
            serial = name; break
        }
        guard let serial else { return false }
        return await run(tool, ["-s", serial, "forward", "tcp:\(bridgePort)", "tcp:\(bridgePort)"]) != nil
    }

    private func run(_ tool: String, _ args: [String]) async -> String? {
        await withCheckedContinuation { done in
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
            p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
            p.terminationHandler = { p in
                let text = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
                done.resume(returning: p.terminationStatus == 0 ? text : nil)
            }
            do { try p.run() } catch { p.terminationHandler = nil; done.resume(returning: nil); return }
            // adb can hang while its server restarts.
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if p.isRunning { p.terminate() } }
        }
    }
}

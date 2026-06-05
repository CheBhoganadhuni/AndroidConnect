import Foundation

/// Detects USB-connected Android devices via ADB and sets up port forwarding
/// so the rest of the app connects to the Android service at 127.0.0.1.
///
/// Requirements (one-time setup on the phone):
///   - Developer Options → USB Debugging enabled
///   - "Always allow from this computer" tapped on first connect
///   - Android Connect service running (same tap as Wi-Fi)
///
/// The Android service has no idea it's on USB vs Wi-Fi — it's just a TCP
/// connection. File transfer, clipboard sync, notifications, battery — all
/// work identically.
final class USBDiscovery {

    weak var delegate: DeviceDiscoveryDelegate?

    private var timer: Timer?
    private var adbPath: String?
    private var stopped = true
    private var knownSerials: Set<String> = []   // accessed only on self.queue
    private let queue = DispatchQueue(label: "com.androidconnect.usb", qos: .utility)

    // MARK: - Lifecycle

    func start() {
        adbPath = findADB()
        guard adbPath != nil else { return }    // adb not installed — silent no-op
        stopped = false
        queue.async { self.poll() }             // immediate first check
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, !self.stopped else { return }
            self.queue.async { self.poll() }
        }
    }

    func stop() {
        stopped = true
        timer?.invalidate()
        timer = nil
        // Clear serials so next start() re-fires discoveryFound for still-attached devices
        queue.async { self.knownSerials.removeAll() }
    }

    // MARK: - Polling (runs on self.queue)

    private func poll() {
        guard !stopped, let adb = adbPath else { return }
        let detected = Set(listDevices(adb: adb))
        let added    = detected.subtracting(knownSerials)
        let removed  = knownSerials.subtracting(detected)

        // Clean up devices that were unplugged
        for serial in removed {
            knownSerials.remove(serial)
            removeForwarding(adb: adb, serial: serial)
            let name = "USB:\(serial)"
            DispatchQueue.main.async { [weak self] in self?.delegate?.discoveryLost(name) }
        }

        // Set up forwarding for newly attached devices
        for serial in added {
            guard setupForwarding(adb: adb, serial: serial) else { continue }
            knownSerials.insert(serial)
        }

        // Fire discoveryFound every poll cycle for all forwarded devices.
        // MenuBarController.discoveryFound guards with !client.isConnected, so this
        // is a no-op once connected — but keeps retrying if the Android service
        // wasn't running yet when the cable was first plugged in.
        if !knownSerials.isEmpty {
            let device = AndroidDevice(name: "Android (USB)", host: "127.0.0.1",
                                       port: Int(MessageProtocol.port))
            DispatchQueue.main.async { [weak self] in self?.delegate?.discoveryFound(device) }
        }
    }

    // MARK: - ADB helpers

    /// Returns serial strings of devices in "device" (authorised, ready) state.
    private func listDevices(adb: String) -> [String] {
        runADB(adb, ["devices"])
            .components(separatedBy: "\n")
            .dropFirst()                    // skip "List of devices attached" header
            .compactMap { line -> String? in
                let parts = line.components(separatedBy: "\t")
                guard parts.count >= 2,
                      parts[1].trimmingCharacters(in: .whitespaces) == "device"
                else { return nil }
                return parts[0].trimmingCharacters(in: .whitespaces)
            }
    }

    private func setupForwarding(adb: String, serial: String) -> Bool {
        runADBStatus(adb, ["-s", serial, "forward", "tcp:58000", "tcp:58000"]) &&
        runADBStatus(adb, ["-s", serial, "forward", "tcp:58001", "tcp:58001"])
    }

    private func removeForwarding(adb: String, serial: String) {
        runADBStatus(adb, ["-s", serial, "forward", "--remove", "tcp:58000"])
        runADBStatus(adb, ["-s", serial, "forward", "--remove", "tcp:58001"])
    }

    private func runADB(_ adb: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adb)
        p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run(); p.waitUntilExit() } catch { return "" }
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    @discardableResult
    private func runADBStatus(_ adb: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: adb)
        p.arguments = args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        do { try p.run(); p.waitUntilExit() } catch { return false }
        return p.terminationStatus == 0
    }

    // MARK: - adb binary search

    private func findADB() -> String? {
        var candidates: [String] = []
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let dir = ProcessInfo.processInfo.environment[key] {
                candidates.append("\(dir)/platform-tools/adb")
            }
        }
        candidates += [
            "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

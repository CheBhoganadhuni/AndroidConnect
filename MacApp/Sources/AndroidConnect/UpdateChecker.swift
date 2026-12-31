import AppKit

/**
 Looks for a newer version on GitHub and installs it when the user agrees.

 Publishing: set the version in Resources/Info.plist, run build_mac.sh, and attach the zip it makes
 to a GitHub release tagged v<X.Y.Z>.
 */
@MainActor final class UpdateChecker: ObservableObject {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    struct Release: Equatable { let version: String, notes: String, zip: URL? }

    @Published private(set) var available: Release?
    @Published private(set) var status: String?
    @Published private(set) var busy = false
    private static let latest: URL = {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["AC_UPDATE_URL"].flatMap(URL.init) { return test }
        #endif
        return URL(string: "https://api.github.com/repos/CheBhoganadhuni/AndroidConnect/releases/latest")!
    }()
    private static func trusted(_ url: URL) -> Bool {
        #if DEBUG
        if url.host == "127.0.0.1" { return true }
        #endif
        return url.scheme == "https"
    }
    private static let page = URL(string: "https://github.com/CheBhoganadhuni/AndroidConnect/releases/latest")!

    /// `quietly` keeps failures to itself, for the daily check nobody asked for.
    func check(quietly: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        if !quietly { status = "Checking…" }
        do {
            var request = URLRequest(url: Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String else { throw Problem("GitHub didn't answer") }
            let assets = json["assets"] as? [[String: Any]] ?? []
            let zip = assets.first { ($0["name"] as? String)?.hasSuffix(".zip") == true }?["browser_download_url"] as? String
            let release = Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, notes: json["body"] as? String ?? "", zip: zip.flatMap(URL.init))
            available = Self.isNewer(release.version, than: Self.version) ? release : nil
            if !quietly { status = available == nil ? "You have the latest version" : nil }
        } catch { if !quietly { status = "Couldn't check: \(error.localizedDescription)" } }
    }

    func install() async {
        guard let release = available, !busy else { return }
        guard let zip = release.zip, Self.trusted(zip) else { NSWorkspace.shared.open(Self.page); return }
        busy = true; defer { busy = false }
        status = "Downloading \(release.version)…"
        let app = Bundle.main.bundleURL
        do {
            let (file, _) = try await URLSession.shared.download(from: zip)
            // Unpack beside the current app and check it first. The running app is only replaced by a good copy.
            let stage = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? FileManager.default.removeItem(at: stage) }
            try await run("/usr/bin/ditto", "-x", "-k", file.path, stage.path)
            guard let new = try FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
                  let about = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")),
                  about["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
                  let version = about["CFBundleShortVersionString"] as? String, Self.isNewer(version, than: Self.version)
            else { throw Problem("the download isn't a newer Android Connect") }
            try await run("/usr/bin/codesign", "--verify", "--deep", new.path)
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", "sleep 1; exec /usr/bin/open \"$0\"", app.path]
            try relaunch.run()
            NSApp.terminate(nil)
        } catch { status = "Couldn't update: \(error.localizedDescription)" }
    }

    private func run(_ tool: String, _ args: String...) async throws {
        let code: Int32 = try await withCheckedThrowingContinuation { c in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        if code != 0 { throw Problem("the download is damaged") }
    }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }
    private struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
}

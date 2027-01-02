import Foundation
import Network
import BridgeCore

// Runs the Mac's real connection code against the phone's real server code (see scripts/test_mac_link.sh).
setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments            // <java command file> <work folder> <port>
if args.count == 4, args[1] == "speed" { try await speedTest(host: args[2], state: args[3]); exit(0) }
let work = URL(fileURLWithPath: args[2]).resolvingSymlinksInPath()
let port = UInt16(args[3])!
let sd = work.appendingPathComponent("sd"), mac = work.appendingPathComponent("mac")
try? FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)

final class Phone {
    let p = Process(), input = Pipe(), output = Pipe()
    private var buffer = Data()
    init() throws {
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "exec " + (try String(contentsOfFile: args[1], encoding: .utf8)) + " '\(sd.path)' '\(work.path)/state' \(port)"]
        p.standardInput = input; p.standardOutput = output
        try p.run(); _ = until("READY")
    }
    func until(_ prefix: String) -> String {
        while true {
            while let nl = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer = Data(buffer[buffer.index(after: nl)...])
                if line.hasPrefix(prefix) { return line }
            }
            let d = output.fileHandleForReading.availableData
            if d.isEmpty { return "" }
            buffer.append(d)
        }
    }
    @discardableResult func tell(_ s: String, wait: String = "DONE") -> String {
        input.fileHandleForWriting.write(Data((s + "\n").utf8)); return until(wait)
    }
}
var failures = 0
func check(_ what: String, _ ok: Bool) { print(ok ? "  ok    \(what)" : "  FAIL  \(what)"); if !ok { failures += 1 } }
func fails(_ code: String, _ body: () async throws -> Void) async -> Bool {
    do { try await body(); return false } catch { return (error as? BridgeError)?.code == code }
}
final class Box<T>: @unchecked Sendable { var v: T; init(_ v: T) { self.v = v } }

let phone = try Phone()
let store = PairedPhones(folder: work.appendingPathComponent("macstate"))
let at = NWEndpoint.hostPort(host: "127.0.0.1", port: .init(rawValue: port)!)

let about = try await PhoneLink.probe(at, store: store)
check("finds the phone and its name", about.name == "Test Phone")
phone.tell("deny")
check("a refusal is reported as one", await fails("denied") { _ = try await PhoneLink.pair(at, store: store) { _ in } })
check("nothing is remembered after a refusal", store.all.isEmpty)
phone.tell("allow"); try await Task.sleep(nanoseconds: 5_200_000_000)
let shown = Box("")
let paired = try await PhoneLink.pair(at, store: store) { shown.v = $0 }
check("both screens show the same code", phone.tell("code", wait: "CODE") == "CODE \(shown.v)" && shown.v.count == 6)
_ = phone.until("DONE")

var link = try await PhoneLink.connect(paired, at: at, store: store)
let got = Box<[PhoneEvent]>([])
let listener = Task { [link] in for await e in link.events { got.v.append(e) } }

// Browsing during a big transfer
let big = mac.appendingPathComponent("movie.mp4")
FileManager.default.createFile(atPath: big.path, contents: nil)
let h = try FileHandle(forWritingTo: big)
for i in 0..<400 { try h.write(contentsOf: Data(repeating: UInt8(i % 251), count: 1 << 20)) }
try h.close()
let start = Date()
let up = Task { [link] in try await link.upload(big, to: sd.path, id: String(repeating: "a", count: 32)) { _, _ in } }
var slowest = 0.0, listings = 0
while listings < 30 { let t = Date(); _ = try await link.list(sd.path); slowest = max(slowest, Date().timeIntervalSince(t)); listings += 1 }
let remote = try await up.value
let upTime = Date().timeIntervalSince(start)
check(String(format: "browsing stays quick during a transfer (slowest %.0f ms)", slowest * 1000), slowest < 0.5)
print(String(format: "        upload of 400 MB: %.0f MB/s", 400 / upTime))
let partial = mac.appendingPathComponent("partial")
let t = Date()
_ = try await link.download(remote, into: partial) { _, _ in }
print(String(format: "        download of 400 MB: %.0f MB/s", 400 / Date().timeIntervalSince(t)))
check("a file survives the round trip unchanged", FileManager.default.contentsEqual(atPath: big.path, andPath: partial.path))

// Cancel and resume
try? FileManager.default.removeItem(at: partial)
let half = Task { [link] in try await link.download(remote, into: partial) { done, _ in if done > 60 << 20 { withUnsafeCurrentTask { $0?.cancel() } } } }
_ = try? await half.value
let kept = (try FileManager.default.attributesOfItem(atPath: partial.path)[.size] as! NSNumber).int64Value
let first = Box<Int64>(-1)
_ = try await link.download(remote, into: partial) { done, _ in if first.v < 0 { first.v = done } }
check("a cancelled download carries on from \(kept >> 20) MB", kept > 0 && kept < 400 << 20 && first.v == kept && FileManager.default.contentsEqual(atPath: big.path, andPath: partial.path))

check("a folder is refused, not hung", (try? await link.upload(mac, to: sd.path, id: String(repeating: "b", count: 32)) { _, _ in }) == nil)
check("the link still works afterwards", ((try? await link.list(sd.path)) ?? []).contains { $0.name == "movie.mp4" })
check("a missing file gives a clear message", await fails("not_found") { _ = try await link.download(sd.path + "/gone", into: partial) { _, _ in } })
let made = try await link.createFolder("Trip", in: sd.path)
let small = mac.appendingPathComponent("a.txt"); try Data("hello".utf8).write(to: small)
_ = try await link.upload(small, to: made + "/day 1/é", id: String(repeating: "c", count: 32)) { _, _ in }
let empty = mac.appendingPathComponent("empty.txt"); try Data().write(to: empty)
_ = try await link.upload(empty, to: made, id: String(repeating: "d", count: 32)) { _, _ in }
check("folders and empty files arrive in place", Set(try await link.tree(made).map(\.relative)) == ["day 1/é/a.txt", "empty.txt"])

phone.tell(#"push {"type":"clipboard","text":"héllo 👋"}"#)
phone.tell("share \(small.path)")
try await Task.sleep(nanoseconds: 400_000_000)
check("clipboard text arrives", got.v.contains { if case .clipboard("héllo 👋") = $0 { return true }; return false })
let shareOut = mac.appendingPathComponent("shared")
if case .shared(let items)? = got.v.last { _ = try await link.download("share:" + items[0].id, into: shareOut) { _, _ in } }
let wall = try? await link.wallpaper(have: -1), again = try? await link.wallpaper(have: 7)
check("the wallpaper arrives, and only once", wall?.data == Data("picture".utf8) && wall?.id == 7 && again?.id == 7 && again?.data == nil)
check("a shared file can be fetched", (try? String(contentsOf: shareOut, encoding: .utf8)) == "hello")
link.sendClipboard("from the mac"); try await Task.sleep(nanoseconds: 300_000_000)
check("clipboard text reaches the phone", phone.tell("events", wait: "EVENTS").contains("from the mac"))
_ = phone.until("DONE")

// The phone goes away mid-transfer. The old app was killed by this.
let doomed = Task { [link] in try await link.upload(big, to: sd.path, id: String(repeating: "e", count: 32)) { _, _ in } }
try await Task.sleep(nanoseconds: 150_000_000)
phone.tell("stop")
check("losing the phone mid-upload is an error, not a crash", (try? await doomed.value) == nil)
_ = await listener.value
check("the link reports that it ended", true)
phone.tell("start")
link = try await PhoneLink.connect(store.all[0], at: at, store: store)
check("reconnects without asking again", !(try await link.list(sd.path)).isEmpty)
// The phone freezes or walks out of range: nothing is closed, it just goes quiet.
kill(phone.p.processIdentifier, SIGSTOP)
let quiet = Date()
for await _ in link.events {}
kill(phone.p.processIdentifier, SIGCONT)
check(String(format: "silence is noticed (%.0f s)", Date().timeIntervalSince(quiet)), Date().timeIntervalSince(quiet) < 25)
phone.tell("forget"); try await Task.sleep(nanoseconds: 300_000_000)
check("a removed Mac is locked out", await fails("unpaired") { _ = try await PhoneLink.connect(store.all[0], at: at, store: store) })

// A different phone at the same address must not get our secret.
phone.tell("stop"); try FileManager.default.removeItem(at: work.appendingPathComponent("state")); phone.tell("start")
do { _ = try await PhoneLink.connect(store.all[0], at: at, store: store); check("an imposter is spotted", false) }
catch { check("an imposter is spotted", error as? BridgeError == .wrongPhone) }
// The phone app is reinstalled, so the same phone comes back with a new id
let before = work.appendingPathComponent("reinstall")
func savedAs(_ hardware: String) async throws -> Int {
    try? FileManager.default.removeItem(at: before)
    _ = try await PhoneLink.pair(at, store: PairedPhones(folder: before)) { _ in }
    let file = before.appendingPathComponent("paired-phones.json")
    let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "test-phone-0001", with: "id-before-reinstall").replacingOccurrences(of: "test-hardware", with: hardware)
    try text.write(to: file, atomically: true, encoding: .utf8)
    let again = PairedPhones(folder: before)
    _ = try await PhoneLink.pair(at, store: again) { _ in }
    return again.all.count
}
check("a reinstalled phone replaces its old entry", try await savedAs("test-hardware") == 1)
check("a different phone with the same name is kept", try await savedAs("other-hardware") == 2)

phone.tell("quit")
print(failures == 0 ? "All passed" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)

/// Pairs with a real phone (tap Allow) and measures it: LinkTest speed <ip> <state folder>
func speedTest(host: String, state: String) async throws {
    let store = PairedPhones(folder: URL(fileURLWithPath: state))
    let at = NWEndpoint.hostPort(host: .init(host), port: .init(rawValue: 58002)!)
    let about = try await PhoneLink.probe(at, store: store)
    print("found \(about.name) (\(about.model))")
    var paired = store.find(about.id)
    if paired == nil { paired = try await PhoneLink.pair(at, store: store) { print("CODE \($0)") } }
    var t = Date()
    let link = try await PhoneLink.connect(paired!, at: at, store: store)
    func ms() -> String { defer { t = Date() }; return String(format: "%.0f ms", Date().timeIntervalSince(t) * 1000) }
    print("connected in \(ms()) at \(link.host ?? "?")")
    let root = try await link.volumes()[0].path; print("volumes \(ms())")
    print("list \(try await link.list(root).count) items \(ms())")
    let recent = try await link.recent(100); print("recent \(recent.count) \(ms())")
    for k in ["images", "videos", "documents", "apks"] { print("type \(k) \(try await link.files(ofType: k).count) \(ms())") }
    print("search 100% \(try await link.search("100% a_b").count), jpg \(try await link.search("img jpg").count) \(ms())")
    let pics = try await link.files(ofType: "images").prefix(12); _ = ms()
    let got = await withTaskGroup(of: Bool.self) { g in
        for p in pics { g.addTask { (try? await link.thumbnail(p.path, size: 256)) != nil } }
        return await g.reduce(0) { $0 + ($1 ? 1 : 0) }
    }
    print("thumbs \(got)/\(pics.count) \(ms())")
    let f = URL(fileURLWithPath: state).appendingPathComponent("ac-speed-test.bin")
    var block = Data(count: 1 << 20); block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    var all = Data(); for _ in 0..<200 { all.append(block) }; try all.write(to: f)
    t = Date()
    let up = try await link.upload(f, to: root + "/AndroidConnect", id: String(repeating: "f", count: 32)) { _, _ in }
    print(String(format: "upload 200 MB: %.0f MB/s", 200 / Date().timeIntervalSince(t)))
    let back = f.appendingPathExtension("back"); try? FileManager.default.removeItem(at: back)
    t = Date()
    _ = try await link.download(up, into: back) { _, _ in }
    print(String(format: "download 200 MB: %.0f MB/s", 200 / Date().timeIntervalSince(t)))
    print("identical: \(FileManager.default.contentsEqual(atPath: f.path, andPath: back.path)) saved at \(up)")
    link.close()
}

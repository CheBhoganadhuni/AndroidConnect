import Foundation

public struct PairedPhone: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    let token: String
    let fingerprint: Data
    var lastHost: String?
    /// Survives a reinstall of the phone app, unlike `id`.
    var hardwareId: String?
}

/// Remembers which phones said yes. Stored in a file only this user can read. The Keychain would
/// ask for the login password after every update, because the app isn't signed with a paid Apple ID.
public final class PairedPhones: @unchecked Sendable {
    private struct Saved: Codable { var macId: String; var phones: [PairedPhone] }
    private let file: URL
    private let lock = NSLock()
    private var saved: Saved

    public init(folder: URL) {
        file = folder.appendingPathComponent("paired-phones.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))) ?? Saved(macId: UUID().uuidString.lowercased(), phones: [])
        lock.withLock { write() }
    }

    public var macId: String { lock.withLock { saved.macId } }
    public var all: [PairedPhone] { lock.withLock { saved.phones } }
    public func find(_ id: String) -> PairedPhone? { all.first { $0.id == id } }

    func save(_ phone: PairedPhone) {
        lock.withLock { saved.phones.removeAll { $0.id == phone.id || ($0.hardwareId != nil && $0.hardwareId == phone.hardwareId) }; saved.phones.insert(phone, at: 0); write() }
    }
    public func forget(_ id: String) { lock.withLock { saved.phones.removeAll { $0.id == id }; write() } }

    private func write() {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let tmp = file.appendingPathExtension("tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(tmp.path, file.path)
    }
}

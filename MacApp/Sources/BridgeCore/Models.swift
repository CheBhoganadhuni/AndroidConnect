import Foundation
import CryptoKit

public typealias JSON = [String: Any]

public enum BridgeError: LocalizedError, Equatable {
    /// The phone answered with a clear "no". The connection is still good.
    case refused(code: String, message: String)
    case disconnected
    case timedOut
    /// Something at this address isn't the phone we paired with.
    case wrongPhone
    case badReply
    /// macOS hasn't given this app permission to use the local network.
    case networkBlocked
    case local(String)

    public var errorDescription: String? {
        switch self {
        case .refused(_, let message): return message
        case .disconnected: return "The phone disconnected"
        case .timedOut: return "The phone didn't answer"
        case .wrongPhone: return "This isn't the phone you paired with"
        case .networkBlocked: return "macOS is blocking Android Connect from your network"
        case .badReply: return "The phone sent something unexpected"
        case .local(let message): return message
        }
    }
    public var code: String? { if case .refused(let code, _) = self { return code }; return nil }
}

public struct RemoteFile: Identifiable, Hashable, Sendable {
    public let name: String, path: String
    public let isFolder: Bool
    public let size: Int64
    public let modified: Date
    public var id: String { path }

    public init(name: String, path: String, isFolder: Bool, size: Int64, modified: Date) {
        self.name = name; self.path = path; self.isFolder = isFolder; self.size = size; self.modified = modified
    }
    init?(_ j: JSON) {
        guard let name = j["name"] as? String, let path = j["path"] as? String else { return nil }
        self.init(name: name, path: path, isFolder: j["dir"] as? Bool ?? false, size: j.int64("size"),
                  modified: Date(timeIntervalSince1970: Double(j.int64("modified")) / 1000))
    }
    static func list(_ any: Any?) -> [RemoteFile] { (any as? [JSON] ?? []).compactMap(RemoteFile.init) }
}

public struct TreeFile: Sendable { public let path: String, relative: String, size: Int64, modified: Int64 }

public struct Volume: Identifiable, Hashable, Sendable {
    public let name: String, path: String, total: Int64, free: Int64
    public var id: String { path }
    static func list(_ any: Any?) -> [Volume] {
        (any as? [JSON] ?? []).compactMap { j in
            guard let name = j["name"] as? String, let path = j["path"] as? String else { return nil }
            return Volume(name: name, path: path, total: j.int64("total"), free: j.int64("free"))
        }
    }
}

public struct PhoneNotification: Sendable {
    public let key: String, package: String, app: String, title: String, text: String, canReply: Bool
}
public struct SharedItem: Sendable { public let id: String, name: String, size: Int64 }

public enum PhoneEvent: Sendable {
    case battery(level: Int, charging: Bool)
    case newFiles([RemoteFile])
    case notification(PhoneNotification)
    case notificationRemoved(key: String)
    case clipboard(String)
    case shared([SharedItem])
    case replyFailed(text: String)

    init?(_ j: JSON) {
        switch j["type"] as? String {
        case "battery": self = .battery(level: Int(j.int64("level")), charging: j["charging"] as? Bool ?? false)
        case "files": self = .newFiles(RemoteFile.list(j["items"]))
        case "notification":
            guard let key = j["key"] as? String else { return nil }
            self = .notification(.init(key: key, package: j.string("package"), app: j.string("app"), title: j.string("title"),
                                       text: j.string("text"), canReply: j["canReply"] as? Bool ?? false))
        case "notification_removed": self = .notificationRemoved(key: j.string("key"))
        case "clipboard": self = .clipboard(j.string("text"))
        case "share":
            self = .shared((j["items"] as? [JSON] ?? []).map { .init(id: $0.string("id"), name: $0.string("name"), size: $0.int64("size")) })
        case "reply_failed": self = .replyFailed(text: j.string("text"))
        default: return nil
        }
    }
}

extension Dictionary where Key == String, Value == Any {
    func int64(_ key: String) -> Int64 { (self[key] as? NSNumber)?.int64Value ?? 0 }
    func string(_ key: String) -> String { self[key] as? String ?? "" }
}

public func sha256Hex(_ parts: Data...) -> String { sha256(parts).hex }
func sha256(_ parts: [Data]) -> Data {
    var h = SHA256(); parts.forEach { h.update(data: $0) }; return Data(h.finalize())
}
extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init?(hex: String) {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(); var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
            out.append(b); i = j
        }
        self = out
    }
}

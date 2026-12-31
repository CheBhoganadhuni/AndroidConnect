import Foundation
import Network
import CryptoKit

public let bridgePort: UInt16 = 58002
public let bridgeServiceType = "_androidconnect2._tcp"

/// One encrypted connection to the phone, with the shared message framing on top.
final class SecureChannel: @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var _fingerprint: Data?
    private var _closed = false
    private var _timedOut = false
    var lastUsed = Date()

    /// Identifies the phone's certificate. Known once connected.
    var fingerprint: Data { lock.withLock { _fingerprint ?? Data() } }
    var isClosed: Bool { lock.withLock { _closed } }
    var remoteHost: String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        let text = "\(host)"
        // Link-local IPv6 addresses mean nothing without the network they were seen on.
        return text.contains("%") ? nil : text
    }

    /// With `pinned` set, connecting fails unless the phone holds the same key it had when we paired.
    static func open(_ endpoint: NWEndpoint, pinned: Data?, timeout: TimeInterval = 5) async throws -> SecureChannel {
        let channel = SecureChannel(endpoint, pinned: pinned)
        try await channel.start(timeout: timeout, pinned: pinned)
        return channel
    }

    private init(_ endpoint: NWEndpoint, pinned: Data?) {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        let box = FingerprintBox()
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            guard let cert = chain?.first else { return complete(false) }
            let print = Data(SHA256.hash(data: SecCertificateCopyData(cert) as Data))
            box.set(print)
            complete(pinned == nil || pinned == print)
        }, .global(qos: .userInitiated))
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10; tcp.keepaliveInterval = 5; tcp.keepaliveCount = 3
        let params = NWParameters(tls: tls, tcp: tcp)
        params.preferNoProxies = true
        connection = NWConnection(to: endpoint, using: params)
        self.box = box
    }
    private let box: FingerprintBox
    private final class FingerprintBox: @unchecked Sendable {
        private let lock = NSLock(); private var value: Data?
        func set(_ d: Data) { lock.withLock { value = d } }
        func get() -> Data? { lock.withLock { value } }
    }

    private func start(timeout: TimeInterval, pinned: Data?) async throws {
        try await limited(timeout) {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let waiting = Once(c)
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.lock.withLock { self._fingerprint = self.box.get() }
                        waiting.finish(nil)
                    // "Waiting" means nobody answered yet. We'd rather look elsewhere than sit here.
                    case .waiting, .failed, .cancelled:
                        self.lock.withLock { self._closed = true }
                        let imposter = pinned != nil && self.box.get() != nil && self.box.get() != pinned
                        let blocked = self.connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                        waiting.finish(imposter ? .wrongPhone : blocked ? .networkBlocked : .disconnected)
                        self.connection.cancel()
                    default: break
                    }
                }
                connection.start(queue: DispatchQueue(label: "bridge.channel", qos: .userInitiated))
            }
        }
    }

    /// Connection states can change more than once, but a waiting caller may only be answered once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock(); private var waiting: CheckedContinuation<Void, Error>?
        init(_ c: CheckedContinuation<Void, Error>) { waiting = c }
        func finish(_ error: BridgeError?) {
            let c = lock.withLock { let c = waiting; waiting = nil; return c }
            if let error { c?.resume(throwing: error) } else { c?.resume() }
        }
    }

    func close() { lock.withLock { _closed = true }; connection.cancel() }

    /// Runs `work`, closing the connection if it takes too long or the task is cancelled.
    func limited<T>(_ seconds: TimeInterval, _ work: () async throws -> T) async throws -> T {
        let timer = DispatchWorkItem { [weak self] in self?.lock.withLock { self?._timedOut = true }; self?.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timer)
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do { return try await work() } catch {
                try Task.checkCancellation()
                if lock.withLock({ _timedOut }) { throw BridgeError.timedOut }
                throw error
            }
        } onCancel: { close() }
    }

    // MARK: Messages

    func send(_ json: JSON) async throws {
        let body = try JSONSerialization.data(withJSONObject: json)
        var message = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        message.append(body)
        try await write(message)
    }

    func receive() async throws -> JSON {
        let head = try await read(exactly: 4)
        let length = head.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= 16 << 20 else { close(); throw BridgeError.badReply }
        guard let json = try JSONSerialization.jsonObject(with: try await read(exactly: length)) as? JSON else {
            close(); throw BridgeError.badReply
        }
        return json
    }

    /// Sends a request and returns the answer, throwing if the phone refused.
    func ask(_ json: JSON, timeout: TimeInterval = 20) async throws -> JSON {
        try await limited(timeout) { try await send(json); return try await answer() }
    }
    func answer() async throws -> JSON {
        let reply = try await receive()
        lastUsed = Date()
        guard reply["ok"] as? Bool == true else {
            throw BridgeError.refused(code: reply.string("error"), message: reply["message"] as? String ?? "The phone couldn't do that")
        }
        return reply
    }

    // MARK: Bytes

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                error == nil ? c.resume() : c.resume(throwing: BridgeError.disconnected)
            })
        }
    }

    func read(exactly count: Int) async throws -> Data { try await read(atLeast: count, atMost: count) }

    func read(atLeast: Int, atMost: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: atLeast, maximumLength: atMost) { data, _, _, _ in
                if let data, data.count >= atLeast { c.resume(returning: data) }
                else { c.resume(throwing: BridgeError.disconnected) }
            }
        }
    }
}

/// Keeps a few connections ready for one kind of work, and makes extra requests wait their turn.
actor ChannelPool {
    private let limit: Int
    private let opener: @Sendable () async throws -> SecureChannel
    private var idle: [SecureChannel] = []
    private var busy: [ObjectIdentifier: SecureChannel] = [:]
    private var inUse = 0
    private var waiters: [(id: UUID, go: CheckedContinuation<Void, Error>)] = []
    private var closed = false

    init(limit: Int, opener: @escaping @Sendable () async throws -> SecureChannel) { self.limit = limit; self.opener = opener }

    nonisolated func use<T>(_ work: (SecureChannel) async throws -> T) async throws -> T {
        try await takeSlot()
        let channel: SecureChannel
        do { channel = try await take() } catch { await freeSlot(); throw error }
        do {
            let result = try await work(channel)
            await finished(channel, reusable: true)
            return result
        } catch {
            // After a polite refusal both sides still agree on where they are; after anything else they may not.
            if case BridgeError.refused? = error as? BridgeError { await finished(channel, reusable: true) }
            else { await finished(channel, reusable: false) }
            throw error
        }
    }

    private func takeSlot() async throws {
        if closed { throw BridgeError.disconnected }
        if inUse < limit { inUse += 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { c.resume(throwing: CancellationError()) } else { waiters.append((id, c)) }
            }
        } onCancel: { Task { await self.abandon(id) } }
    }
    private func abandon(_ id: UUID) {
        guard let i = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: i).go.resume(throwing: CancellationError())
    }
    private func freeSlot() { if waiters.isEmpty { inUse -= 1 } else { waiters.removeFirst().go.resume() } }

    private func take() async throws -> SecureChannel {
        while let c = idle.popLast() {
            // The phone hangs up on connections left idle for ten minutes; stay well inside that.
            if !c.isClosed, Date().timeIntervalSince(c.lastUsed) < 240 { busy[ObjectIdentifier(c)] = c; return c }
            c.close()
        }
        let c = try await opener()
        if closed { c.close(); throw BridgeError.disconnected }
        busy[ObjectIdentifier(c)] = c
        return c
    }
    private func finished(_ c: SecureChannel, reusable: Bool) {
        busy[ObjectIdentifier(c)] = nil
        if reusable, !closed, !c.isClosed { c.lastUsed = Date(); idle.append(c) } else { c.close() }
        freeSlot()
    }

    func closeAll() {
        closed = true
        idle.forEach { $0.close() }; busy.values.forEach { $0.close() }
        idle = []
        waiters.forEach { $0.go.resume(throwing: BridgeError.disconnected) }
        waiters = []
    }
}

package com.connect.androidconnect.core

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLSocket

/** Something the user shared from another app, waiting for the Mac to fetch it. */
class Shared(val name: String, val size: Long, val open: () -> InputStream)

/** The home screen picture as a small JPEG. [id] changes when the user picks another one. */
class Wallpaper(val id: Int, val jpeg: ByteArray)

data class PairRequest(val macId: String, val macName: String, val code: String)

data class Progress(val id: Long, val name: String, val toPhone: Boolean, val done: Long, val total: Long, val finished: Boolean, val failed: Boolean = false)

/** What the server needs from the app around it. Called on background threads. */
interface BridgeHost {
    val deviceId: String
    val deviceName: String
    val model: String
    /** Stays the same when the app is reinstalled, so a Mac can tell it already knows this phone. */
    val hardwareId: String
    /** Shows "Allow this Mac?" and completes [answer]. The server cancels it if the Mac gives up. */
    fun askToPair(request: PairRequest, answer: CompletableFuture<Boolean>)
    fun onConnected(macId: String, macName: String)
    fun onDisconnected()
    fun onEvent(event: JSONObject)
    fun onProgress(progress: Progress)
    fun shared(id: String): Shared?
    /** Null if the phone has none to show, such as a live wallpaper, or won't let it be read. */
    fun wallpaper(have: Int): Wallpaper?
    fun log(message: String)
}

/**
 * One TLS port, several connections. Each opens with a hello that states its role:
 *
 *   probe    asks who this is (name only, needs no trust)
 *   pair     asks the user for permission
 *   control  the long-lived link: events both ways, plus a heartbeat
 *   data     one request at a time: browsing, thumbnails or a transfer
 *
 * The Mac opens several data connections, so a big transfer never blocks browsing.
 */
class BridgeServer(
    private val identity: Identity,
    private val trust: TrustStore,
    private val files: PhoneFiles,
    private val host: BridgeHost,
    private val port: Int = Wire.PORT,
) {
    private val pool = Executors.newCachedThreadPool()
    private val slots = Semaphore(32)
    /** Strangers get few slots, so they can't crowd out the paired Mac. */
    private val strangerSlots = Semaphore(8)
    private val sockets = ConcurrentHashMap.newKeySet<Socket>()
    private val pairing = Semaphore(1)
    private val control = AtomicReference<ControlSession?>(null)
    private val transferIds = java.util.concurrent.atomic.AtomicLong()
    @Volatile private var server: ServerSocket? = null
    @Volatile private var lastDenied = 0L

    val boundPort: Int get() = server?.localPort ?: 0

    @Synchronized fun start() {
        if (server != null) return
        val s = ServerSocket()
        s.reuseAddress = true
        s.receiveBufferSize = 1 shl 20
        s.bind(InetSocketAddress(port))
        server = s
        pool.execute { acceptLoop(s) }
    }

    @Synchronized fun stop() {
        val s = server ?: return
        server = null
        runCatching { s.close() }
        sockets.forEach { runCatching { it.close() } }
        pool.shutdownNow()
    }

    fun push(event: JSONObject): Boolean = control.get()?.send(event) ?: false

    /** Drops every connection from a Mac the user has just forgotten. */
    fun disconnect(macId: String) {
        control.get()?.takeIf { it.macId == macId }?.close()
        sockets.forEach { runCatching { it.close() } }
    }

    private fun acceptLoop(s: ServerSocket) {
        while (server === s) {
            val socket = try { s.accept() } catch (e: IOException) {
                if (server !== s) return
                host.log("accept failed: ${e.message}"); Thread.sleep(200); continue
            }
            if (!slots.tryAcquire()) { runCatching { socket.close() }; continue }
            sockets.add(socket)
            pool.execute {
                try { serve(socket) }
                catch (e: Exception) { if (server === s) host.log("connection ended: ${e.message}") }
                finally {
                    runCatching { socket.close() }
                    sockets.remove(socket)
                    slots.release()
                }
            }
        }
    }

    private fun serve(raw: Socket) {
        if (!strangerSlots.tryAcquire()) return
        var stranger = true
        fun release() { if (stranger) { stranger = false; strangerSlots.release() } }
        try {
            raw.tcpNoDelay = true
            raw.keepAlive = true
            raw.sendBufferSize = 1 shl 20
            raw.soTimeout = HELLO_TIMEOUT
            val tls = identity.sslContext.socketFactory.createSocket(raw, null, raw.port, true) as SSLSocket
            tls.useClientMode = false
            tls.enabledProtocols = tls.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }.toTypedArray()
            tls.startHandshake()
            val input = DataInputStream(BufferedInputStream(tls.inputStream, Wire.BUFFER))
            val out = DataOutputStream(BufferedOutputStream(tls.outputStream, Wire.BUFFER))

            val hello = Wire.read(input, Wire.MAX_JSON_UNTRUSTED)
            if (hello.optInt("v") != Wire.VERSION) {
                Wire.write(out, Wire.error("version", "Update Android Connect on both devices")); return
            }
            val macId = hello.optString("macId").take(64)
            val macName = hello.optString("macName").filter { !it.isISOControl() }.take(60).ifBlank { "Mac" }
            when (hello.optString("role")) {
                "probe" -> Wire.write(out, about())
                "pair" -> pair(macId, macName, raw, input, out)
                "control", "data" -> {
                    if (!trust.verify(macId, hello.optString("token"))) {
                        Wire.write(out, Wire.error("unpaired", "This Mac isn't paired with the phone")); return
                    }
                    release()
                    if (hello.optString("role") == "control") control(macId, macName, raw, input, out)
                    else data(macId, raw, input, out)
                }
                else -> Wire.write(out, Wire.error("bad_request", "Unknown role"))
            }
        } finally { release() }
    }

    private fun about() = Wire.ok().put("id", host.deviceId).put("name", host.deviceName).put("model", host.model)
    /** Only for a Mac the owner has allowed. */
    private fun aboutForTrusted() = about().put("hardwareId", host.hardwareId)

    // MARK: Pairing

    /**
     * Both screens show the same six digits, so the user can see there's nobody in between.
     * The phone commits to its random number before seeing the Mac's; neither side, nor anyone
     * relaying between them, can steer the digits towards a match.
     */
    private fun pair(macId: String, macName: String, raw: Socket, input: DataInputStream, out: DataOutputStream) {
        if (macId.length < 16) { Wire.write(out, Wire.error("bad_request", "Bad pairing request")); return }
        if (System.currentTimeMillis() - lastDenied < DENY_COOLDOWN) {
            Wire.write(out, Wire.error("denied", "The phone said no. Try again in a few seconds")); return
        }
        if (!pairing.tryAcquire()) { Wire.write(out, Wire.error("busy", "The phone is answering another request")); return }
        try {
            val mine = ByteArray(16).also { SecureRandom().nextBytes(it) }
            Wire.write(out, Wire.ok().put("commit", sha256(mine).hex()))
            val theirs = Wire.read(input, Wire.MAX_JSON_UNTRUSTED).getString("nonce").unhex()
            if (theirs.size != 16) throw IOException("Bad nonce")
            Wire.write(out, Wire.ok().put("nonce", mine.hex()))

            val answer = CompletableFuture<Boolean>()
            raw.soTimeout = 0
            // The Mac sends nothing while it waits, so any read result means it gave up.
            pool.execute { runCatching { input.read() }; answer.complete(false) }
            host.askToPair(PairRequest(macId, macName, pairCode(identity.fingerprint, theirs, mine, macId)), answer)
            val allowed = runCatching { answer.get(PAIR_TIMEOUT, TimeUnit.SECONDS) }.getOrElse { answer.complete(false); false }
            if (allowed) {
                Wire.write(out, aboutForTrusted().put("token", trust.trust(macId, macName)))
            } else {
                lastDenied = System.currentTimeMillis()
                Wire.write(out, Wire.error("denied", "The phone didn't allow the connection"))
            }
        } finally { pairing.release() }
    }

    // MARK: Control

    private inner class ControlSession(val macId: String, private val raw: Socket, private val out: DataOutputStream) {
        private val queue = LinkedBlockingQueue<JSONObject>(500)
        fun send(event: JSONObject) = queue.offer(event)
        fun close() { runCatching { raw.close() } }
        /** Events go through one writer thread so no caller ever waits on the network. */
        fun writeLoop() {
            try { while (true) Wire.write(out, queue.take()) }
            catch (_: InterruptedException) { } catch (_: IOException) { close() }
        }
    }

    private fun control(macId: String, macName: String, raw: Socket, input: DataInputStream, out: DataOutputStream) {
        val session = ControlSession(macId, raw, out)
        while (true) {
            val current = control.get()
            if (current != null && current.macId != macId) {
                Wire.write(out, Wire.error("busy", "The phone is connected to another Mac")); return
            }
            if (control.compareAndSet(current, session)) { current?.close(); break }
        }
        raw.soTimeout = CONTROL_TIMEOUT
        var writer: java.util.concurrent.Future<*>? = null
        try {
            Wire.write(out, aboutForTrusted().put("volumes", files.volumesJson()))
            writer = pool.submit { session.writeLoop() }
            // Announced under a lock, so an old session ending can't be reported after its replacement began.
            synchronized(control) { if (control.get() === session) host.onConnected(macId, macName) }
            while (true) {
                val msg = Wire.read(input)
                if (msg.optString("type") == "ping") session.send(JSONObject().put("type", "pong"))
                else host.onEvent(msg)
            }
        } finally {
            writer?.cancel(true)
            // A reconnect may already have replaced this session; only the live one reports a drop.
            synchronized(control) { if (control.compareAndSet(session, null)) host.onDisconnected() }
        }
    }

    // MARK: Data

    private fun data(macId: String, raw: Socket, input: DataInputStream, out: DataOutputStream) {
        Wire.write(out, Wire.ok())
        while (true) {
            raw.soTimeout = IDLE_TIMEOUT
            val req = Wire.read(input)
            raw.soTimeout = STALL_TIMEOUT
            // A Mac forgotten mid-session loses access at its next request.
            if (trust.all().none { it.id == macId }) return
            try { handle(req, input, out) }
            catch (e: BridgeException) { Wire.write(out, Wire.error(e.code, e.message ?: "Failed")) }
        }
    }

    private fun handle(req: JSONObject, input: DataInputStream, out: DataOutputStream) {
        val limit = req.optInt("limit", 200).coerceIn(1, 5000)
        when (req.optString("op")) {
            "info" -> Wire.write(out, aboutForTrusted().put("volumes", files.volumesJson()))
            "list" -> Wire.write(out, files.list(req.getString("path")))
            "tree" -> Wire.write(out, files.tree(req.getString("path")))
            "recent" -> Wire.write(out, Wire.ok().put("items", files.array(files.index.recent(limit))))
            "type" -> Wire.write(out, Wire.ok().put("items", files.array(files.index.byType(req.getString("type"), limit))))
            "search" -> Wire.write(out, Wire.ok().put("items", files.array(files.index.search(req.getString("query"), limit))))
            "mkdir" -> Wire.write(out, Wire.ok().put("path", files.createFolder(req.getString("dir"), req.getString("name")).absolutePath))
            "thumb" -> {
                val jpeg = files.index.thumbnail(files.resolve(req.getString("path")), req.optInt("size", 256).coerceIn(64, 1024))
                    ?: throw BridgeException("no_thumb", "No preview")
                out.writeHeader(Wire.ok().put("size", jpeg.size)); out.write(jpeg); out.flush()
            }
            "wallpaper" -> {
                // An empty picture means the Mac already has the current one.
                val w = host.wallpaper(req.optInt("have", -1)) ?: throw BridgeException("no_wallpaper", "No wallpaper to show")
                out.writeHeader(Wire.ok().put("id", w.id).put("size", w.jpeg.size)); out.write(w.jpeg); out.flush()
            }
            "get" -> send(req, out)
            "put" -> receive(req, input, out)
            else -> throw BridgeException("bad_request", "Unknown request")
        }
    }

    private fun DataOutputStream.writeHeader(json: JSONObject) = Wire.write(this, json)

    private fun send(req: JSONObject, out: DataOutputStream) {
        val path = req.getString("path")
        val offset = req.optLong("offset", 0)
        val name: String; val size: Long; val modified: Long; val open: () -> InputStream
        if (path.startsWith("share:")) {
            val s = host.shared(path.removePrefix("share:")) ?: throw BridgeException("not_found", "That share has expired")
            name = s.name; size = s.size; modified = 0; open = s.open
        } else {
            val f = files.resolve(path)
            if (!f.isFile) throw BridgeException("not_found", "That file is no longer on the phone")
            if (!f.canRead()) throw BridgeException("denied", "The phone won't open this file")
            name = f.name; size = f.length(); modified = f.lastModified(); open = { f.inputStream() }
        }
        if (offset !in 0..size) throw BridgeException("bad_offset", "The file changed on the phone")
        val stream = try { open() } catch (e: Exception) { throw BridgeException("denied", "The phone won't open this file") }
        stream.use {
            var skip = offset
            while (skip > 0) { val n = it.skip(skip); if (n <= 0) throw BridgeException("denied", "Couldn't resume"); skip -= n }
            Wire.write(out, Wire.ok().put("name", name).put("size", size).put("modified", modified))
            track(name, toPhone = false, start = offset, total = size) { tick -> copyExactly(it, out, size - offset, tick); out.flush() }
        }
    }

    private fun receive(req: JSONObject, input: DataInputStream, out: DataOutputStream) {
        val name = req.getString("name")
        val inc = files.prepare(req.getString("dir"), name, req.getLong("size"), req.getString("id"), req.optLong("modified", 0))
        val sink = try { FileOutputStream(inc.part, true) } catch (e: IOException) { throw BridgeException("denied", "Couldn't save to that folder") }
        sink.use {
            Wire.write(out, Wire.ok().put("offset", inc.offset))
            track(name, toPhone = true, start = inc.offset, total = inc.size) { tick -> copyExactly(input, it, inc.size - inc.offset, tick) }
        }
        Wire.write(out, Wire.ok().put("path", files.finish(inc).absolutePath))
    }

    private inline fun track(name: String, toPhone: Boolean, start: Long, total: Long, body: ((Int) -> Unit) -> Unit) {
        val id = transferIds.incrementAndGet()
        var done = start; var last = 0L; var ok = false
        host.onProgress(Progress(id, name, toPhone, done, total, false))
        try {
            body { n ->
                done += n
                val now = System.nanoTime()
                if (now - last > 200_000_000) { last = now; host.onProgress(Progress(id, name, toPhone, done, total, false)) }
            }
            ok = true
        } finally { host.onProgress(Progress(id, name, toPhone, done, total, true, failed = !ok)) }
    }

    companion object {
        private const val HELLO_TIMEOUT = 10_000
        private const val CONTROL_TIMEOUT = 45_000
        private const val IDLE_TIMEOUT = 10 * 60_000
        private const val STALL_TIMEOUT = 30_000
        private const val PAIR_TIMEOUT = 60L
        private const val DENY_COOLDOWN = 5_000L

        fun pairCode(fingerprint: ByteArray, macNonce: ByteArray, phoneNonce: ByteArray, macId: String): String {
            val h = sha256("ac-pair-v2".toByteArray(), fingerprint, macNonce, phoneNonce, macId.toByteArray())
            var n = 0L
            for (i in 0 until 8) n = (n shl 8) or (h[i].toLong() and 0xff)
            return "%06d".format(java.lang.Long.remainderUnsigned(n, 1_000_000L))
        }
    }
}

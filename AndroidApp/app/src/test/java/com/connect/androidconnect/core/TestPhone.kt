package com.connect.androidconnect.core

import org.json.JSONObject
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CopyOnWriteArrayList

/** A pretend phone that serves a folder on this computer with the real server code. */
class TestPhone(val root: File, private val state: File, port: Int = 0, @Volatile var allow: Boolean? = true) : BridgeHost {
    val events = CopyOnWriteArrayList<JSONObject>()
    val pairs = CopyOnWriteArrayList<PairRequest>()
    val shares = java.util.concurrent.ConcurrentHashMap<String, Shared>()
    @Volatile var connected: String? = null
    val identity = Identity.loadOrCreate(File(state, "id.p12"))
    val trust = TrustStore(File(state, "trust.json"))

    private val index = object : MediaIndex {
        private fun all() = root.walkTopDown().filter { it.isFile && !it.path.contains("/.") }.sortedByDescending { it.lastModified() }
        override fun recent(limit: Int) = all().take(limit).map(::Entry).toList()
        override fun byType(type: String, limit: Int) = all().filter { type == "images" && it.extension == "jpg" }.take(limit).map(::Entry).toList()
        override fun search(query: String, limit: Int) = all().filter { it.name.contains(query, true) }.take(limit).map(::Entry).toList()
        override fun thumbnail(file: File, size: Int) = if (file.extension == "jpg") file.readBytes() else null
        override fun onReceived(file: File) {}
    }
    val files = PhoneFiles({ listOf(Volume("Phone storage", root)) }, index)
    val server = BridgeServer(identity, trust, files, this, port)

    override val deviceId = "test-phone-0001"
    override val deviceName = "Test Phone"
    override val model = "JVM"
    override val hardwareId = "test-hardware"
    override fun askToPair(request: PairRequest, answer: CompletableFuture<Boolean>) { pairs.add(request); allow?.let { answer.complete(it) } }
    override fun onConnected(macId: String, macName: String) { connected = macName }
    override fun onDisconnected() { connected = null }
    override fun onEvent(event: JSONObject) { events.add(event); if (event.optString("type") == "echo") server.push(event) }
    override fun onProgress(progress: Progress) {}
    override fun shared(id: String) = shares[id]
    override fun wallpaper(have: Int) = Wallpaper(7, if (have == 7) ByteArray(0) else "picture".toByteArray())
    override fun log(message: String) { println("phone: $message") }
}

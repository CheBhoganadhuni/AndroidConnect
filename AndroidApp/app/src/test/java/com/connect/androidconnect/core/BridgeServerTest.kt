package com.connect.androidconnect.core

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import java.io.*
import java.net.InetAddress
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.*

class BridgeServerTest {
    private lateinit var dir: File
    private lateinit var phone: TestPhone
    private val macId = "mac-0123456789abcdef"

    @Before fun up() {
        dir = createTempDir("bridge").canonicalFile
        phone = TestPhone(File(dir, "sd").apply { mkdirs() }, File(dir, "state")); phone.server.start()
    }
    @After fun down() { phone.server.stop(); dir.deleteRecursively() }

    private class Conn(port: Int) : Closeable {
        private val trustAll = object : X509TrustManager {
            override fun checkClientTrusted(c: Array<X509Certificate>, a: String) {}
            override fun checkServerTrusted(c: Array<X509Certificate>, a: String) {}
            override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
        }
        val s = (SSLContext.getInstance("TLS").apply { init(null, arrayOf(trustAll), null) }.socketFactory
            .createSocket(InetAddress.getLoopbackAddress(), port) as SSLSocket).apply { soTimeout = 8000; startHandshake() }
        val i = DataInputStream(BufferedInputStream(s.inputStream)); val o = DataOutputStream(BufferedOutputStream(s.outputStream))
        val fp = sha256(s.session.peerCertificates[0].encoded)
        fun ask(j: JSONObject): JSONObject { Wire.write(o, j); return Wire.read(i) }
        override fun close() = s.close()
    }
    private fun conn() = Conn(phone.server.boundPort)
    private fun hello(role: String, token: String = "", id: String = macId) =
        JSONObject().put("v", 2).put("role", role).put("macId", id).put("macName", "Test Mac").put("token", token)
    private fun op(name: String, vararg kv: Pair<String, Any>) = JSONObject().put("op", name).also { j -> kv.forEach { j.put(it.first, it.second) } }

    private fun pair(id: String = macId): String = conn().use { c ->
        val commit = c.ask(hello("pair", id = id)).getString("commit")
        val mine = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val theirs = c.ask(JSONObject().put("nonce", mine.hex())).getString("nonce").unhex()
        assertEquals(commit, sha256(theirs).hex())
        val r = Wire.read(c.i)
        assertTrue(r.toString(), r.getBoolean("ok"))
        assertEquals(BridgeServer.pairCode(c.fp, mine, theirs, id), phone.pairs.last().code)
        r.getString("token")
    }
    private fun data(token: String) = conn().also { assertTrue(it.ask(hello("data", token)).getBoolean("ok")) }

    @Test fun strangersGetNothing() {
        conn().use { assertEquals("unpaired", it.ask(hello("data", "guess")).getString("error")) }
        conn().use { assertEquals("unpaired", it.ask(hello("control", "guess")).getString("error")) }
        val token = pair()
        conn().use { assertEquals("unpaired", it.ask(hello("data", token, "mac-some-other-computer")).getString("error")) }
    }

    @Test fun refusalStopsPairing() {
        phone.allow = false
        conn().use { c ->
            c.ask(hello("pair")); c.ask(JSONObject().put("nonce", ByteArray(16).hex()))
            assertEquals("denied", Wire.read(c.i).getString("error"))
        }
        assertTrue(phone.trust.all().isEmpty())
    }

    @Test fun forgettingRevokesOpenConnections() {
        data(pair()).use { c ->
            assertTrue(c.ask(op("list", "path" to phone.root.path)).getBoolean("ok"))
            phone.trust.forget(macId)
            assertTrue(runCatching { c.ask(op("list", "path" to phone.root.path)) }.isFailure)
        }
    }

    @Test fun pathsCannotEscape() {
        File(dir, "sd-secret").apply { mkdirs() }; File(dir, "sd-secret/key.txt").writeText("x")
        data(pair()).use { c ->
            for (p in listOf("/etc", "${phone.root}/../sd-secret", "${phone.root}-secret", "/"))
                assertEquals(p, "forbidden", c.ask(op("list", "path" to p)).getString("error"))
            assertEquals("forbidden", c.ask(op("get", "path" to "${phone.root}/../sd-secret/key.txt")).getString("error"))
        }
    }

    private fun put(c: Conn, name: String, body: ByteArray, id: String, send: Int = body.size): JSONObject? {
        val r = c.ask(op("put", "dir" to phone.root.path, "name" to name, "size" to body.size, "id" to id))
        assertTrue(r.toString(), r.getBoolean("ok"))
        val offset = r.getInt("offset")
        c.o.write(body, offset, send - offset); c.o.flush()
        return if (send == body.size) Wire.read(c.i) else null
    }

    @Test fun uploadsResumeAndNeverOverwrite() {
        val token = pair()
        val body = ByteArray(3_000_000).also { SecureRandom().nextBytes(it) }
        File(phone.root, "movie.mp4").writeText("precious")
        data(token).use { put(it, "movie.mp4", body, "a".repeat(32), send = 1_000_000) }
        val part = File(phone.root, "AndroidConnect/.incoming/${"a".repeat(32)}.part")
        val end = System.currentTimeMillis() + 3000
        while (part.length() < 1_000_000 && System.currentTimeMillis() < end) Thread.sleep(20)
        assertEquals(1_000_000, part.length())
        assertEquals("only the original is visible", listOf("movie.mp4"), phone.root.list()!!.filter { it.startsWith("movie") })
        data(token).use { c -> assertTrue(put(c, "movie.mp4", body, "a".repeat(32))!!.getString("path").endsWith("movie (1).mp4")) }
        assertEquals("precious", File(phone.root, "movie.mp4").readText())
        assertArrayEquals(body, File(phone.root, "movie (1).mp4").readBytes())
    }

    @Test fun downloadsResumeAndErrorsKeepTheConnection() {
        val body = ByteArray(700_000).also { SecureRandom().nextBytes(it) }
        File(phone.root, "a.bin").writeBytes(body)
        data(pair()).use { c ->
            assertEquals("not_found", c.ask(op("get", "path" to "${phone.root}/gone")).getString("error"))
            val r = c.ask(op("get", "path" to "${phone.root}/a.bin", "offset" to 500_000))
            assertEquals(700_000, r.getInt("size"))
            assertArrayEquals(body.copyOfRange(500_000, 700_000), ByteArray(200_000).also { c.i.readFully(it) })
            assertTrue(c.ask(op("info")).getBoolean("ok"))
        }
    }

    @Test fun oneMacAtATimeAndEventsFlow() {
        val a = pair(); val b = pair("mac-second-computer-1")
        conn().use { c ->
            assertTrue(c.ask(hello("control", a)).getBoolean("ok"))
            conn().use { assertEquals("busy", it.ask(hello("control", b, "mac-second-computer-1")).getString("error")) }
            assertEquals("pong", c.ask(JSONObject().put("type", "ping")).getString("type"))
            assertEquals("hi", c.ask(JSONObject().put("type", "echo").put("x", "hi")).getString("x"))
            // The same Mac reconnecting takes over, and its events keep flowing.
            conn().use { n ->
                assertTrue(n.ask(hello("control", a)).getBoolean("ok"))
                Thread.sleep(200)
                assertEquals("again", n.ask(JSONObject().put("type", "echo").put("x", "again")).getString("x"))
                assertEquals("Test Mac", phone.connected)
            }
        }
    }

    @Test fun identitySurvivesRestart() =
        assertArrayEquals(phone.identity.fingerprint, Identity.loadOrCreate(File(dir, "state/id.p12")).fingerprint)
}

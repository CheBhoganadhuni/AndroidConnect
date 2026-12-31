package com.connect.androidconnect.core

import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.security.MessageDigest

/**
 * Protocol v2 framing, shared by every connection: a 4-byte big-endian length, then UTF-8 JSON.
 * File bodies follow their JSON header as exactly `size` raw bytes.
 *
 * Everything in `core` is free of Android classes so it can be tested on a plain JVM.
 */
object Wire {
    const val VERSION = 2
    const val PORT = 58002
    const val SERVICE_TYPE = "_androidconnect2._tcp."
    const val BUFFER = 256 * 1024
    private const val MAX_JSON = 16 * 1024 * 1024
    /** Before a Mac has proved who it is, it may only send small messages. */
    const val MAX_JSON_UNTRUSTED = 8 * 1024

    fun read(input: DataInputStream, limit: Int = MAX_JSON): JSONObject {
        val len = input.readInt()
        if (len !in 1..limit) throw IOException("Bad message length $len")
        val body = ByteArray(len)
        input.readFully(body)
        return JSONObject(String(body, Charsets.UTF_8))
    }

    fun write(out: DataOutputStream, json: JSONObject) {
        val body = json.toString().toByteArray(Charsets.UTF_8)
        out.writeInt(body.size)
        out.write(body)
        out.flush()
    }

    fun ok(): JSONObject = JSONObject().put("ok", true)
    fun error(code: String, message: String): JSONObject =
        JSONObject().put("ok", false).put("error", code).put("message", message)
}

/** A request that failed cleanly: the peer gets the message and the connection stays usable. */
class BridgeException(val code: String, message: String) : Exception(message)

fun sha256(vararg parts: ByteArray): ByteArray =
    MessageDigest.getInstance("SHA-256").apply { parts.forEach { update(it) } }.digest()

fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

fun String.unhex(): ByteArray {
    require(length % 2 == 0) { "odd hex" }
    return ByteArray(length / 2) { substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}

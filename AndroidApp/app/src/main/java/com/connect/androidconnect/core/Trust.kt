package com.connect.androidconnect.core

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.security.SecureRandom

/** A Mac the user has tapped Allow for. Only a hash of its secret is kept. */
data class TrustedMac(val id: String, val name: String, val tokenHash: String, val pairedAt: Long)

class TrustStore(private val file: File) {
    private val macs = LinkedHashMap<String, TrustedMac>()

    init {
        runCatching {
            val arr = JSONArray(file.readText())
            for (i in 0 until arr.length()) arr.getJSONObject(i).let {
                macs[it.getString("id")] = TrustedMac(
                    it.getString("id"), it.getString("name"), it.getString("hash"), it.getLong("at"))
            }
        }
    }

    @Synchronized fun all(): List<TrustedMac> = macs.values.toList()

    /** Remembers a Mac and returns the new secret it must present from now on. */
    @Synchronized fun trust(id: String, name: String): String {
        val token = ByteArray(32).also { SecureRandom().nextBytes(it) }.hex()
        macs[id] = TrustedMac(id, name, sha256(token.toByteArray()).hex(), System.currentTimeMillis())
        save()
        return token
    }

    @Synchronized fun verify(id: String, token: String): Boolean {
        val mac = macs[id] ?: return false
        return MessageDigest.isEqual(mac.tokenHash.toByteArray(), sha256(token.toByteArray()).hex().toByteArray())
    }

    @Synchronized fun forget(id: String) { macs.remove(id); save() }

    private fun save() {
        val arr = JSONArray()
        macs.values.forEach {
            arr.put(JSONObject().put("id", it.id).put("name", it.name).put("hash", it.tokenHash).put("at", it.pairedAt))
        }
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.writeText(arr.toString())
        if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
    }
}

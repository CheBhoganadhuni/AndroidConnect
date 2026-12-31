package com.connect.androidconnect.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.SystemClock
import com.connect.androidconnect.bridge.Bridge
import org.json.JSONObject

object Clipboard {
    /** Android passes a clip between apps through a small buffer, so very large text can't be set. */
    private const val MAX = 200_000
    /** The last text to cross in either direction, so it never bounces straight back. */
    @Volatile private var last: String? = null

    @Volatile private var receivedAt = -10_000L
    fun justReceived() = SystemClock.uptimeMillis() - receivedAt < 1500

    enum class Result { SENT, EMPTY, SAME, NOT_CONNECTED }

    fun receive(context: Context, text: String) {
        if (text.length > MAX) return
        last = text
        receivedAt = SystemClock.uptimeMillis()
        runCatching { manager(context).setPrimaryClip(ClipData.newPlainText("From your Mac", text)) }
    }

    /** Only works while one of our windows has focus; that's an Android rule since version 10. */
    fun read(context: Context, skipSensitive: Boolean): String? = runCatching {
        val clip = manager(context).primaryClip ?: return null
        if (skipSensitive && clip.description.extras?.getBoolean(SENSITIVE) == true) return null
        if (clip.itemCount == 0) null else clip.getItemAt(0).coerceToText(context)?.toString()
    }.getOrNull()?.takeIf { it.isNotEmpty() }

    fun send(text: String?, force: Boolean): Result {
        if (text.isNullOrEmpty()) return Result.EMPTY
        if (!Bridge.isConnected) return Result.NOT_CONNECTED
        if (!force && text == last) return Result.SAME
        last = text
        val sent = Bridge.push(JSONObject().put("type", "clipboard").put("text", text.take(MAX)))
        return if (sent) Result.SENT else Result.NOT_CONNECTED
    }

    private const val SENSITIVE = "android.content.extra.IS_SENSITIVE"   // ClipDescription.EXTRA_IS_SENSITIVE, API 33
    private fun manager(c: Context) = c.getSystemService(ClipboardManager::class.java)
}

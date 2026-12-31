package com.connect.androidconnect.bridge

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.os.BatteryManager
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import com.connect.androidconnect.core.PhoneFiles
import org.json.JSONObject

class BatteryMonitor(private val context: Context, private val push: (JSONObject) -> Unit) {
    private var last: Pair<Int, Boolean>? = null
    private var registered = false

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            val level = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) * 100 / i.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
            val now = level to (i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0)
            if (now == last) return
            last = now
            push(JSONObject().put("type", "battery").put("level", now.first).put("charging", now.second))
        }
    }

    /** Android replays the current battery state on registering, so the Mac gets it straight away. */
    fun start() { last = null; registered = true; context.registerReceiver(receiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) }
    fun stop() { if (registered) { registered = false; context.unregisterReceiver(receiver) } }
}

/**
 * Notices new photos, screenshots and downloads through one media-database observer, in place of
 * a separate file watcher on every folder.
 */
class NewFileMonitor(
    private val context: Context,
    private val index: AndroidMediaIndex,
    private val files: PhoneFiles,
    private val push: (JSONObject) -> Unit,
) {
    private val thread = HandlerThread("new-files").apply { start() }
    private val handler = Handler(thread.looper)
    private val seen = object : LinkedHashSet<String>() {
        fun remember(path: String): Boolean { val new = add(path); if (size > 1000) iterator().let { it.next(); it.remove() }; return new }
    }
    private val check = Runnable { scan(report = true) }
    private val observer = object : ContentObserver(handler) {
        override fun onChange(selfChange: Boolean) {
            handler.removeCallbacks(check); handler.postDelayed(check, 1500)
        }
    }

    fun start() {
        handler.post { scan(report = false) }
        context.contentResolver.registerContentObserver(MediaStore.Files.getContentUri("external"), true, observer)
    }

    /** Files that came from the Mac shouldn't be announced back to it. */
    fun ignore(path: String) { handler.post { seen.remember(path) } }

    private fun scan(report: Boolean) {
        val since = System.currentTimeMillis() / 1000 - 180
        val fresh = runCatching { index.changedSince(since) }.getOrDefault(emptyList())
            .filter { it.size > 0 && "/Android/" !in it.file.path && it.file.extension !in setOf("tmp", "part", "crdownload") && seen.remember(it.file.absolutePath) }
        if (report && fresh.isNotEmpty()) push(JSONObject().put("type", "files").put("items", files.array(fresh)))
    }

    fun stop() { context.contentResolver.unregisterContentObserver(observer); thread.quitSafely() }
}

package com.connect.androidconnect.service

import android.app.Notification
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.connect.androidconnect.bridge.Bridge
import com.connect.androidconnect.bridge.Prefs
import org.json.JSONObject

/**
 * Shows phone notifications on the Mac, and carries replies and dismissals back.
 * Android ties notification access to this class's full name, so renaming or moving it would make
 * every existing user grant access again.
 */
class NotificationService : NotificationListenerService() {

    private val lastShown = LinkedHashMap<String, String>()

    override fun onListenerConnected() { active = this }
    override fun onListenerDisconnected() { if (active === this) active = null }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (!Bridge.isConnected || !Prefs(this).mirrorNotifications || !worthShowing(sbn)) return
        val extras = sbn.notification.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val text = (extras.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: extras.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty()
        if (title.isBlank() && text.isBlank()) return
        // Apps often re-post an unchanged notification; only pass on real changes.
        val content = "$title\n$text"
        if (lastShown.put(sbn.key, content) == content) return
        if (lastShown.size > 200) lastShown.iterator().let { it.next(); it.remove() }

        val app = runCatching {
            packageManager.getApplicationLabel(packageManager.getApplicationInfo(sbn.packageName, 0)).toString()
        }.getOrDefault(sbn.packageName)
        Bridge.push(JSONObject().put("type", "notification").put("key", sbn.key).put("package", sbn.packageName)
            .put("app", app).put("title", title.take(300)).put("text", text.take(2000)).put("canReply", replyAction(sbn.notification) != null))
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        if (lastShown.remove(sbn.key) != null) Bridge.push(JSONObject().put("type", "notification_removed").put("key", sbn.key))
    }

    private fun worthShowing(sbn: StatusBarNotification): Boolean {
        val n = sbn.notification
        return sbn.packageName != packageName && sbn.packageName !in IGNORED && !sbn.isOngoing &&
            n.flags and Notification.FLAG_GROUP_SUMMARY == 0 &&
            n.extras.getInt(Notification.EXTRA_PROGRESS_MAX, 0) == 0 &&
            n.category != Notification.CATEGORY_TRANSPORT && n.category != Notification.CATEGORY_SERVICE
    }

    companion object {
        private val IGNORED = setOf("android", "com.android.systemui")
        @Volatile private var active: NotificationService? = null

        private fun replyAction(n: Notification): Notification.Action? =
            n.actions?.firstOrNull { a -> a.remoteInputs?.any { it.allowFreeFormInput } == true }

        private fun find(key: String) = runCatching { active?.getActiveNotifications(arrayOf(key))?.firstOrNull() }.getOrNull()

        fun dismiss(key: String) { runCatching { active?.cancelNotification(key) } }

        /** Uses the app's own Reply button, so the message goes out exactly as if typed on the phone. */
        fun reply(context: Context, key: String, text: String) {
            val action = find(key)?.let { replyAction(it.notification) }
            val sent = action != null && text.isNotBlank() && runCatching {
                val inputs = action.remoteInputs
                val results = Bundle().apply { inputs.forEach { putCharSequence(it.resultKey, text) } }
                val fill = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
                RemoteInput.addResultsToIntent(inputs, fill, results)
                action.actionIntent.send(context, 0, fill)
            }.isSuccess
            if (!sent) Bridge.push(JSONObject().put("type", "reply_failed").put("text", text))
        }
    }
}

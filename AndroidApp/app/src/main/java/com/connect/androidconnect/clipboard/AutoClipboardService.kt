package com.connect.androidconnect.clipboard

import android.accessibilityservice.AccessibilityService
import android.app.KeyguardManager
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityWindowInfo
import com.connect.androidconnect.bridge.Bridge

/**
 * Optional: sends copied text to the Mac with no extra tap.
 *
 * Android lets an app read the clipboard only while its window has focus, so this borrows focus
 * for a moment. The old version did that on nearly every tap, which closed the keyboard under
 * people's fingers and broke replying from notifications. This one acts only after a copy, and
 * waits while a keyboard or the notification shade is open.
 *
 * Since Android 13 the phone itself announces every copy, whichever app it came from. Older phones
 * don't, so there we go by taps on "Copy" and by apps saying "Copied".
 */
class AutoClipboardService : AccessibilityService() {

    private val handler = Handler(Looper.getMainLooper())
    private var probe: View? = null
    private var waiting = false
    private var giveUpAt = 0L
    private val labels by lazy {
        setOf("copy", "cut", getString(android.R.string.copy).lowercase(), getString(android.R.string.cut).lowercase())
    }

    /** What the phone announces after a copy, in the phone's own language. */
    private val announcements by lazy {
        runCatching {
            val r = packageManager.getResourcesForApplication(SYSTEM_UI)
            listOf("clipboard_overlay_text_copied", "clipboard_text_copied", "clipboard_content_copied")
                .map { r.getIdentifier(it, "string", SYSTEM_UI) }.filter { it != 0 }.map { r.getString(it).trim().lowercase() }.toSet()
        }.getOrDefault(emptySet())
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // Something opened or closed: if a copy is waiting for the keyboard to go, look again now.
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED) {
            if (waiting) { handler.removeCallbacks(tryRead); handler.postDelayed(tryRead, 300) }
            return
        }
        if (event == null || !Bridge.isConnected || event.packageName == packageName) return
        val said = (event.text.map { it.toString() } + listOfNotNull(event.contentDescription?.toString())).map { it.trim().lowercase() }
        val copied = when (event.eventType) {
            // "Copy", and buttons like "Copy link", "Copy OTP" or "Copy UPI ID".
            AccessibilityEvent.TYPE_VIEW_CLICKED -> said.any { it in labels || (it.startsWith("copy ") && it.length <= 30) }
            // Some apps copy from an unlabelled button and only say so afterwards. Notifications arrive
            // as this kind of event too, so make sure it's a toast.
            AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED ->
                event.className?.contains("Toast") == true && said.any { it.length <= 60 && COPIED.containsMatchIn(it) }
            // The phone's own "Text copied". It also says so when text arrives from the Mac; that one isn't a copy.
            AccessibilityEvent.TYPE_ANNOUNCEMENT -> event.packageName == SYSTEM_UI && !Clipboard.justReceived() &&
                said.any { it in announcements || COPIED.containsMatchIn(it) }
            else -> false
        }
        if (!copied) return
        waiting = true
        giveUpAt = SystemClock.uptimeMillis() + 120_000
        handler.removeCallbacks(tryRead)
        handler.postDelayed(tryRead, 350)
    }

    private val tryRead: Runnable = Runnable {
        // People often copy while typing, so wait for the keyboard to go. After two minutes it's old news.
        if (safeToBorrowFocus()) { waiting = false; borrowFocus() }
        else if (SystemClock.uptimeMillis() < giveUpAt) lookAgainSoon()
        else waiting = false
    }
    private fun lookAgainSoon() { handler.postDelayed(tryRead, 1000) }

    private fun safeToBorrowFocus(): Boolean {
        if (getSystemService(KeyguardManager::class.java).isKeyguardLocked) return false
        val open = windows
        if (open.any { it.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD }) return false
        // The shade and quick replies are focused system windows.
        return open.none { it.type == AccessibilityWindowInfo.TYPE_SYSTEM && it.isFocused }
    }

    private fun borrowFocus() {
        removeProbe()
        val wm = getSystemService(WindowManager::class.java)
        val view = object : View(this) {
            override fun onWindowFocusChanged(hasFocus: Boolean) {
                super.onWindowFocusChanged(hasFocus)
                if (!hasFocus) return
                Clipboard.send(Clipboard.read(context, skipSensitive = true), force = false)
                handler.post { removeProbe() }
            }
        }
        val params = WindowManager.LayoutParams(1, 1, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM, PixelFormat.TRANSLUCENT)
            .apply { gravity = Gravity.TOP or Gravity.START }
        if (runCatching { wm.addView(view, params) }.isSuccess) {
            probe = view
            handler.postDelayed({ if (probe === view) removeProbe() }, 250)
        }
    }

    private fun removeProbe() {
        probe?.let { runCatching { getSystemService(WindowManager::class.java).removeViewImmediate(it) } }
        probe = null
    }

    private companion object {
        val COPIED = Regex("\\bcopied\\b")
        const val SYSTEM_UI = "com.android.systemui"
    }

    override fun onInterrupt() {}
    override fun onDestroy() { handler.removeCallbacksAndMessages(null); removeProbe(); super.onDestroy() }
}

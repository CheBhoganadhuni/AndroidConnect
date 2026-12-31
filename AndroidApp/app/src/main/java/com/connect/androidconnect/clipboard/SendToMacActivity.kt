package com.connect.androidconnect.clipboard

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import com.connect.androidconnect.bridge.Bridge
import com.connect.androidconnect.bridge.BridgeService

/**
 * An invisible screen behind every "Send to Mac" button: the share sheet, the text-selection menu,
 * the notification and the Quick Settings tile. Being a real screen for an instant is what lets it
 * read the clipboard with no special permission.
 */
class SendToMacActivity : Activity() {

    private var readClipboard = false

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        when {
            !Bridge.isConnected -> done("Connect your Mac first")
            intent.action == Intent.ACTION_PROCESS_TEXT -> text(intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString())
            intent.action == Intent.ACTION_SEND || intent.action == Intent.ACTION_SEND_MULTIPLE -> shared()
            else -> readClipboard = true
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && readClipboard) { readClipboard = false; text(Clipboard.read(this, skipSensitive = false)) }
    }

    private fun text(value: String?) = done(when (Clipboard.send(value, force = true)) {
        Clipboard.Result.SENT -> "Copied to your Mac"
        Clipboard.Result.EMPTY -> "There's no text to send"
        else -> "Connect your Mac first"
    })

    private fun shared() {
        val uris = streams()
        if (uris.isEmpty()) { text(intent.getStringExtra(Intent.EXTRA_TEXT)); return }
        val clip = ClipData.newRawUri("files", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        // Handing the files to the service keeps our permission to read them after this screen closes.
        startForegroundService(Intent(this, BridgeService::class.java).setAction(BridgeService.ACTION_SHARE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION).apply { clipData = clip })
        done(if (uris.size == 1) "Sending to your Mac" else "Sending ${uris.size} files to your Mac")
    }

    @Suppress("DEPRECATION")
    private fun streams(): List<Uri> = if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)).orEmpty()
    } else listOfNotNull(
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableExtra(Intent.EXTRA_STREAM))

    private fun done(message: String) {
        Toast.makeText(applicationContext, message, Toast.LENGTH_SHORT).show()
        finish()
    }

    companion object {
        fun clipboardIntent(context: Context): Intent = Intent(context, SendToMacActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
    }
}

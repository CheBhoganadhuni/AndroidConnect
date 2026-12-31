package com.connect.androidconnect

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.connect.androidconnect.bridge.BridgeService
import com.connect.androidconnect.bridge.Prefs

/** Brings the bridge back after a restart or an app update, if the user had left it on. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (Prefs(context).enabled) runCatching { BridgeService.start(context) }
    }
}

package com.connect.androidconnect.clipboard

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.connect.androidconnect.bridge.Bridge

/** Quick Settings tile: one tap sends the clipboard to the Mac. */
class ClipboardTile : TileService() {
    override fun onStartListening() {
        qsTile?.apply { state = if (Bridge.isConnected) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE; updateTile() }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        val intent = SendToMacActivity.clipboardIntent(this)
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(PendingIntent.getActivity(this, 2, intent, PendingIntent.FLAG_IMMUTABLE))
        else @Suppress("DEPRECATION") startActivityAndCollapse(intent)
    }
}

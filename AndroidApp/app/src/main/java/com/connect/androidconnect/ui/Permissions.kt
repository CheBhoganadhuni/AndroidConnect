package com.connect.androidconnect.ui

import android.Manifest
import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.connect.androidconnect.clipboard.AutoClipboardService
import com.connect.androidconnect.service.NotificationService

object Permissions {
    fun files(c: Context) = if (Build.VERSION.SDK_INT >= 30) Environment.isExternalStorageManager()
        else ContextCompat.checkSelfPermission(c, Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED

    fun postNotifications(c: Context) = NotificationManagerCompat.from(c).areNotificationsEnabled()
    fun readNotifications(c: Context) = isListed(c, "enabled_notification_listeners", NotificationService::class.java)
    fun background(c: Context) = c.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(c.packageName)

    fun autoClipboard(c: Context) = isListed(c, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, AutoClipboardService::class.java)

    private fun isListed(c: Context, setting: String, service: Class<*>) =
        Settings.Secure.getString(c.contentResolver, setting).orEmpty().split(':')
            .any { ComponentName.unflattenFromString(it) == ComponentName(c, service) }

    /** Opens the given settings page, or this app's own page on phones that lack it. */
    private fun open(c: Context, intent: Intent) {
        runCatching { c.startActivity(intent) }.onFailure { runCatching { c.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkg(c))) } }
    }
    private fun pkg(c: Context) = Uri.parse("package:${c.packageName}")

    fun askFiles(c: Context) { if (Build.VERSION.SDK_INT >= 30) open(c, Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, pkg(c))) }
    fun openReadNotifications(c: Context) = open(c, Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
    fun openAccessibility(c: Context) = open(c, Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
    fun openAppNotifications(c: Context) = open(c, Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, c.packageName))
    /** Android only lets the user turn this off, in its own list. */
    fun openBattery(c: Context) = open(c, Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
    @SuppressLint("BatteryLife")
    fun askBackground(c: Context) = open(c, Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkg(c)))
}

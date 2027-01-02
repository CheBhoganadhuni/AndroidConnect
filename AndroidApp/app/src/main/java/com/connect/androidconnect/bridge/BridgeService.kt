package com.connect.androidconnect.bridge

import android.annotation.SuppressLint
import com.connect.androidconnect.core.sha256
import com.connect.androidconnect.core.hex
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import com.connect.androidconnect.MainActivity
import com.connect.androidconnect.R
import com.connect.androidconnect.clipboard.Clipboard
import com.connect.androidconnect.clipboard.SendToMacActivity
import com.connect.androidconnect.core.BridgeHost
import com.connect.androidconnect.core.BridgeServer
import com.connect.androidconnect.core.Identity
import com.connect.androidconnect.core.PairRequest
import com.connect.androidconnect.core.PhoneFiles
import com.connect.androidconnect.core.Progress
import com.connect.androidconnect.core.Shared
import com.connect.androidconnect.core.Wallpaper
import com.connect.androidconnect.core.Wire
import com.connect.androidconnect.service.NotificationService
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap

class BridgeService : Service(), BridgeHost {

    private val main = Handler(Looper.getMainLooper())
    private lateinit var prefs: Prefs
    private var server: BridgeServer? = null
    private var battery: BatteryMonitor? = null
    private var newFiles: NewFileMonitor? = null
    private var pairAnswer: CompletableFuture<Boolean>? = null
    private val shares = ConcurrentHashMap<String, Shared>()

    override val deviceId get() = prefs.deviceId
    override val model: String get() = Build.MODEL
    // ANDROID_ID survives a reinstall and is different for every app, so it can't be used to track anyone.
    override val hardwareId: String by lazy {
        @SuppressLint("HardwareIds")
        val id = Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID).orEmpty()
        if (id.isEmpty()) "" else sha256("android-connect:$id".toByteArray()).hex()
    }
    override val deviceName: String
        get() = Settings.Global.getString(contentResolver, "device_name")?.takeIf { it.isNotBlank() } ?: Build.MODEL

    // MARK: Lifecycle

    override fun onCreate() {
        super.onCreate()
        prefs = Prefs(this)
        createChannels()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        goForeground()
        when (intent?.action) {
            ACTION_STOP -> { prefs.enabled = false; stopSelf(); return START_NOT_STICKY }
            ACTION_ALLOW -> { pairAnswer?.complete(true); return START_STICKY }
            ACTION_DENY -> { pairAnswer?.complete(false); return START_STICKY }
        }
        // Starting twice is normal (boot, then the user opens the app), so this must be harmless.
        if (server == null) startBridge()
        if (intent?.action == ACTION_SHARE) share(intent)
        return START_STICKY
    }

    private fun startBridge() {
        val index = AndroidMediaIndex(this) { newFiles?.ignore(it.absolutePath) }
        val files = PhoneFiles({ storageVolumes(this) }, index)
        try {
            val identity = Identity.loadOrCreate(File(filesDir, "identity.p12"))
            server = BridgeServer(identity, Bridge.trust(this), files, this).also { it.start() }
        } catch (e: Exception) {
            Log.e(TAG, "Couldn't start", e)
            server = null
            Bridge.update { it.copy(running = false, problem = "Couldn't start. Restart the phone and try again.") }
            stopSelf()
            return
        }
        Bridge.service = this
        Bridge.refreshPaired(this)
        Bridge.update { it.copy(running = true, problem = null) }
        battery = BatteryMonitor(this) { push(it) }
        newFiles = NewFileMonitor(this, index, files) { if (prefs.fileAlerts) push(it) }.also { it.start() }
        watchNetwork()
        Thread { runCatching { files.cleanStaging() } }.start()
    }

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        pairAnswer?.complete(false)
        networkCallback?.let { runCatching { getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it) } }
        unadvertise()
        battery?.stop()
        newFiles?.stop()
        // Closing sockets touches the network, which Android forbids on the main thread.
        server?.let { s -> Thread { s.stop() }.start() }
        server = null
        releaseLocks()
        if (Bridge.service === this) Bridge.service = null
        Bridge.update { it.copy(running = false, macName = null, macId = null, pairing = null, transfers = emptyList()) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    fun push(event: JSONObject): Boolean = server?.push(event) ?: false

    fun forget(macId: String) {
        Bridge.trust(this).forget(macId)
        Bridge.refreshPaired(this)
        server?.let { s -> Thread { s.disconnect(macId) }.start() }
    }

    fun answerPairing(allow: Boolean) { pairAnswer?.complete(allow) }

    // MARK: Discovery

    private var registration: NsdManager.RegistrationListener? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val advertise = Runnable { unadvertise(); register() }

    /** Announces the phone again whenever Wi-Fi changes, so the Mac finds it right away. */
    private fun watchNetwork() {
        register()
        val cb = object : ConnectivityManager.NetworkCallback() {
            private var first = true
            override fun onAvailable(network: Network) {
                if (first) { first = false; return }
                main.removeCallbacks(advertise); main.postDelayed(advertise, 800)
            }
        }
        networkCallback = cb
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(cb)
    }

    private fun register() {
        val info = NsdServiceInfo().apply {
            serviceName = deviceName.take(40)
            serviceType = Wire.SERVICE_TYPE
            port = Wire.PORT
            setAttribute("id", deviceId)
            setAttribute("v", Wire.VERSION.toString())
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(i: NsdServiceInfo) {}
            override fun onRegistrationFailed(i: NsdServiceInfo, code: Int) { Log.w(TAG, "Announce failed: $code") }
            override fun onServiceUnregistered(i: NsdServiceInfo) {}
            override fun onUnregistrationFailed(i: NsdServiceInfo, code: Int) {}
        }
        registration = listener
        runCatching { getSystemService(NsdManager::class.java).registerService(info, NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    private fun unadvertise() {
        registration?.let { runCatching { getSystemService(NsdManager::class.java).unregisterService(it) } }
        registration = null
    }

    // MARK: BridgeHost (called on background threads)

    override fun askToPair(request: PairRequest, answer: CompletableFuture<Boolean>) {
        main.post {
            if (answer.isDone) return@post
            pairAnswer = answer
            Bridge.update { it.copy(pairing = request) }
            showPairNotification(request)
        }
        answer.whenComplete { _, _ ->
            main.post {
                if (pairAnswer === answer) pairAnswer = null
                Bridge.update { if (it.pairing == request) it.copy(pairing = null) else it }
                notifications.cancel(PAIR_ID)
            }
        }
    }

    override fun onConnected(macId: String, macName: String) {
        Bridge.refreshPaired(this)
        Bridge.update { it.copy(macName = macName, macId = macId) }
        main.post { battery?.stop(); battery?.start(); refreshNotification() }
    }

    override fun onDisconnected() {
        Bridge.update { it.copy(macName = null, macId = null) }
        main.post { battery?.stop(); refreshNotification() }
    }

    override fun onEvent(event: JSONObject) {
        when (event.optString("type")) {
            "clipboard" -> event.optString("text").takeIf { it.isNotEmpty() }?.let { text -> main.post { Clipboard.receive(this, text) } }
            "notification_dismiss" -> NotificationService.dismiss(event.optString("key"))
            "notification_reply" -> NotificationService.reply(this, event.optString("key"), event.optString("text"))
        }
    }

    override fun onProgress(progress: Progress) {
        Bridge.update { s ->
            val others = s.transfers.filter { it.id != progress.id }
            s.copy(transfers = if (progress.finished) others else (others + progress).sortedBy { it.id })
        }
        main.post { if (Bridge.state.value.transfers.isEmpty()) releaseLocks() else holdLocks() }
    }

    override fun shared(id: String): Shared? = shares[id]
    override fun log(message: String) { Log.i(TAG, message) }

    // MARK: Sharing to the Mac

    private fun share(intent: Intent) {
        val clip = intent.clipData ?: return
        val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
        Thread {
            val items = JSONArray()
            uris.forEach { uri ->
                val shared = runCatching { describe(uri) }.getOrNull() ?: return@forEach
                val id = UUID.randomUUID().toString()
                shares[id] = shared
                items.put(JSONObject().put("id", id).put("name", shared.name).put("size", shared.size))
            }
            if (items.length() > 0) push(JSONObject().put("type", "share").put("items", items))
        }.start()
    }

    private fun describe(uri: Uri): Shared {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "Shared file"
        var size = -1L
        contentResolver.query(uri, null, null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                c.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { c.getString(it)?.let { n -> name = n } }
                c.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !c.isNull(it) }?.let { size = c.getLong(it) }
            }
        }
        if (size > 0) return Shared(name, size) { contentResolver.openInputStream(uri)!! }
        // Some apps don't say how big a file is, so keep a copy we can measure.
        val copy = File(cacheDir, "share-${UUID.randomUUID()}")
        contentResolver.openInputStream(uri)!!.use { i -> copy.outputStream().use { i.copyTo(it) } }
        return Shared(name, copy.length()) { copy.inputStream() }
    }

    override fun wallpaper(have: Int): Wallpaper? = HomeWallpaper.read(this, have)

    // MARK: Staying awake, only while a transfer runs

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    private fun holdLocks() {
        if (wake != null) return
        wake = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AndroidConnect:transfer").apply { acquire(3 * 60 * 60 * 1000L) }
        @Suppress("DEPRECATION")
        val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
        wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
            .createWifiLock(mode, "AndroidConnect:transfer").apply { acquire() }
    }

    private fun releaseLocks() {
        wake?.let { if (it.isHeld) it.release() }; wake = null
        wifi?.let { if (it.isHeld) it.release() }; wifi = null
    }

    // MARK: Notifications

    private val notifications get() = getSystemService(NotificationManager::class.java)

    private fun createChannels() {
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL_STATUS, "Connection status", NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL_PAIR, "Connection requests", NotificationManager.IMPORTANCE_HIGH))
    }

    private fun goForeground() {
        if (Build.VERSION.SDK_INT >= 29) startForeground(STATUS_ID, statusNotification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        else startForeground(STATUS_ID, statusNotification())
    }

    private fun refreshNotification() { if (server != null) notifications.notify(STATUS_ID, statusNotification()) }

    private fun serviceIntent(action: String) = PendingIntent.getForegroundService(this, action.hashCode(),
        Intent(this, BridgeService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun openApp() = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)

    private fun action(title: String, intent: PendingIntent) = Notification.Action.Builder(null, title, intent).build()

    private fun statusNotification(): Notification {
        val mac = Bridge.state.value.macName
        return Notification.Builder(this, CHANNEL_STATUS)
            .setSmallIcon(R.drawable.ic_mark)
            .setContentTitle(if (mac != null) "Connected to $mac" else "Ready to connect")
            .setContentText(if (mac != null) "Files, notifications and clipboard are linked" else "Open Android Connect on your Mac")
            .setContentIntent(openApp()).setOngoing(true).setShowWhen(false)
            .apply {
                if (mac != null) addAction(action("Send clipboard", PendingIntent.getActivity(this@BridgeService, 1,
                    SendToMacActivity.clipboardIntent(this@BridgeService), PendingIntent.FLAG_IMMUTABLE)))
            }
            .addAction(action("Turn off", serviceIntent(ACTION_STOP)))
            .build()
    }

    private fun showPairNotification(r: PairRequest) {
        notifications.notify(PAIR_ID, Notification.Builder(this, CHANNEL_PAIR)
            .setSmallIcon(R.drawable.ic_mark)
            .setContentTitle("Allow ${r.macName}?")
            .setContentText("Check that the Mac shows ${r.code.chunked(3).joinToString(" ")}")
            .setCategory(Notification.CATEGORY_CALL).setContentIntent(openApp()).setAutoCancel(false)
            .setTimeoutAfter(60_000)
            .addAction(action("Allow", serviceIntent(ACTION_ALLOW)))
            .addAction(action("Don't allow", serviceIntent(ACTION_DENY)))
            .build())
    }

    companion object {
        private const val TAG = "AndroidConnect"
        private const val CHANNEL_STATUS = "status"
        private const val CHANNEL_PAIR = "pairing"
        private const val STATUS_ID = 1
        private const val PAIR_ID = 2
        const val ACTION_STOP = "com.connect.androidconnect.STOP"
        const val ACTION_ALLOW = "com.connect.androidconnect.ALLOW"
        const val ACTION_DENY = "com.connect.androidconnect.DENY"
        const val ACTION_SHARE = "com.connect.androidconnect.SHARE"

        fun start(context: Context) {
            Prefs(context).enabled = true
            context.startForegroundService(Intent(context, BridgeService::class.java))
        }
        fun stop(context: Context) {
            Prefs(context).enabled = false
            context.stopService(Intent(context, BridgeService::class.java))
        }
    }
}

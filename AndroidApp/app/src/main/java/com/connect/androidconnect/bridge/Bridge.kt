package com.connect.androidconnect.bridge

import android.content.Context
import com.connect.androidconnect.core.PairRequest
import com.connect.androidconnect.core.Progress
import com.connect.androidconnect.core.TrustStore
import com.connect.androidconnect.core.TrustedMac
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONObject
import java.io.File
import java.util.UUID

data class BridgeState(
    val running: Boolean = false,
    val macName: String? = null,
    val macId: String? = null,
    val pairing: PairRequest? = null,
    val transfers: List<Progress> = emptyList(),
    val paired: List<TrustedMac> = emptyList(),
    val problem: String? = null,
)

/** The one place that knows what the bridge is doing. The screen and the services all read it. */
object Bridge {
    private val _state = MutableStateFlow(BridgeState())
    val state: StateFlow<BridgeState> = _state
    internal fun update(change: (BridgeState) -> BridgeState) = _state.update(change)

    @Volatile internal var service: BridgeService? = null
    val isConnected get() = _state.value.macName != null

    /** Sends an event to the Mac. False when no Mac is connected. */
    fun push(event: JSONObject): Boolean = isConnected && service?.push(event) == true

    @Volatile private var trustStore: TrustStore? = null
    fun trust(context: Context): TrustStore = trustStore ?: synchronized(this) {
        trustStore ?: TrustStore(File(context.applicationContext.filesDir, "trusted-macs.json")).also { trustStore = it }
    }
    fun refreshPaired(context: Context) { val all = trust(context).all(); update { it.copy(paired = all) } }
}

class Prefs(context: Context) {
    private val p = context.applicationContext.getSharedPreferences("settings", Context.MODE_PRIVATE)
    /** What the user last chose, so a restart brings the bridge back only if they left it on. */
    var enabled: Boolean
        get() = p.getBoolean("enabled", false)
        set(v) = p.edit().putBoolean("enabled", v).apply()
    var mirrorNotifications: Boolean
        get() = p.getBoolean("mirror", true)
        set(v) = p.edit().putBoolean("mirror", v).apply()
    var fileAlerts: Boolean
        get() = p.getBoolean("fileAlerts", true)
        set(v) = p.edit().putBoolean("fileAlerts", v).apply()
    val deviceId: String
        get() = p.getString("deviceId", null) ?: UUID.randomUUID().toString().also { p.edit().putString("deviceId", it).commit() }
}

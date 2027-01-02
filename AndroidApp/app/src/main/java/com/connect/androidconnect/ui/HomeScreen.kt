package com.connect.androidconnect.ui

import com.connect.androidconnect.R
import androidx.compose.ui.res.painterResource
import android.Manifest
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.connect.androidconnect.BuildConfig
import com.connect.androidconnect.UpdateChecker
import com.connect.androidconnect.bridge.Bridge
import com.connect.androidconnect.bridge.BridgeService
import com.connect.androidconnect.bridge.BridgeState
import com.connect.androidconnect.bridge.Prefs
import com.connect.androidconnect.clipboard.SendToMacActivity
import com.connect.androidconnect.core.PairRequest
import com.connect.androidconnect.core.Progress

@Composable
fun HomeScreen() {
    val context = LocalContext.current
    val state by Bridge.state.collectAsState()
    val prefs = remember { Prefs(context) }

    // Permissions change in the Settings app, so look again each time the user returns.
    var checks by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { checks++; onPauseOrDispose { } }
    val files = remember(checks) { Permissions.files(context) }
    val canNotify = remember(checks) { Permissions.postNotifications(context) }
    val reads = remember(checks) { Permissions.readNotifications(context) }
    val background = remember(checks) { Permissions.background(context) }
    val auto = remember(checks) { Permissions.autoClipboard(context) }
    var mirror by remember { mutableStateOf(prefs.mirrorNotifications) }
    var alerts by remember { mutableStateOf(prefs.fileAlerts) }

    val askStorage = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { checks++ }
    val askNotify = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        checks++
        if (!granted) Permissions.openAppNotifications(context)
    }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) context.startActivity(Intent(context, SendToMacActivity::class.java)
            .setAction(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList<Uri>(uris)))
    }

    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
            .verticalScroll(rememberScrollState()).safeDrawingPadding().padding(horizontal = 20.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(painterResource(R.drawable.ic_mark), null, Modifier.size(32.dp), tint = MaterialTheme.colorScheme.primary)
            Text("Android Connect", fontSize = 22.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onBackground)
        }

        StatusCard(state, ready = files && canNotify) { on -> if (on) BridgeService.start(context) else BridgeService.stop(context) }

        AnimatedVisibility(state.macName != null) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                QuickAction(Icons.Rounded.UploadFile, "Send files", Modifier.weight(1f)) { pick.launch(arrayOf("*/*")) }
                QuickAction(Icons.Rounded.ContentPaste, "Send clipboard", Modifier.weight(1f)) {
                    context.startActivity(SendToMacActivity.clipboardIntent(context))
                }
            }
        }

        if (state.transfers.isNotEmpty()) Section("Transfers") { state.transfers.forEach { TransferRow(it) } }

        if (!files || !canNotify) Section("Finish setting up") {
            if (!files) SetupRow(Icons.Rounded.Folder, "Files", "So your Mac can browse, send and save files") {
                if (Build.VERSION.SDK_INT >= 30) Permissions.askFiles(context)
                else askStorage.launch(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE))
            }
            if (!canNotify) SetupRow(Icons.Rounded.NotificationsActive, "Connection requests", "So this phone can ask before a Mac connects") {
                if (Build.VERSION.SDK_INT >= 33) askNotify.launch(Manifest.permission.POST_NOTIFICATIONS) else Permissions.openAppNotifications(context)
            }
        }

        Section("Features") {
            SwitchRow(Icons.Rounded.Notifications, "Show notifications on Mac", "Read, reply and dismiss from your Mac", mirror && reads) { on ->
                mirror = on; prefs.mirrorNotifications = on
                if (on && !reads) Permissions.openReadNotifications(context)
            }
            SwitchRow(Icons.Rounded.PhotoLibrary, "New file alerts", "Tell your Mac about new photos and downloads", alerts) { alerts = it; prefs.fileAlerts = it }
            SwitchRow(Icons.Rounded.ContentCopy, "Automatic clipboard",
                "Sends whatever you copy, from any app. Uses accessibility access, which some banking and UPI apps refuse to run with.", auto) {
                Permissions.openAccessibility(context)
            }
            SwitchRow(Icons.Rounded.BatteryChargingFull, "Stay connected", "Keeps the link alive while your screen is off.", background) { on ->
                if (on) Permissions.askBackground(context) else Permissions.openBattery(context)
            }
        }

        Text("Without automatic clipboard, select text and choose Send to Mac, or use the Quick Settings tile. Text copied on your Mac always arrives here by itself.",
            fontSize = 13.sp, lineHeight = 18.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)

        if (state.paired.isNotEmpty()) Section("Allowed Macs") { state.paired.forEach { mac -> PairedRow(mac.name,
            if (mac.id == state.macId) "Connected now" else "Allowed on " + android.text.format.DateUtils.formatDateTime(context, mac.pairedAt, android.text.format.DateUtils.FORMAT_SHOW_DATE)) {
            Bridge.service?.forget(mac.id) ?: run { Bridge.trust(context).forget(mac.id); Bridge.refreshPaired(context) }
        } } }

        TextButton(onClick = { UpdateChecker.checkManually(context) }, Modifier.align(Alignment.CenterHorizontally)) {
            Text("Version ${BuildConfig.VERSION_NAME} · Check for updates")
        }
        TextButton(onClick = { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://myself.pericardium.in"))) } },
            Modifier.align(Alignment.CenterHorizontally)) {
            Text("By Pericardium", fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }

    state.pairing?.let { PairDialog(it) }
}

@Composable
private fun StatusCard(state: BridgeState, ready: Boolean, onToggle: (Boolean) -> Unit) {
    val connected = state.macName != null
    val c = MaterialTheme.colorScheme
    val back by animateColorAsState(if (connected) c.primary else c.surface, label = "card")
    val fore = if (connected) c.onPrimary else c.onSurface
    Surface(shape = MaterialTheme.shapes.large, color = back, contentColor = fore) {
        Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
            LinkGraphic(state.running, connected, fore)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(state.macName ?: if (state.running) "Ready to connect" else "Off",
                        fontSize = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(state.problem ?: when {
                        connected -> "Connected and encrypted"
                        state.running -> "Open Android Connect on your Mac. Same Wi-Fi or this phone's hotspot."
                        ready -> "Turn on to link with your Mac"
                        else -> "Finish setting up below first"
                    }, fontSize = 14.sp, lineHeight = 19.sp, color = fore.copy(alpha = .78f))
                }
                Switch(state.running, onToggle, enabled = ready || state.running, colors = if (connected)
                    SwitchDefaults.colors(checkedTrackColor = c.onPrimary, checkedThumbColor = c.primary) else SwitchDefaults.colors())
            }
        }
    }
}

/** The phone and the Mac, with a line between them that fills in once they're linked. */
@Composable
private fun LinkGraphic(running: Boolean, connected: Boolean, color: Color) {
    val pulse by rememberInfiniteTransition(label = "search").animateFloat(.25f, 1f, infiniteRepeatable(tween(900), RepeatMode.Reverse), label = "pulse")
    Row(Modifier.fillMaxWidth(), Arrangement.Center, Alignment.CenterVertically) {
        Icon(Icons.Rounded.Smartphone, null, Modifier.size(40.dp).alpha(if (running) 1f else .4f))
        Row(Modifier.padding(horizontal = 14.dp), Arrangement.spacedBy(6.dp)) {
            repeat(5) { Box(Modifier.size(if (connected) 14.dp else 6.dp, 4.dp).clip(CircleShape)
                .background(color.copy(alpha = if (connected) 1f else if (running) pulse * .6f else .2f))) }
        }
        Icon(Icons.Rounded.LaptopMac, null, Modifier.size(48.dp).alpha(if (connected) 1f else .4f))
    }
}

@Composable
private fun QuickAction(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Surface(onClick, modifier, shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surface) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(icon, null, tint = MaterialTheme.colorScheme.primary)
            Text(label, fontWeight = FontWeight.Medium)
        }
    }
}

@Composable
private fun Section(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, Modifier.padding(start = 4.dp), fontSize = 14.sp, fontWeight = FontWeight.Medium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Surface(shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surface) { Column(content = content) }
    }
}

@Composable
private fun RowBody(icon: ImageVector, title: String, detail: String?, modifier: Modifier = Modifier, end: @Composable () -> Unit) {
    Row(modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(horizontal = 16.dp)) {
            Text(title, fontWeight = FontWeight.Medium)
            if (detail != null) Text(detail, fontSize = 13.sp, lineHeight = 18.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        end()
    }
}

@Composable
private fun SetupRow(icon: ImageVector, title: String, detail: String, onClick: () -> Unit) =
    RowBody(icon, title, detail) { FilledTonalButton(onClick) { Text("Allow") } }

@Composable
private fun SwitchRow(icon: ImageVector, title: String, detail: String, on: Boolean, onChange: (Boolean) -> Unit) =
    RowBody(icon, title, detail, Modifier.clickable(role = Role.Switch) { onChange(!on) }) { Switch(on, onChange) }

@Composable
private fun PairedRow(name: String, detail: String, onForget: () -> Unit) {
    var ask by remember { mutableStateOf(false) }
    RowBody(Icons.Rounded.LaptopMac, name, detail) { TextButton({ ask = true }) { Text("Remove") } }
    if (ask) AlertDialog({ ask = false }, title = { Text("Remove $name?") },
        text = { Text("It will disconnect, and you'll need to allow it again to reconnect.") },
        confirmButton = { TextButton({ ask = false; onForget() }) { Text("Remove") } },
        dismissButton = { TextButton({ ask = false }) { Text("Cancel") } })
}

@Composable
private fun TransferRow(t: Progress) {
    val fraction = if (t.total > 0) t.done.toFloat() / t.total else 0f
    RowBody(if (t.toPhone) Icons.Rounded.Download else Icons.Rounded.Upload, t.name, if (t.toPhone) "From your Mac" else "To your Mac") { Text("${(fraction * 100).toInt()}%") }
    LinearProgressIndicator({ fraction }, Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 14.dp))
}

@Composable
private fun PairDialog(r: PairRequest) {
    fun answer(yes: Boolean) { Bridge.service?.answerPairing(yes) }
    AlertDialog({ }, icon = { Icon(Icons.Rounded.LaptopMac, null) },
        title = { Text("Allow ${r.macName}?", textAlign = TextAlign.Center) },
        text = {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Text("Check that your Mac shows this number:")
                Text(r.code.chunked(3).joinToString(" "), Modifier.fillMaxWidth(), fontSize = 36.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.onSurface)
                Text("It will be able to open files on this phone. You only need to do this once.")
            }
        },
        confirmButton = { Button({ answer(true) }) { Text("Allow") } },
        dismissButton = { TextButton({ answer(false) }) { Text("Don't allow") } })
}

package com.connect.androidconnect

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.connect.androidconnect.bridge.Bridge
import com.connect.androidconnect.bridge.BridgeService
import com.connect.androidconnect.bridge.Prefs
import com.connect.androidconnect.ui.ConnectTheme
import com.connect.androidconnect.ui.HomeScreen
import com.connect.androidconnect.ui.Permissions

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Bridge.refreshPaired(this)
        setContent { ConnectTheme { HomeScreen() } }
        UpdateChecker.checkOnce(this)
    }

    override fun onStart() {
        super.onStart()
        // If the phone's battery manager killed the bridge, opening the app brings it back.
        if (Prefs(this).enabled && !Bridge.state.value.running && Permissions.files(this)) BridgeService.start(this)
    }
}

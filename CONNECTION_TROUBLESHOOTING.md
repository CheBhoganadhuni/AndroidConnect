# Troubleshooting

**The Mac keeps looking for the phone**
- Both apps must be version 2 or newer, and the phone app must be switched on.
- Both must be on the same network. Guest, office and college Wi-Fi often stop devices from seeing each other. The phone's hotspot always avoids this.
- On the Mac, check System Settings > Privacy & Security > Local Network > Android Connect.
- A VPN on either side can get in the way. Try with it off.

**It disconnects when the phone's screen is off**
Tap **Allow** next to **Stay connected** in the phone app. On Realme, Oppo, OnePlus, Xiaomi and Vivo, also allow auto-launch and background activity for Android Connect in the phone's battery settings.

**"Needs to allow this Mac again"**
The Mac was removed on the phone, or the phone app was reinstalled. Click Connect and allow it again.

**"Another Mac is connected"**
The phone links to one Mac at a time. Disconnect the other one first.

**No notifications on the Mac**
Turn on **Show notifications on Mac** in the phone app, check System Settings > Notifications > Android Connect on the Mac, then try the `codesign` command in the README.

**Transfers are slow**
Hotspots often use the crowded 2.4 GHz band. Set the hotspot to 5 GHz in the phone's hotspot settings.

**A banking or UPI app complains**
Turn off **Automatic clipboard**. Nothing else in the app uses accessibility.

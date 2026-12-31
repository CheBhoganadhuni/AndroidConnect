<img src="branding/icon-rounded.png" width="96" alt="">

# Android Connect

Connects an Android phone to a Mac over your own Wi-Fi or the phone's hotspot. Browse and move files, share the clipboard, and see and answer phone notifications. No cloud and no accounts.

**Version 2 needs both apps updated together.** Version 1 and version 2 can't talk to each other.

## Updating from version 1

Use the update button in each app, on the phone and on the Mac. Then switch Android Connect on, click **Connect** on the Mac and tap **Allow** on the phone once. If you used automatic clipboard, switch it on again. Your files and other permissions stay as they were.

## Install

Get both files from the [latest release](https://github.com/CheBhoganadhuni/AndroidConnect/releases/latest).

### Phone (Android 8 or newer)

1. Open the `.apk` and allow installs from that source when asked. If Play Protect stops it, choose **Install anyway**.
2. Open Android Connect, switch it on, and allow file access.
3. Optional: turn on notifications on Mac, new file alerts, and **Stay connected**. The last one matters on phones that close background apps.

If a permission is greyed out as a "Restricted setting", open the phone's Settings > Apps > Android Connect > ⋮ > **Allow restricted settings**.

### Mac (macOS 13 or newer)

1. Unzip and drag `AndroidConnect.app` to Applications.
2. Open it. macOS blocks it the first time because it isn't signed with a paid Apple account. Click **Done**, go to System Settings > Privacy & Security, scroll down and click **Open Anyway**. You only do this once: updates from inside the app don't ask again.
3. Allow local network access when asked. Without it, the Mac can't find the phone.
4. If notifications never appear, run this once and reopen the app:

   ```bash
   codesign --force --deep --sign - /Applications/AndroidConnect.app
   ```

### Connect

Put both on the same Wi-Fi, or join the Mac to the phone's hotspot. Click the menu bar icon and choose **Connect**. The phone shows a six-digit number. If it matches the Mac's, tap **Allow**. After that they reconnect by themselves.

### Several Macs or phones on one network

A Mac can see every phone nearby that's running the app, but it only gets in after that phone's owner taps Allow. So friends sharing one Wi-Fi each reach only their own phone. A phone links to one Mac at a time: if several allowed Macs are around, the first gets it and the others are told the phone is busy.

## What it does

| | |
|---|---|
| Files | Browse, search, preview, open, and save to the Mac. Drag files or whole folders onto the window or the menu bar icon to send them. |
| Transfers | Show progress and speed, can be cancelled, and carry on after a dropped connection. An existing file is never replaced: the new one becomes `name (1)`. |
| Clipboard, Mac to phone | Automatic. Text a password manager marks as secret stays on the Mac. |
| Clipboard, phone to Mac | Select text and choose **Send to Mac**, or use the share sheet, the notification button or the Quick Settings tile. **Automatic clipboard** is optional, see below. |
| Notifications | Show on the Mac. Reply, dismiss or mute an app from there. |
| Cable | Used automatically if USB debugging is on and the Mac has Android's `adb`. |

### About automatic clipboard

Android only lets the app on screen read the clipboard. The one way around it is an accessibility service, and some banking and UPI apps refuse to run while one is on. So it's off by default, and everything else works without it. When it's on, text you copy in any app reaches the Mac about a second later. If the keyboard is open, it waits until you close it.

## Security

- All traffic is encrypted with TLS. The Mac remembers the phone's key when you pair and refuses anything else at that address.
- The phone shares nothing until you tap Allow. The matching number shows that nobody is sitting in between.
- Each Mac gets its own secret. Remove a Mac in the phone app and it is locked out at once.
- The Mac keeps its secret in a file only your user account can read (`~/Library/Application Support/Android Connect`), not in the Keychain. Without a paid Apple signature, the Keychain would ask for your password after every update.

## Something not working?

See [CONNECTION_TROUBLESHOOTING.md](CONNECTION_TROUBLESHOOTING.md).

## For developers

```
MacApp/Sources/BridgeCore       connection, pairing, discovery, transfers (no interface code)
MacApp/Sources/AndroidConnect   the Mac app (SwiftUI)
MacApp/Sources/LinkTest         tests the Mac's connection code
AndroidApp/.../core             server, pairing, files (plain Kotlin, tested on a computer)
AndroidApp/.../bridge           foreground service, media index, battery, new files
AndroidApp/.../clipboard, ui    clipboard and screens (Compose)
```

The phone listens on TLS port 58002 and announces `_androidconnect2._tcp`. Each message is a 4-byte length followed by JSON, and file contents follow as raw bytes. Events, browsing, previews and transfers each use their own connections, so a big copy doesn't slow down browsing. On a hotspot the Mac also tries the router's address, because there the router is the phone.

Build and test:

```bash
bash build_mac.sh
```

```bash
bash build_apk.sh
```

```bash
bash scripts/test_mac_link.sh
```

### Releasing

1. Set the version in `MacApp/Resources/Info.plist` (both version keys) and `AndroidApp/app/build.gradle` (`versionName`, and raise `versionCode`).
2. Run both build scripts.
3. Attach the `.zip` and `.apk` from `dist/` to one GitHub release tagged `v<X.Y.Z>`. Both apps find their own file there.

Android only accepts an update signed with the same key. Releases use this Mac's debug key, `~/.android/debug.keystore`, so **back that file up**. If it's lost, everyone has to uninstall before updating.

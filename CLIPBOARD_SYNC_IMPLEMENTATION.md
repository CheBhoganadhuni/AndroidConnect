# How clipboard sync works

**Mac to phone** is automatic. The Mac checks its clipboard's change counter twice a second and sends new text. It skips copied files, text over 200,000 characters, and anything a password manager marks as concealed.

**Phone to Mac** can't be automatic without special access, because Android 10 and later only let the app on screen read the clipboard. There are two ways:

1. **Send to Mac** (no special access): the text selection menu, share sheet, notification button or Quick Settings tile. A tiny invisible screen opens for a moment, reads the clipboard and closes.
2. **Automatic clipboard** (off by default): an accessibility service that acts after a copy. From Android 13 the phone itself announces every copy ("Text copied"), whichever app made it, and the service listens for that. Older phones don't announce it, so there it goes by a tap on Copy, Cut or a button starting with "Copy" ("Copy UPI ID"), or an app's short "Copied" message. It waits up to two minutes while the keyboard, notification shade or lock screen is showing, so it doesn't interrupt replies. The text reaches the Mac about a second after a copy, or after the keyboard closes. The service must listen for `typeWindowsChanged`: without it Android can keep reporting a closed keyboard as open, and nothing is sent. Some banking and UPI apps refuse to run while any accessibility service is on.

Version 1 grabbed focus with an overlay window whenever the clipboard might have changed. That's what broke replies in the notification shade. The overlay permission is gone.

Clipboard text is never written to logs.

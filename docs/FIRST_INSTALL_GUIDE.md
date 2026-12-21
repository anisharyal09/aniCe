<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Installation and permissions

Install aniCe on an Android 10+ phone and an Apple Silicon Mac running macOS 14.2+. Download `aniCe-android.apk` and `aniCe-mac.zip` from the [official releases](https://github.com/anisharyal09/aniCe/releases).

BLE/LAN feature data stays on the local peer connection and uses authenticated encrypted sessions. Mac-to-Android HID uses system Bluetooth instead. Update checks and downloads contact GitHub; aniCe has no account, relay or telemetry service.

## Android installation

1. Open the APK in your browser or file manager.
2. If Android blocks that source, open its **Settings** link and enable **Allow from this source**.
3. Return to the installer and choose **Install**.

For in-app updates, Android may separately request permission for aniCe to install packages. Enable **Allow from this source** for aniCe only if you want that update flow. Android still presents the installation confirmation.

### Google Play Protect warning

Play Protect may show **Blocked by Play Protect** or **Unrecognized app** for an independently distributed APK. Confirm that you downloaded aniCe from the official release before proceeding.

**Method A — Install anyway**

1. On the Play Protect dialog, tap **More details** or the downward arrow.
2. Tap **Install anyway**.

**Method B — If no Install anyway button is offered**

1. Open the **Google Play Store**.
2. Tap your **profile avatar → Play Protect**.
3. Tap the **Settings gear**.
4. Temporarily turn off **Scan apps with Play Protect**.
5. Return to the downloaded `aniCe-android.apk` and choose **Install**.
6. Return to Play Protect and turn scanning back on after installation.

Turning scanning off reduces protection device-wide while it is disabled. Manufacturer or managed-device policy may still block installation; these steps do not override an administrator's restrictions.

### Restricted settings

Some Android 13+ installers restrict sensitive access for sideloaded apps. If Notification Access or another permission is blocked:

1. Open **Settings → Apps → aniCe**.
2. Open the **⋮** menu and choose **Allow restricted settings**, if available.
3. Authenticate and return to the permission action in aniCe.

Installer policy can also restrict SMS and call-log permissions. Grant only the access needed for features you use. A restricted-settings prompt is not an assessment of the APK's safety.

### Background operation

Enable **Auto connect** in Devices and complete companion setup on API 31+ devices. If the OS limits background operation, review **App info → Battery** and the manufacturer's battery policy. **Unrestricted** can reduce those limits but does not prevent process termination, force-stop, network loss or expired sessions.

Approved transfers use their own connected-device foreground service. See [Bluetooth background connections](BACKGROUND_CONNECTIONS.md) and [LAN connections](LAN_CONNECTIONS.md).

### Permissions

| Access | Purpose |
| --- | --- |
| `INTERNET` | Local TCP connections and GitHub update checks/downloads. Feature traffic stays peer-to-peer. |
| Nearby devices | BLE discovery and connection. API 29–30 uses fine-location permission for scanning, not location tracking. |
| Camera | QR pairing; optional when using the six-digit code. |
| Notifications | Transfer progress, Find Device alerts and update notices. Companion BLE ownership does not require a persistent status notification. |
| Notification Access | Relays selected active phone notifications to the paired Mac. |
| SMS | Reads/receives messages and sends replies for Messages. |
| Phone state / answer calls | Detects live SIM calls and permits Answer/Decline; audio stays on the phone. |
| Call log / contacts | Optional incoming-number and contact-name lookup. The displayed number/name can be shared with the paired Mac; aniCe keeps no call history. |
| Do Not Disturb access | Observes phone DND for the selected Mac Shortcuts. |
| Record audio / Screen capture | Single-use consent for [Screen Mirroring](features/SCREEN_MIRRORING.md) and [Audio Sharing](features/AUDIO_SHARING.md) (Phone Audio). Standalone Phone Audio captures eligible app audio only (never microphone audio, screen pixels, or video). |
| Install packages | Hands verified in-app update downloads to Android's installer. |

Permissions are requested through the relevant feature. Denying an optional permission leaves unrelated features available.

## macOS installation

Install with Homebrew:

```sh
brew install anisharyal09/tap/anice
```

Or extract `aniCe-mac.zip` and move `aniCe.app` to `/Applications`.

### First open

Public releases use self-signed certificates without Apple notarization. If macOS blocks launch:

1. Try opening the app once.
2. Open **System Settings → Privacy & Security** and choose **Open Anyway** for that app.
3. Authenticate and confirm the launch.

On first launch, you can also Control-click → **Open** to approve the app. Do not disable Gatekeeper globally. The Homebrew cask removes quarantine for its installed copy.

### Keychain access

Current Mac builds store this Mac's P-256 device identity signing key in the login Keychain rather than hardware/data-protection Keychain storage. aniCe needs access to that key to sign pairing receipts and authenticate encrypted BLE/LAN sessions. If macOS prompts for Keychain access, confirm the exact app copy and download source before approving:

- **Always Allow** remembers access for that signed app copy so aniCe does not prompt on every launch or connection; an update with a changed signature can prompt again.
- **Allow** grants access for the current session only.
- **Deny** leaves the saved identity intact, but pairing and encrypted connections cannot authenticate until access is allowed.

### Input and system controls

Event Posting is optional and only needed for **Control Mac** and **Lock Mac**. Configure it under **Settings → Permissions** in aniCe and approve the exact app copy under **System Settings → Privacy & Security**:

- **macOS 27.3+:** **System & App Protection Override** — enable **Control Your Entire Mac and All Apps** (restricting access to specific apps blocks system-wide pointer and keyboard control).
- **macOS 27.0–27.2:** **Device Control and Data Access**.
- **Earlier macOS:** **Accessibility**.

aniCe does not require Input Monitoring. If macOS still blocks input after approval, remove the old entry (**Remove Access** on macOS 27.3+), re-add the app shown by **Show this app in Finder**, and restart aniCe.

[Audio Sharing](features/AUDIO_SHARING.md) (Mac → Android) requests **System Audio Recording** access when you choose **Prepare system audio…** (under **System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only** on newer macOS releases). Playback scripting controls can require separate Automation permission from an explicit Mac action. Mac notification visibility follows notification and Focus settings.

## Pair the devices

1. Enable Bluetooth on both devices. Use a shared local network for LAN.
2. For first-time setup, keep both devices unlocked and aniCe open. Allow Android's Nearby Devices request and bring the phone close to the Mac.
3. Compare all six digits shown on both screens and choose **Confirm** on both only if they match. These comparison digits are not entered. The nearby profile remains provisional, with physical acceptance and independent review pending. If the phone reports the Mac isn’t offering comparison, choose **Find nearby** on the Mac and retry, or use **Manual pair**.
4. For older peers or additional devices, use **Manual pair** / **Add device**: show a QR invitation or six-digit PIN on Mac, scan or enter it on Android, then review the peer details and approve on both.
5. After fresh secured Bluetooth readiness, approve Android's optional native auto-connect setup for that verified Mac. Declining preserves pairing and does not grant feature permissions.

Pairing establishes trust. Automatic connection depends on the saved choices and Android companion setup; manual connection remains available. See [Getting started](GETTING_STARTED.md).

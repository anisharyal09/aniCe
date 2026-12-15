<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Install and connect

## Install

Download builds from [GitHub Releases](https://github.com/anisharyal09/aniCe/releases) or install on Mac with Homebrew (`brew install anisharyal09/tap/anice`). See [installation and permissions](FIRST_INSTALL_GUIDE.md) for OS prompts, or [development setup](../CONTRIBUTING.md) to build from source.

- **Mac:** Apple Silicon and macOS 14.2 or newer. Extract `aniCe-mac.zip`, move `aniCe.app` to Applications, and open it. Current builds are self-signed (without Apple notarization), so macOS may ask for approval in **System Settings → Privacy & Security** — do not disable Gatekeeper globally.
- **Android:** Android 10 or newer. Open `aniCe-android.apk` and allow installation from your browser or file manager. Development builds use a different signing key and cannot update in place with a release APK (uninstalling clears local app data and pairings).

## Pair your devices

1. Keep aniCe open and both devices unlocked, with Bluetooth enabled. On Android's first unpaired launch, allow **Nearby Devices** when prompted (if declined, tap **Allow nearby devices** on Home).
2. Bring your phone close to your Mac. When one Mac qualifies nearby, a 6-digit comparison opens automatically (if multiple qualify, pick one with **Compare code**).
3. Verify all **six digits** match on both screens (including leading zeros) and tap **Confirm** on both. On Mac, clicking the floating card opens the window without confirming; **Confirm** approves locally; **Dismiss** rejects and temporarily rate-limits nearby requests.
4. **Reconnect automatically** is enabled by default in Android's comparison sheet — approve Android's native auto-reconnect prompt for that verified Mac once the first secure connection finishes.

- **QR / PIN fallback:** Choose **Manual pair** / **Add device** to show a QR code or 6-digit PIN on Mac, scan/enter it on Android, verify the device name, and approve on both screens.
- **If connection fails right after pairing:** Keep aniCe open on Mac and tap **Connect** — trust is already saved, so you do not need to re-pair.
- **Note:** Nearby discovery does not run while Android is backgrounded/locked or Mac is asleep/Quit. Do not downgrade to an older binary after pairing with nearby comparison (older trust readers do not recognize Method 3).

## Manage connections

Bluetooth and local network (LAN) are independent channels; if one drops, the other stays connected.

- **Manual connect:** Select your paired device in **Devices** and tap **Connect** (for manual LAN, both devices must be on the same local network with Mac's **Allow** window open). LAN uses an authenticated BLE IPv4 hint when available, or bounded mDNS discovery when Bluetooth is off. Capable LAN peers renew encrypted sessions on the existing socket automatically.
- **Pause / Resume:** Pause automatic connections for 1, 3, or 6 hours, a custom duration, or until manually resumed. Timed pauses close active sessions until the resume time.
- **Auto connect:** Enable in **Devices** on either platform. Closing the Mac window keeps the menu-bar companion running (`⌘Q` quits). Android's background LAN timeout defaults to **Never**, though network loss, force-stop, or reboot still end connections. See [Bluetooth lifecycle](BACKGROUND_CONNECTIONS.md) and [LAN policy](LAN_CONNECTIONS.md).
- **Names & reset (`Devices → This device`):** Long-press (or right-click on Mac) a device name to edit it, or set a **Private nickname** per peer (off by default, never sent to the peer). **Reset identity** replaces your local key and requires re-pairing; **Forget device** removes only that peer's local trust. Neither erases saved clipboard history.

## Permissions

Grant permissions as you use each feature (see [feature guides](../README.md#features)):

- **Mac:** Choose **Always Allow** on the login Keychain prompt so aniCe can sign pairing and encrypted sessions. Grant **Event Posting** for Control Mac, **Screen Recording** for Desk Deck full-screen screenshots, and **System Audio Recording** for Audio Sharing (Mac → Android). DND sync uses configured Mac Shortcuts.
- **Android:** Grant **Notification Access** for notification mirroring, **SMS** permissions for Messages, and single-use screen-capture audio consent for Phone Audio (Android → Mac).
- **File receiving:** Enabled automatically for new pairings (executables, installers, scripts, and config files still require manual approval). You can change per-sender receiving preferences and save folders anytime.

## Find help in aniCe

Open the built-in offline **aniCe Guide** via **?** in the toolbar, **Features → More in aniCe · Guide**, **Settings → General → Guide**, or **Help → aniCe Guide** on Mac (`Settings → General → Startup` also has **Open aniCe at login**).

If **Answer** on a Mac call alert doesn't pick up on the phone, answer directly on your phone while it rings (`Request sent to phone` confirms dispatch only). See [notification troubleshooting](features/NOTIFICATION_MIRRORING.md#if-an-alert-or-action-doesnt-work).

### Command Bar & keyboard navigation on Mac

- Press **⌃⌘A** while aniCe is running, or **⌘K** inside aniCe (**Navigate → Command Bar…**). Try `status`, `find`, `open messages`, `mirror`, `scrcpy`, `audio start`, or `msg`. Use **↑**/**↓** to select, **Tab** to complete, **Return** to run, and **Esc** to dismiss. In **Settings → Shortcuts**, click a name for its Guide topic or the key binding to change it.
- Use **Navigate → Back** (**⌘[**) or **Navigate → Forward** (**⌘]**) to move through your navigation history.
- In the main window, **⌘1–⌘5** jump to Overview, Devices, Features, Settings and About. **⌃Tab**/**⌃⇧Tab** cycle sections, **Tab**/**Shift+Tab** move focus between controls, and **Esc** closes an open feature panel. The offline Guide’s **Command Bar & Shortcuts** topic lists all commands.

## Updates

- On Mac, choose **aniCe → Check for Updates…** to run a check and see its result in Settings → Updates.
- **What’s new:** On Mac and Android, open **Settings → Updates → What’s new** when available. The highlights match the installed build and work offline. On Mac, click outside the panel in the aniCe window, click **×**, or press Escape to close it. **View on GitHub**, where available, opens the release in your browser.
- **Review an available update:** Select the update notice to read the upcoming version’s release notes before installing. On Android, when the sheet has no notes, choose **View release on GitHub**.
- **Check for updates:** Look for newer releases under **Settings → Updates**. aniCe also checks GitHub Releases once daily and on launch when due. Turn off automatic checks under **More options**. Android store builds update through their app store.
- **Beta channel:** In-app updates and Homebrew default to stable. To try a beta, enable **Include beta releases** under **Settings → Updates**, then choose **Check for updates**. You can also download the APK and Mac ZIP from a pre-release on [GitHub Releases](https://github.com/anisharyal09/aniCe/releases). Turning off **Include beta releases** does not downgrade your installed version.
- **In-app install:** Android verifies the APK's package, version, and signing key before handing off to the system installer. Mac verifies the archive and signature, then swaps bundles atomically (keeping the previous bundle until the new window opens, rolling back on startup failure). Move `aniCe.app` out of Downloads/translocated paths before updating.
- **Homebrew (Mac):** Quit aniCe before running `brew upgrade --cask anisharyal09/tap/anice`, then reopen it. A previous in-app attempt is superseded if the Mac now runs its target version or newer.

## Report a problem & support

- **Bug report:** Open **About → Report an issue** to pre-fill only your app and OS versions (no logs, files, messages, or identities are attached). Use [security reporting](../SECURITY.md) instead for vulnerabilities.
- **Email:** Choose **Email** next to **GitHub form** to write to [anish.creations.hq@gmail.com](mailto:anish.creations.hq@gmail.com?subject=%5BaniCe%5D%20Feedback%20%26%20Support).
- **Support aniCe:** **About** links to **Support aniCe :)** and **☆ Star aniCe on GitHub** (both completely optional).

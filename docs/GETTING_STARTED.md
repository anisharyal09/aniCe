<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Install and connect

## Install

Download builds from [GitHub Releases](https://github.com/anisharyal09/aniCe/releases). See [installation and permissions](FIRST_INSTALL_GUIDE.md) for OS prompts, or [development setup](../CONTRIBUTING.md) to build from source.

- **Mac:** Apple Silicon and macOS 14.2 or newer (the beta.4 download runs on macOS 14+). Extract `aniCe-mac.zip`, move `aniCe.app` to Applications and open it. The current release pipeline uses a self-signed certificate, without Apple notarization; macOS may require explicit approval in System Settings → Privacy & Security. Do not disable Gatekeeper globally.
- **Android:** Android 10 or newer. Open `aniCe-android.apk` and approve installation from the app used to download it. Development builds use a different signer; Android cannot update them in place with a production APK. Preserve anything needed before deliberately removing a development installation, since uninstalling removes app data and trust.

## Pair your devices

1. Keep aniCe running and both devices unlocked. Before the first pairing, bring your phone close to the Mac and open Android Home. On the first unpaired launch, Android asks for Nearby Devices access automatically. Allow it to start discovery without tapping Find nearby. If declined, Home offers **Allow nearby devices** (or **Open app settings**); aniCe does not keep asking on later launches.
2. When one Mac qualifies nearby, comparison opens automatically. If several Macs qualify, select one with **Compare code**. Compare **all six digits** shown on both screens, including leading zeros. Tap **Confirm** on both only if they match. These digits are compared, not entered.
3. The Mac shows a centered card in aniCe or a floating card when its main window is closed/inactive. Clicking the floating code opens aniCe without confirmation; **Confirm** approves locally and opens aniCe. **Dismiss** rejects the attempt.
4. Identities are verified and trust saved before a fresh secure connection starts. **Reconnect automatically** is on by default in Android's comparison sheet. After the first secure connection, approve Android's native auto-reconnect request for that verified Mac. No separate settings page is required; declining keeps pairing intact. Older peers retain manual setup.

The immediate connection targets the Mac just verified, not a new generic candidate. If Bluetooth fails after confirmation, the saved pairing remains: keep aniCe open on the Mac and use **Connect**, not another pairing/reset.

For older peers or additional devices, choose **Manual pair** / **Add device**. On Mac show a QR code or six-digit PIN; on Android scan or enter it, then check the device name and approve on both screens. An entered PIN is different from the nearby comparison code. Pause nearby setup stops discovery; Find nearby resumes. If the phone reports the Mac isn’t offering comparison, choose **Find nearby** on the Mac and retry, or use **Manual pair**. Mac dismissal temporarily rate-limits fresh nearby requests.

Keep Bluetooth enabled. If an invitation expires or pairing is declined, start a new invitation from the Mac. Approving pairing saves trust locally on each device. Forgetting a device is also local.

Nearby discovery does not run while Android is backgrounded or locked, or while the Mac is locked/asleep or Quit. Names are private until both comparison confirmations. The numeric-comparison profile is provisional; do not downgrade to an older aniCe binary after pairing with it, because older trust readers do not recognize method 3.

After pairing, Home shows the device and current activity. Devices contains Bluetooth/LAN controls and connection diagnostics.

## Manage connections

Bluetooth and LAN are independent channels. A failed secondary transport does not disconnect the other secured channel. Manual LAN works without Bluetooth; automatic LAN setup coordinates through authenticated BLE.

For a manual Bluetooth connection, select the trusted Android on the Mac and choose **Connect**, then choose **Connect** for that Mac on Android. For manual LAN, keep the devices on the same local network, open the Mac's **Allow** window and connect from Android. Connection status becomes ready only after authentication completes.

Manual LAN uses a live authenticated Bluetooth endpoint hint when one is available; otherwise it uses bounded mDNS discovery, including with Bluetooth off. Capable LAN peers renew through fresh EDHOC on the existing socket before the one-hour/record limit. Bluetooth discovery, native background ownership and reconnection remain separate from that renewal.

Use **Pause/Resume** to stop automatic connection work for 1, 3 or 6 hours, a custom interval, or until manually resumed. A timed pause closes current Bluetooth/LAN sessions and saves its resume deadline; it does not keep active work connected. Disconnect local network and Disconnect Bluetooth affect their respective channels. Android's background LAN timeout defaults to Never; this removes the idle timeout, not network loss, process loss or session security limits.

Enable **Auto connect** on Android and **Connect automatically** on the Mac. Nearby, QR/PIN pairing and the Android preference all use one native approval for the verified Mac, after connecting. Android requires Allow for background reconnection; declining leaves the devices paired. Closing the Mac window leaves the companion running; Command-Q quits. Phone force-stop and reboot have no automatic-recovery promise. See [Bluetooth lifecycle](BACKGROUND_CONNECTIONS.md) and [LAN policy](LAN_CONNECTIONS.md).

In **Settings → This device → Edit name**, save a trimmed name of 1–64 Unicode code points. Renaming keeps the same device ID, key and trust. **Forget device** removes local trust; **Reset identity** replaces the local identity and requires pairing again. Neither action clears optional saved clipboard history; delete or clear that history explicitly in Clipboard.

In Devices, long-press a device name (or right-click on Mac) to open its name editor directly. **This device** edits its shared name; a paired device edits only the nickname private to this installation. A normal click/tap still opens details.

Device-name edits sync to capable paired peers over existing secure connections; offline edits arrive on reconnect. They do not wake the peer or force a connection. In **Devices → Trust and saved devices**, expand the peer's details to set a **Private nickname**. **Use nickname** is off by default; enable it to use your local alias on current device surfaces. Turning it off restores the latest synced device name. Nicknames are never sent to the other device. Fingerprint/security details retain the actual name. Forget prunes the local display metadata.

## Permissions

Grant feature permissions when you use the feature. Notification mirroring needs Android Notification Access; SMS needs the phone's SMS permissions; Mac input needs Event Posting access; Desk Deck full-screen screenshots need Mac Screen Recording access; Audio Sharing uses Mac System Audio Recording (Mac → Android) and single-use Android screen-capture consent for audio only (Phone Audio). DND sync needs configured Mac Shortcuts. On Mac, choose **Always Allow** when prompted for login Keychain access so aniCe can use its device identity signing key for pairing and encrypted sessions. Setup and platform limits are described in the [feature guides](../README.md#features).

Automatic receiving is enabled for new pairings (executable, installer, script, and configuration files still require explicit confirmation). Review each sender's file-transfer preference and save location if you want approval before receiving files.

## Find help in aniCe

Open the offline **aniCe Guide** with **?** in the toolbar, **More in aniCe · Guide** in Features, or **Settings → General → Guide**. On Mac, **Help → aniCe Guide** also opens it, and **Settings → General → Startup** offers an opt-in **Open aniCe at login** toggle. The toolbar button opens a relevant topic when one is available.

If a call alert reaches Mac but **Answer** has no effect, use the phone while it is still ringing. **Request sent to phone** confirms dispatch only. See [notification troubleshooting](features/NOTIFICATION_MIRRORING.md#if-an-alert-or-action-doesnt-work) for app selection, SIM permissions, and listener recovery.

## Updates

aniCe checks GitHub Releases on launch when due and refreshes daily at **7:30 PM Nepal time (NPT, UTC+05:45)**. If internet is unavailable, the refresh stays due and runs afterward when connectivity returns, subject to retry backoff and OS background scheduling. The Mac app or menu-bar companion must remain running; missed checks catch up on the next launch. **Settings → Updates → Check for updates** remains available for manual checks.

On either device, expand **Settings → Updates → More options** and turn off **Check for updates automatically** to stop launch-time and background checks. On Android, **More options** sits beside **Check for updates**, and the schedule is labeled **7:30 PM NPT**. The choice is saved separately on phone and Mac. Manual checks and already-started downloads/installations remain available; changing beta inclusion while automatic checks are off waits for a manual check. Turning automatic checks back on resumes the existing daily schedule and overdue catch-up.

Stable public releases are selected by default, including on beta installations. Enable **Include beta releases** and confirm **Enable beta updates** to receive subsequent betas. Beta builds may contain bugs or need recovery; ordinary updates are intended to retain settings and trusted devices. Turning beta updates off does not downgrade an installed beta. Skip version hides that release; closing the review leaves it available and does not cancel a download. Android keeps installation and download-cancellation actions below scrollable, formatted release notes. Background release notices are silent, require existing notification permission and are shown once per newer version; notification taps open review without installing.

Android verifies the downloaded APK's package, version and signing lineage before handing it to the system installer. Installation requires confirmation, and Android may ask you to allow aniCe to install apps. Updates retain app data when Android accepts the signing identity.

Mac verifies the archive and app signature before a detached helper replaces the bundle. The previous bundle is retained until the new build reaches its main window; failed launch triggers a restore attempt. Automatic replacement needs a writable app folder and a volume supporting atomic exchange. Move the app out of its downloaded/translocated location first. If installation is unavailable or fails, open the release on GitHub and install manually.

An update changes the application, not the permissions granted by another computer. Signing changes can require privacy or Keychain approval again. Older experimental universal Mac updaters may require a manual installation of the first arm64-only build.

## Report a problem

Open **About → Report an issue** to open the GitHub bug-report form. aniCe fills in only its app version and your OS version. It does not automatically attach logs, messages, device identities or files. Review the report and redact personal information before submitting; a GitHub account is required. Use [security reporting](../SECURITY.md) for vulnerabilities instead of a public issue.

Choose **Email** beside **GitHub form** to open [anish.creations.hq@gmail.com](mailto:anish.creations.hq@gmail.com?subject=%5BaniCe%5D%20Feedback%20%26%20Support) in your email app with the subject `[aniCe] Feedback & Support`. aniCe adds no body or attachments; you write, review and send it.

## Support aniCe

About shows **Support aniCe :)** above **☆ Star aniCe on GitHub**. The star link opens the repository, where you can choose Star. Both actions are optional, with no automatic starring, tracking or recurring prompts.

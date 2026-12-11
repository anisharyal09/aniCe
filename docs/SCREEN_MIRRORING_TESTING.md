<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Defines user-operated device checks and performance measurements for Screen Mirroring. -->
# Screen Mirroring physical verification

Start the smoke test once matching **aniCe Preview** builds on both devices show **Features → Screen Mirroring**. Use an Android 10+ phone and an Apple Silicon Mac running macOS 14.2+. Test on a shared local network with a secured LAN connection. Pair the previews if needed; their identity, trust and permissions are separate from the regular apps.

Refresh both previews from the same checkout. The [Mac launcher](../apps/macos/README.md#anice-preview) uses your Apple Development signing settings; the [Android launcher](../apps/android/README.md#run-and-check) requires the selected ADB serial. Quit or disconnect other aniCe copies using Bluetooth if you need to pair. With both previews already paired, you can also connect them [manually over LAN](LAN_CONNECTIONS.md#manual-connection).

```sh
./scripts/dev.sh mac --preview
./scripts/dev.sh android --preview --serial DEVICE_SERIAL
```

Unplug USB after installing the phone preview to exercise the real LAN path. Record the source commit, phone model and Android version, Mac model and macOS version, and network setup. For each row record **pass**, **fail**, or **not checked**. For failures, note the last action, the text shown on both devices, and whether recovery required a retry.

## First pass: consent, picture and Stop

- [ ] **Phone start and denial.** Tap **Start mirroring** on Android and cancel the Android system capture prompt. No Mac viewer or ongoing capture notification appears. Try again: Android asks for fresh consent.
- [ ] **Phone start and video.** Approve capture. One Mac viewer opens and shows live video while scrolling an ordinary screen on the phone. The image is upright and colors look natural. Resize the viewer both tall and wide; the whole picture remains visible without stretching. Play a short clip on the phone; its audio stays on the phone.
- [ ] **Rotation and capture scope.** With Android auto-rotate enabled, turn the phone landscape and back while showing a screen that supports both orientations. The viewer follows without a second consent prompt. On Android 14+ devices that offer single-app sharing, repeat with that option; switching to another app must not expose the other app.
- [ ] **Mac invitation.** Keep **Features → Screen Mirroring** open on Android and choose **Request mirroring** on Mac. Android shows the request without launching system consent. Decline it, then request again and accept. The Mac starts only after Android's system prompt is approved. Repeat with **Cancel request** on Mac while the prompt is open; returning its result must not start video.
- [ ] **All stop paths.** On separate runs, stop from the Android feature, Android notification (if notifications are allowed), and Mac viewer close button. The remote side ends too, and Android's capture indicator disappears. Restart after each stop to verify a new prompt and working capture. Also stop via Android's system capture control, if available.

## Lifecycle and coexistence

- [ ] **LAN and version gating.** With Bluetooth secured and LAN disconnected, neither device can start mirroring. If you have an older build on one test device, repeat with secured LAN; the updated device does not start until the peer advertises mirroring.
- [ ] **Background.** Leave aniCe on the phone and scroll another app during full-screen sharing. An active capture and its notification remain available. If Android revokes capture on lock, the Mac viewer closes; unlocking does not restart it.
- [ ] **Protected content.** If you have a test screen that Android blocks from screenshots, open it during mirroring. Its protected content stays hidden in the viewer. Return to ordinary content and check that video resumes.
- [ ] **Disconnect and trust.** Disconnect LAN during video. Both sides end mirroring, even if Bluetooth stays secured. Reconnect LAN: mirroring only starts after a fresh action and Android consent. Repeat with Mac sleep and Quit. If using a disposable preview pairing, also verify trust removal ends capture and requires pairing again.
- [ ] **Retained LAN renewal.** Start with a known fresh secured LAN connection and keep both devices awake through the 55-minute renewal point. The viewer stays open and video resumes without re-pairing or capture consent. Scroll during the transition and note any visible freeze and its duration. A manual disconnect tests recovery from a lost channel separately.
- [ ] **Phone Audio exclusion.** With phone-to-Mac Phone Audio running, try starting mirroring from Android and via a Mac request. Repeat in the opposite order. The attempted second capture is blocked and the first remains usable. Once the first stops, the other can start with fresh consent.
- [ ] **Mac-to-phone Audio Sharing.** Start Audio Sharing and mirroring in either order. Audio continues on the phone while video is visible on Mac. Stop each independently. While both are active, send a file in each direction in separate runs; check verified completion and observe whether stopping one media feature interrupts the other or the transfer.
- [ ] **Presentation.** Verify narrow and wide windows, Light and Dark, and 80% and 120% text sizes. On Android, check that Back and safe insets leave the controls reachable. On Mac, use Tab to reach the feature actions and close the viewer with ⌘W.

## Performance pass after smoke tests pass

- Use the same animated phone content, display refresh rate, network and power state for each run. Record actual encoded resolution, achieved FPS, time to first moving frame, freezes and drops. Use a camera at 120 fps or faster to film both screens for at least 20 visible transitions; report median and p95 glass-to-glass delay from the camera frame counts.
- Compare aniCe with `scrcpy` separately over Wi-Fi and USB. Select the corresponding target from `adb devices` and record the `scrcpy` version and actual encoder settings. For the fallback comparison, use `--max-size 1280 --max-fps 30 --video-bit-rate 3.5M`.
  ```sh
  scrcpy --serial DEVICE_SERIAL --video-codec h264 --no-audio --no-control \
    --video-buffer 0 --max-size 1600 --max-fps 60 --video-bit-rate 6M --print-fps
  ```
- Transfer the same large file in each direction, with and without mirroring. When comparison builds are available, measure the ordinary transfer policy and the `128 KiB / 512 KiB` and `64 KiB / 128 KiB` chunk/credit policies. Record goodput, video delay, freezes and SHA-256 verification. Repeat with Mac-to-phone Audio Sharing active.
- In a sustained run, record battery state, thermal changes, and whether delay or process memory grows. Test rotation, viewer resize, renewed LAN and explicit teardown within the run. Record any unsupported OS/device cases separately.

Wire bounds and session ownership are defined in the [Screen Mirroring contract](../protocol/screen-mirroring/README.md).

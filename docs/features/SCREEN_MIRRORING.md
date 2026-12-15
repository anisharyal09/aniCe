<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Screen Mirroring

View one Android screen in a resizable Mac window. Built-in Screen Mirroring is labeled **Beta** (zero-ADB over authenticated LAN), alongside the **Recommended** [`scrcpy`](ADVANCED_SCRCPY.md) option when **Advanced** is enabled. Built-in mirroring requires Android 10+, an Apple Silicon Mac running macOS 14.2+, and Screen Mirroring support in both aniCe apps.

## Start and stop

1. Pair the devices and connect them over [local network](../LAN_CONNECTIONS.md).
2. Open **Features → Screen Mirroring** on Android. Tap **Start mirroring**, or choose **Request mirroring** on the Mac and accept the request in the Android panel.
3. Approve Android’s screen-capture prompt. When Android offers single-app sharing, you can choose one app instead of the entire screen. The viewer follows changes in capture size and keeps the video’s aspect ratio when you resize the window. Full screen and very narrow captures may still need margins.

Choose **Stop mirroring** on either device, use the live **Stop** row on Mac **Overview** / **Menu Bar** or Android **Home**, use the Android notification or system capture control, use the macOS notification's **Stop mirroring** button (or the **Command Bar** `mirror` / `mirror stop` commands), or close the Mac viewer. Disconnecting LAN, removing trust, or putting the Mac to sleep ends the stream. Starting again requires fresh Android consent. A successful LAN renewal on the same connection resumes the stream without another prompt.

## Access controls & notifications

- **macOS (`Features → Screen Mirroring → Access & notifications`):** Toggle **Allow phone to start mirroring** to permit or block phone-initiated sessions, and toggle **Show mirroring notifications** for quiet active-session notifications with a **Stop mirroring** action.
- **Android (`Features → Screen Mirroring → Access & notifications`):** Toggle **Allow Mac mirroring requests** to permit or block Mac-initiated invitations, and toggle **Mirroring & scrcpy notifications** for high-priority invitation alerts (with **Decline**) and active mirroring notifications.

## Play phone audio on the Mac

On Android, **Include phone audio** defaults on before starting or accepting mirroring. This requests entire-screen sharing and uses Android's microphone permission to capture eligible app playback. It does not capture the microphone, calls, or apps that block playback capture. Mac enables playback automatically when the stream advertises audio (unless another audio session is active); use the speaker button in the Mac viewer to mute or unmute. The phone keeps playing its audio.

## Control the phone from the Mac

Use **Set up control** in the viewer to link the mirrored phone in [Control Android](KEYBOARD_TRACKPAD.md). Share the entire screen for control; single-app capture may omit the Android pointer. Once linked, phone control connects automatically and stays active whenever the viewer window has focus; the Mac pointer hides over the video, bridges the exit-to-entry delta on re-entry, and reappears immediately when you move onto the toolbar or outside the window.

Scroll, swipe left or right with two fingers, click, or type while the viewer has focus—**Back**, **Home**, **Recents**, and the speaker button keep control active. Hardware mouse middle, Back, and Forward buttons also trigger **Home**, **Back**, and **Recents** while controlling. Open the **Control options** (`⋯`) menu in the viewer toolbar for **Type clipboard**, **Pointer speed**, **Reverse vertical pointer**, **Scroll speed**, and **Open Control Android…**. Press **⌘⇧Esc** or choose **Pause** in the toolbar to pause control without closing the viewer. Scrolling, Back, and Home require Bluetooth HID report mode.

## Limits

- Viewer input requires the separate Bluetooth HID link.
- Android’s capture rules apply to protected content. aniCe does not save video or audio.
- Standalone **Phone Audio** cannot run while mirroring. Mac-to-phone **Audio Sharing** can coexist with video-only mirroring.
- For 1:1 absolute touch, smooth trackpad scrolling, USB mirroring, or turning the phone screen off while mirroring, use the opt-in **[Advanced (`scrcpy`)](ADVANCED_SCRCPY.md)** launcher on macOS (accessible directly from **Features → Screen Mirroring** or **Settings → Features → Advanced**).

## Technical details

Android captures to a single `MediaProjection` virtual display and uses a hardware `MediaCodec` encoder. It targets SDR H.264 (with zero B-frames and a 5-second keyframe interval) at up to 1,600 pixels on the long edge, 60 fps, and 6 Mb/s, with a 1,280-pixel, 30 fps, 3.5 Mb/s fallback. These are encoder targets; actual frame rate depends on the device, screen content and network.

The Mac decodes off the main and receive threads with VideoToolbox to native NV12 surfaces and presents zero-copy through Metal. Optional playback capture reuses the Phone Audio capture and `AVAudioEngine` playback pipeline over the same LAN channel with strict audio priority ahead of video. The [wire contract](../../protocol/screen-mirroring/README.md) specifies the media formats, stream and generation binding, and keyframe recovery. See [transfer pacing](../PERFORMANCE.md#adaptive-lan-window) for coexistence with file transfers.

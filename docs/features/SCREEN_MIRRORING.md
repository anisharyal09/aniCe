<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Screen Mirroring

View one Android screen in a resizable Mac window. Requires Android 10+, an Apple Silicon Mac running macOS 14.2+, and Screen Mirroring support in both aniCe apps. The devices connect over authenticated LAN.

## Start and stop

1. Pair the devices and connect them over [local network](../LAN_CONNECTIONS.md).
2. Open **Features → Screen Mirroring** on Android. Tap **Start mirroring**, or choose **Request mirroring** on the Mac and accept the request in the Android panel.
3. Approve Android’s screen-capture prompt. When Android offers single-app sharing, you can choose one app instead of the entire screen. The Mac viewer fits the video to the window and follows changes in capture size.

Choose **Stop mirroring** on either device, use the Android notification or system capture control, or close the Mac viewer. Disconnecting LAN, removing trust, or putting the Mac to sleep ends the stream. Starting again requires fresh Android consent. A successful LAN renewal on the same connection resumes the stream without another prompt.

## Control the phone from the Mac

Use **Set up control** in the viewer to link the mirrored phone in [Control Android](KEYBOARD_TRACKPAD.md). Return to the viewer and choose **Control phone**. Move the Android pointer, then click or drag. Scroll or type while the viewer has focus. **Back**, **Home**, and **Recents** are in the viewer toolbar. This is Bluetooth mouse and keyboard input; clicks do not map directly to touchscreen coordinates.

Press **Esc** or **Stop control** to release input and keep watching. Navigation buttons also release mouse and keyboard capture before acting. If the viewer loses focus or video reconfigures, choose **Control phone** again to resume. Scrolling, Back, and Home require Bluetooth HID report mode.

## Limits

- The stream carries video only. Audio stays on the phone. Viewer input requires the separate Bluetooth HID link.
- Android’s capture rules apply to protected content. aniCe does not save the video.
- **Phone Audio** and **Screen Mirroring** both use Android’s screen-capture service, so they cannot run together. Mac-to-phone **Audio Sharing** can run alongside mirroring.

## Technical details

Android captures to a single `MediaProjection` virtual display and uses a hardware `MediaCodec` encoder. It targets SDR H.264 at up to 1,600 pixels on the long edge, 60 fps, and 6 Mb/s, with a 1,280-pixel, 30 fps, 3.5 Mb/s fallback. These are encoder targets; actual frame rate depends on the device, screen content and network.

The Mac decodes off the main thread with VideoToolbox and presents through Metal. The [wire contract](../../protocol/screen-mirroring/README.md) specifies LAN profile 4, stream and generation binding, bounded video credit, and keyframe recovery. See [transfer pacing](../PERFORMANCE.md#adaptive-lan-window) for coexistence with file transfers.

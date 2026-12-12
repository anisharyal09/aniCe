<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Screen Mirroring

View one Android screen in a resizable Mac window. Requires Android 10+, an Apple Silicon Mac running macOS 14.2+, and Screen Mirroring support in both aniCe apps. The devices connect over authenticated LAN.

## Start and stop

1. Pair the devices and connect them over [local network](../LAN_CONNECTIONS.md).
2. Open **Features → Screen Mirroring** on Android. Tap **Start mirroring**, or choose **Request mirroring** on the Mac and accept the request in the Android panel.
3. Approve Android’s screen-capture prompt. When Android offers single-app sharing, you can choose one app instead of the entire screen. The viewer follows changes in capture size and keeps the video’s aspect ratio when you resize the window. Full screen and very narrow captures may still need margins.

Choose **Stop mirroring** on either device, use the Android notification or system capture control, or close the Mac viewer. Disconnecting LAN, removing trust, or putting the Mac to sleep ends the stream. Starting again requires fresh Android consent. A successful LAN renewal on the same connection resumes the stream without another prompt.

## Play phone audio on the Mac

On Android, select **Include phone audio** before starting or accepting mirroring. This requests entire-screen sharing and uses Android's microphone permission to capture eligible app playback. It does not capture the microphone, calls, or apps that block playback capture. Use the speaker button in the Mac viewer to hear the phone. Playback starts muted on Mac; the phone keeps playing its audio.

The viewer briefly buffers the picture to keep it aligned with audio. Mute Mac playback for the quickest video response.

## Control the phone from the Mac

Use **Set up control** in the viewer to link the mirrored phone in [Control Android](KEYBOARD_TRACKPAD.md). Share the entire screen for control; single-app capture may omit the Android pointer. Click the video or choose **Control phone** to start. The first click only starts control. Aim clicks and drags with the Android pointer in the video. You can adjust its speed in Control Android.

Scroll or type while the viewer has focus. Press **Esc** to get the Mac arrow back; the video keeps playing. Use **Back**, **Home**, or **Recents** in the toolbar. After focus loss or video reconfiguration, click the video again to resume. Scrolling, Back, and Home require Bluetooth HID report mode.

## Limits

- Viewer input requires the separate Bluetooth HID link.
- Android’s capture rules apply to protected content. aniCe does not save video or audio.
- Standalone **Phone Audio** cannot run while mirroring. Mac-to-phone **Audio Sharing** can coexist with video-only mirroring.

## Technical details

Android captures to a single `MediaProjection` virtual display and uses a hardware `MediaCodec` encoder. It targets SDR H.264 at up to 1,600 pixels on the long edge, 60 fps, and 6 Mb/s, with a 1,280-pixel, 30 fps, 3.5 Mb/s fallback. These are encoder targets; actual frame rate depends on the device, screen content and network.

The Mac decodes off the main thread with VideoToolbox and presents through Metal. Optional playback capture timestamps audio on the same Android clock as the video. The [wire contract](../../protocol/screen-mirroring/README.md) specifies the media formats, stream and generation binding, and keyframe recovery. See [transfer pacing](../PERFORMANCE.md#adaptive-lan-window) for coexistence with file transfers.

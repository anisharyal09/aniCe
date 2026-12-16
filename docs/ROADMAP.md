<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Roadmap

## Ongoing

- **Per-feature enable/disable & Features list polish:** Allow disabling or enabling individual features completely—wrapping disabled features into a collapsible **Disabled** section in Features while gating their shortcuts/background work—alongside visual enhancements to the Features list (especially on macOS, plus light polish on Android).
- **Audio Sharing refinements:** Lower-latency Android playback tuning (such as `AudioTrack` low-latency mode where supported) and general stability polish.
- **Android as Mac webcam (paused until notarization):** Worked on and currently paused until Apple Developer signing and notarization are in place (macOS Camera Extensions require Developer ID signing/notarization).
- **Call relay (paused / deferred):** Deeper call integration including call audio forwarding, parked to revisit later.

## Upcoming & Exploring

- **Temporary / Guest peer sessions (highlighted):** Isolated, biometric-gated short-lived connections (over hotspot, mDNS, or manual IP) scoped strictly to file transfer and clipboard sharing—keeping Messages, Notifications, and main device trust completely isolated.
- **Theme & visual polish:** Richer, more expressive theme options alongside the current neutral palette.
- **Hotspot path:** Direct hotspot fallback when no shared local Wi-Fi network is available.
- **Cross-device Voice Recorder:** Record on Mac from Android and vice versa alongside on-device recording controls, with explicit transfer/sync of recordings between devices over the existing File Transfer protocol.
- **Push-to-Talk Intercom (Phone Mic ↔ Mac Speaker):** Use the phone microphone to announce through Mac speakers (and Mac microphone through phone speakers) over the existing secured LAN audio channel; push-to-talk avoids acoustic feedback, while acting as a virtual system microphone for other Mac apps would separately require driver signing/notarization.
- **Auto lock / unlock Mac:** Proximity-based or biometric-gated Mac lock and unlock without storing recoverable plaintext secrets.
- **Unlock phone with Mac Touch ID:** Biometric-gated Android unlock triggered from a trusted Mac over an authenticated proximity session, subject to Android keyguard and OS security constraints.
- **Battery widgets & accessory battery:** Home/companion widgets and battery readouts extending beyond phone and Mac to connected accessories (such as watches and earbuds/AirPods where exposed by the OS).
- **Android pointer refinements:** Tune movement and scrolling across Control Android and Screen Mirroring.
- **USB / Wired transport for core data & Audio Sharing:** Expand wired transport beyond `scrcpy` ADB to low-latency file transfer and Audio Sharing.
- **Full-capacity transfer mode:** An opt-in toggle (on phone, Android's compact share-sheet popup, Mac, and the Mac menu-bar companion) that dedicates maximum bandwidth to file transfers, with an explicit notice that other features may feel sluggish while enabled.
- **WearOS support:** Quick Mac lock/unlock and companion actions directly from a WearOS watch.
- **Linux & Windows support:** Expanding aniCe beyond macOS and Android.

## Contributing

Enhancements, refinements, and streamlining existing features are always top priority. Contributions and ideas are welcome—see [CONTRIBUTING.md](../CONTRIBUTING.md).

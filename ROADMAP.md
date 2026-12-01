<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Roadmap

> [!NOTE]
> This is an evolving list of **ideas and directions** for **aniCe**, not a fixed schedule or settled architecture. Priorities, scope, and implementation approaches may change as things get refined and optimized during actual implementation.

## Ongoing

- **Existing feature refinements:** Ongoing polish, reliability fixes, and streamlining everyday usage across current features.
- **Per-feature enable/disable & Features list polish:** Allow disabling or enabling individual features completely—wrapping disabled features into a collapsible **Disabled** section in Features while gating their shortcuts/background work—alongside visual enhancements to the Features list (especially on macOS, plus light polish on Android).
- **Audio Sharing refinements:** Lower-latency Android playback tuning (such as `AudioTrack` low-latency mode where supported) and general stability polish.
- **Command bar:** Quick keyboard-driven launcher and action bar.
- **Android as Mac webcam (paused until notarization):** Worked on and currently paused until Apple Developer signing and notarization are in place (macOS Camera Extensions require Developer ID signing/notarization).
- **Call relay (paused / deferred):** Deeper call integration including call audio forwarding, parked to revisit later.

## Upcoming & Exploring

- **Temporary / Guest peer sessions (highlighted):** Isolated, biometric-gated short-lived connections (over hotspot, mDNS, or manual IP) scoped strictly to file transfer and clipboard sharing—keeping Messages, Notifications, and main device trust completely isolated.
- **Theme & visual polish:** Richer, more expressive theme options alongside the current neutral palette.
- **Hotspot path:** Direct hotspot fallback when no shared local Wi-Fi network is available.
- **Cross-device Voice Recorder:** Record on Mac from Android and vice versa alongside on-device recording controls, with explicit transfer/sync of recordings between devices over the existing File Transfer protocol.
- **Push-to-Talk Intercom (Phone Mic ↔ Mac Speaker):** Use the phone microphone to announce through Mac speakers (and Mac microphone through phone speakers) over the existing secured LAN audio channel; push-to-talk avoids acoustic feedback, while acting as a virtual system microphone for other Mac apps would separately require driver signing/notarization.
- **Auto lock / unlock Mac:** Proximity-based or biometric-gated Mac lock and unlock without storing recoverable plaintext secrets (secrets will be encrypted but still recoverable on the mac only).
- **Battery widgets & accessory battery:** Home/companion widgets and battery readouts extending beyond phone and Mac to connected accessories (such as watches and earbuds/AirPods where exposed by the OS).
- **Screen Mirroring:** Low-latency screen sharing between Android and Mac.
- **USB / Wired cable & ADB transport:** Wired connection support for stutter-free Screen Mirroring, Audio Sharing, and advanced device controls.
- **Full-capacity transfer mode:** An opt-in toggle (on phone, Android's compact share-sheet popup, Mac, and the Mac menu-bar companion) that dedicates maximum bandwidth to file transfers, with an explicit notice that other features may feel sluggish while enabled.
- **WearOS support:** Quick Mac lock/unlock and companion actions directly from a WearOS watch.
- **Linux & Windows support:** Expanding aniCe beyond macOS and Android.

## Contributing

Enhancements, refinements, and streamlining existing features are always top priority. Contributions and ideas are welcome—see [CONTRIBUTING.md](CONTRIBUTING.md).

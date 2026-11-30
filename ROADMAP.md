<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Roadmap

> [!NOTE]
> This is an evolving outline of ideas and upcoming directions for **aniCe**, not a fixed schedule or settled architecture. Priorities, order, and scope may change.

## Ongoing

- **Existing feature refinements:** Ongoing polish, reliability fixes, and streamlining everyday usage across current features.
- **Audio Sharing refinements:** Lower-latency Android playback tuning (such as `AudioTrack` low-latency mode where supported) and general stability polish.
- **Command bar:** Quick keyboard-driven launcher and action bar.
- **Android as Mac webcam (paused until notarization):** Worked on and currently paused until Apple Developer signing and notarization are in place (macOS Camera Extensions require Developer ID signing/notarization).
- **Call relay (paused / deferred):** Deeper call integration including call audio forwarding, parked to revisit later.

## Upcoming & Exploring

- **Temporary / Guest peer sessions (highlighted):** Isolated, biometric-gated short-lived connections (over hotspot, mDNS, or manual IP) scoped strictly to file transfer and clipboard sharing—keeping Messages, Notifications, and main device trust completely isolated.
- **Hotspot path:** Direct hotspot fallback when no shared local Wi-Fi network is available.
- **Full-capacity transfer mode:** An opt-in toggle (on phone, Android's compact share-sheet popup, Mac, and the Mac menu-bar companion) that dedicates maximum bandwidth to file transfers, with an explicit notice that other features may feel sluggish while enabled.
- **Auto lock / unlock Mac:** Proximity-based or biometric-gated Mac lock and unlock without storing recoverable plaintext secrets.
- **Battery widgets & accessory battery:** Home/companion widgets and battery readouts extending beyond phone and Mac to connected accessories (such as watches and earbuds/AirPods where exposed by the OS).
- **Theme & visual polish:** Richer, more expressive theme options alongside the current neutral palette.
- **Screen Mirroring:** Low-latency screen sharing between Android and Mac.
- **USB / Wired cable & ADB transport:** Wired connection support for stutter-free Screen Mirroring, Audio Sharing, and advanced device controls.
- **WearOS support:** Quick Mac lock/unlock and companion actions directly from a WearOS watch.
- **Linux & Windows support:** Expanding aniCe beyond macOS and Android.

## Contributing

Enhancements, refinements, and streamlining existing features are always top priority. Contributions and ideas are welcome—see [CONTRIBUTING.md](CONTRIBUTING.md).

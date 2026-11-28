<h2 align="center">
  <img src="assets/logo/anice-mark-final.svg" width="168" alt="aniCe silver interlocking ribbon mark"><br>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/anice-wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/anice-wordmark-light.svg">
    <img src="assets/logo/anice-wordmark.svg" height="27" alt="aniCe">
  </picture>
</h2>

<p align="center">
  <strong>Seamless, private continuity between Android and Mac.</strong>
</p>

**aniCe** connects your Android phone and Mac directly over peer-to-peer connections.

Drop files to your screen edge to share them, sync clipboards instantly, reply to phone notifications and SMS from your Mac, control your phone with your Mac keyboard and trackpad (`⌥⌘K`), switch audio output between devices, and control Mac playback or view live system stats from your phone (Desk Deck).

<p align="center">
  <a href="https://github.com/anisharyal09/aniCe/releases/download/v0.9.0-beta.4/aniCe-android.apk">
    <img src="https://img.shields.io/badge/Download-Android_APK-47534D?style=for-the-badge&amp;logo=android&amp;logoColor=FFFDF9&amp;labelColor=282E2A" alt="Download Android APK">
  </a>
  &nbsp;
  <a href="https://github.com/anisharyal09/aniCe/releases/download/v0.9.0-beta.4/aniCe-mac.zip">
    <img src="https://img.shields.io/badge/Download-Mac_ZIP-47534D?style=for-the-badge&amp;logo=apple&amp;logoColor=FFFDF9&amp;labelColor=282E2A" alt="Download Mac ZIP (Apple Silicon)">
  </a>
</p>

<p align="center">
  <sub>Homebrew (macOS):</sub>
  <br> <code>brew install anisharyal09/tap/anice</code>
</p>

<p align="center">
  Latest published: <strong>v0.9.0-beta.4</strong> (Apple Silicon macOS 14.2+ · Android 10+) <br> <a href="docs/FIRST_INSTALL_GUIDE.md">First Installation Guide</a> · <a href="docs/GETTING_STARTED.md">Getting Started</a>
</p>

- **Local connections:** No accounts, relays or analytics. BLE/LAN feature data stays peer-to-peer; updates contact GitHub.
- **Native apps:** Swift/SwiftUI on Mac and Kotlin/Compose on Android.
- **Trusted peers:** Mutual pairing, pinned EDHOC authentication and encrypted BLE/LAN records. Mac-to-Android HID uses system Bluetooth separately.

## Features

#### Use the Mac without opening its main window

- **[Edge Drop](docs/features/FILE_TRANSFER.md#sending):** On by default at the right edge. Drag regular Finder files to the Mac screen edge to send them to the selected compatible phone; change the edge or turn the shelf off in Settings → File transfer.
- **[Quick Paste Tray](docs/features/CLIPBOARD.md#quick-paste-tray-on-macos):** `⌥⌘V` opens searchable local clipboard history with previews, filters and pins. Copy a selection for ordinary paste, even without a connected phone.
- **[Floating Key](docs/features/KEYBOARD_TRACKPAD.md#floating-key):** `⌥⌘K` toggles the floating keyboard button, and `⌃⌘K` starts or stops active typing directly without clicking—with an expandable trackpad control.
- **Menu Bar Companion:** Click the menu bar icon to check phone battery and connection state, control active media playback, track transfer progress, access pinned features directly and quickly send files or clipboard text.

### File sharing and clipboard

- **[File transfer](docs/features/FILE_TRANSFER.md):**
   - **Send:** Drag files to Edge Drop or the app window, or use Android **Share → Send to Mac**.
  - **Receiving:** Choose a local save folder and enable automatic receiving per trusted sender. Incoming files are verified and saved without overwriting existing files.
   - **Recovery:** Interrupted transfers retain verified progress for 15 minutes. LAN can resume automatically; Bluetooth continuation after LAN loss requires an explicit action.
- **[Clipboard sync](docs/features/CLIPBOARD.md):** Share text and links manually or enable automatic sharing separately on each device. Keep optional local history and open shared HTTP(S) links directly in the Mac browser. Android clipboard observation requires input focus; images and rich text are unsupported.

### Keyboard, trackpad and workspace controls

- **[Control Mac](docs/features/PHONE_TO_MAC.md):** Use your phone as a keyboard and trackpad to type, move the pointer, click, drag and scroll over an authenticated Bluetooth session. Mac input permission is required.
- **[Control Android](docs/features/KEYBOARD_TRACKPAD.md):** Use your Mac keyboard and trackpad through system Bluetooth HID, including Android Home, Back and Recents controls. Option–Command–K toggles the floating control; native Bluetooth pairing and an explicit device link are required.
- **[Mac Desk Deck](docs/features/MAC_DESK_DECK.md):** See CPU, memory, thermal pressure and power status on your phone. Request Mac lock, open screenshot controls, toggle DND, adjust volume, switch audio output devices and launch Mac-approved apps. Screenshots stay on the Mac; controls depend on permissions and hardware.

### Playback, messages and notifications

- **[Notification mirroring](docs/features/NOTIFICATION_MIRRORING.md):** Act on selected phone notifications from native Mac alerts: send inline replies, use supported app actions, open the source app on Android and dismiss alerts across both devices. Source icons arrive over LAN; available content and actions depend on Android and the source app.
- **[Incoming calls](docs/features/NOTIFICATION_MIRRORING.md#what-is-mirrored):** Answer or decline supported incoming-call alerts from the Mac, with optional caller names or numbers after permission setup. Call audio stays on the phone.
- **[Messages](docs/features/SMS.md):** Browse and search Android SMS conversations, receive Mac alerts and send replies, with an active SIM choice where available. RCS and MMS sending are unsupported.
- **[Now Playing](docs/features/NOW_PLAYING.md):** Control your Mac’s playback from your phone with live track details, album artwork, automatic or manual player selection, and supported play/pause, skip and seek controls. Adjust supported player and Mac output volume, including with the phone’s volume buttons. Use the full player or Android notification/lock-screen controls when background ownership permits; optionally show playback in the Mac companion. Artwork uses LAN; audio keeps playing on the Mac.
- **[Audio Sharing](docs/features/AUDIO_SHARING.md) (Experimental):** Send Mac audio to Android headphones or the phone speaker, or share eligible phone media to your Mac over an encrypted local connection. Phone-to-Mac sharing leaves phone playback on and excludes calls and the microphone.
- **[Do Not Disturb sync](docs/features/DND_SYNC.md):** Relay phone DND changes to configured Mac Shortcuts.
- **[Find Device](docs/features/FIND_DEVICE.md):** Ring a connected phone from Mac, or notify a connected Mac from Android Desk Deck's Find Mac control, through an existing trusted connection.

## Technical foundation & security

- **Native platform stacks:** Swift 6, SwiftUI & AppKit on macOS; modern Kotlin, Jetpack Compose & Material 3 on Android.
- **Direct peer-to-peer transport:** Bluetooth Low Energy (BLE) and framed local-network TCP streams. Zero cloud relays or external routing; update checks contact GitHub Releases directly, and Mac-to-Android control uses system Bluetooth HID.
- **Cryptographic security:** Mutual P-256 ECDSA authentication, OPAQUE PIN pairing, an EDHOC handshake with ChaCha20-Poly1305, and directional AES-256-GCM record encryption.
- **[LAN continuity](docs/LAN_CONNECTIONS.md):** Authenticated BLE endpoint hints precede bounded mDNS fallback. Capable peers renew through fresh EDHOC on the existing TCP socket while retaining active feature channels and native work ownership.
  - New file actions can request enabled automatic LAN after transport Disconnect. Other features share the same eligibility policy without that exception; connection Pause remains authoritative.
- **Platform key storage:** Cryptographic identities use Android Keystore and the macOS Login Keychain; current Mac builds do not claim Secure Enclave isolation. On Mac, macOS may prompt for Login Keychain access when opening aniCe or connecting—choose **Always Allow** for the verified app copy so it can sign pairing and encrypted sessions without repeated prompts (see [First Installation Guide](docs/FIRST_INSTALL_GUIDE.md#keychain-access)).
- **Zero telemetry:** No analytics, no tracking, and no telemetry uploads.

For full wire specifications, threat models, and architectural boundaries, see [Architecture](ARCHITECTURE.md), [Security Policy](SECURITY.md), and [Protocol Contracts](protocol/README.md).

## FAQ

- **Do I need an account or cloud service?** No. Pairing, file transfers, clipboard sync, Audio Sharing, notifications, and input stay peer-to-peer over Bluetooth and your local network. Only update checks and issue links contact GitHub.
- **Why does macOS ask for Gatekeeper or Login Keychain access?** Current Mac builds are self-signed (not notarized by Apple) and store this Mac's identity signing key in the login Keychain. Installing via Homebrew skips quarantine, and choosing **Always Allow** on the Keychain prompt lets your verified app copy authenticate sessions without repeating prompts.
- **Do Bluetooth and Local Network both need to be connected?** No. Bluetooth and LAN are independent. **Audio Sharing** and **Now Playing artwork** (plus notification icons) require LAN, while **Control Mac** uses authenticated BLE and **Control Android** uses system Bluetooth HID. Most other features—including Clipboard, Messages, Notifications, Now Playing controls, Desk Deck, Find Device, and DND sync—use LAN when connected and fall back to BLE so basic continuity keeps working without LAN (file transfers also work over BLE for slower/lighter batches, though BLE can feel sluggish under heavy load).

## Build and contribute

Install the prerequisites in [Mac setup](apps/macos/README.md), [Android setup](apps/android/README.md) and [Rust setup](core/rust/pairing/README.md), then build from the repository root:

```sh
./scripts/dev.sh mac
./scripts/dev.sh android
./scripts/dev.sh android --serial DEVICE_SERIAL
```

See [contributing](CONTRIBUTING.md) for development checks and contribution guidance.

## Documentation and repository structure

See [Documentation](DOCS.md) for setup, feature guides, contracts and development instructions.

```text
apps/android/       Native Android app and tests
apps/macos/         Native Mac app, Xcode project and tests
core/rust/pairing/  Shared OPAQUE pairing bridge
protocol/           Wire contracts, schemas and test vectors
scripts/            Build, release and verification tools
docs/               Feature guides, design, decisions and architecture
```

- [Architecture](ARCHITECTURE.md) · [Decisions](docs/decisions/README.md) · [Protocol contracts](protocol/README.md)
- [Design](docs/design/DESIGN.md) · [Performance](docs/PERFORMANCE.md)
- [Background Bluetooth](docs/BACKGROUND_CONNECTIONS.md) · [LAN ownership](docs/LAN_CONNECTIONS.md)
- [Changelog](CHANGELOG.md) · [Android changes](apps/android/CHANGELOG.md) · [Mac changes](apps/macos/CHANGELOG.md) · [Protocol changes](protocol/CHANGELOG.md)
- [Third-party notices](apps/macos/aniCe/Features/NowPlaying/Adapter/THIRD_PARTY_NOTICES.md)

## Support and feedback

If you run into any issues, have feedback, or want to reach out directly:
- Open an issue on [GitHub Issues](https://github.com/anisharyal09/aniCe/issues)
- Or reach out via email: [anish.creations.hq@gmail.com](mailto:anish.creations.hq@gmail.com?subject=%5BaniCe%5D%20Feedback%20%26%20Support)

Licensed under [GPL-3.0-or-later](LICENSE).

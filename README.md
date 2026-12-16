<h2 align="center">
  <img src="assets/logo/anice-mark-final.svg" width="168" alt="aniCe silver interlocking ribbon mark"><br>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/anice-wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/anice-wordmark-light.svg">
    <img src="assets/logo/anice-wordmark.svg" height="27" alt="aniCe">
  </picture>
</h2>

<p align="center">
  <strong>Connect your Android phone and Mac seamlessly, over Bluetooth and local Wi-Fi.</strong>
</p>

<p align="center">
  <strong>aniCe</strong> brings fast, native, peer-to-peer continuity with zero cloud relays, zero accounts, and zero telemetry—with <strong>Screen Mirroring</strong> (LAN &amp; <code>scrcpy</code>), two-way <strong>Audio Sharing</strong>, <strong>Now Playing</strong>, <strong>notifications, calls, and SMS</strong>, <strong>file transfer</strong> with <strong>Edge Drop</strong>, <strong>clipboard sync</strong> with <strong>Quick Paste Tray</strong>, two-way <strong>keyboard and trackpad</strong> control, <strong>Mac Desk Deck</strong>, <strong>macOS Command Bar</strong>, <strong>DND sync</strong>, and <strong>Find Device</strong>.
</p>

<p align="center">
  <a href="https://github.com/anisharyal09/aniCe/releases/latest/download/aniCe-android.apk">
    <img src="https://img.shields.io/badge/Download-Android_APK-47534D?style=for-the-badge&amp;logo=android&amp;logoColor=FFFDF9&amp;labelColor=282E2A" alt="Download Android APK">
  </a>
  &nbsp;
  <a href="https://github.com/anisharyal09/aniCe/releases/latest/download/aniCe-mac.zip">
    <img src="https://img.shields.io/badge/Download-Mac_ZIP-47534D?style=for-the-badge&amp;logo=apple&amp;logoColor=FFFDF9&amp;labelColor=282E2A" alt="Download Mac ZIP (Apple Silicon)">
  </a>
</p>

<p align="center">
  <sub>Homebrew (macOS, stable):</sub>
  <br> <code>brew install anisharyal09/tap/anice</code>
</p>

<p align="center">
  <sub>Source <strong>v1.2.0-beta.1</strong> · <a href="https://github.com/anisharyal09/aniCe/releases">Releases</a></sub>
  <br><a href="docs/FIRST_INSTALL_GUIDE.md">Installation Guide</a> · <a href="docs/GETTING_STARTED.md">Getting Started</a>
  <br><sub>macOS 14.2+ (Apple silicon) · Android 10+</sub>
</p>

<p align="center">
  <img src="https://komarev.com/ghpvc/?username=anisharyal09&amp;repo=aniCe&amp;label=Visitors&amp;color=47534D&amp;style=flat" alt="Visitors">
  <a href="https://github.com/anisharyal09/aniCe/releases"><img src="https://img.shields.io/github/downloads/anisharyal09/aniCe/total?style=flat&amp;labelColor=282E2A&amp;color=47534D" alt="Downloads"></a>
  <a href="https://github.com/anisharyal09/aniCe/stargazers"><img src="https://img.shields.io/github/stars/anisharyal09/aniCe?style=flat&amp;labelColor=282E2A&amp;color=47534D" alt="GitHub stars"></a>
  <a href="https://github.com/anisharyal09/aniCe/commits/main"><img src="https://img.shields.io/github/last-commit/anisharyal09/aniCe?style=flat&amp;labelColor=282E2A&amp;color=47534D" alt="Last commit"></a>
</p>

- **Local connections:** No accounts, relays or analytics. BLE/LAN feature data stays peer-to-peer; updates contact GitHub.
- **Native apps:** Swift/SwiftUI on Mac and Kotlin/Compose on Android.
- **Trusted peers:** Mutual pairing, pinned EDHOC authentication and encrypted BLE/LAN records. Mac-to-Android HID uses system Bluetooth separately.

## Features

#### Quick access without opening the main app

- **[Mac Edge Drop](docs/features/FILE_TRANSFER.md#sending):** On by default at the right edge—drag Finder files to the screen edge to send them straight to your phone.
- **[Mac Quick Paste Tray](docs/features/CLIPBOARD.md#quick-paste-tray-on-macos):** `⌥⌘V` opens searchable local clipboard history with previews, filters, and pins—even offline.
- **[Android Share Sheet & Quick Settings Tile](docs/features/CLIPBOARD.md):** Send files or links straight from Android's Share menu (**Share → Send to Mac** or **Open in Mac**), or pin the **Send to Mac** Quick Settings tile to push clipboard text from any app.
- **[Android Notification & Lock-Screen Controls](docs/features/NOW_PLAYING.md):** Control Mac playback, adjust volume, monitor or stop active file transfers and Audio Sharing, and decline or stop Screen Mirroring and `scrcpy` sessions right from Android notifications.
- **Mac Menu Bar Companion:** Check phone battery and connection state, control active media playback, track file transfers, stop active Audio Sharing, Screen Mirroring, or `scrcpy`, access pinned features, and quickly send files or clipboard text.
- **[Mac Floating Key](docs/features/KEYBOARD_TRACKPAD.md#floating-key):** Use your Mac keyboard and trackpad as input for your Android phone—`⌥⌘K` toggles the floating button and `⌃⌘K` starts/stops typing directly, with an expandable trackpad control.
- **[Mac Command Bar](docs/GETTING_STARTED.md#command-bar--keyboard-navigation-on-mac):** A floating keyboard launcher for checking connections, starting screen mirroring or audio sharing, ringing your phone, and jumping straight to aniCe features. Press `⌃⌘A` from any Mac app while aniCe is running, or `⌘K` inside aniCe. Try `status`, `mirror`, `scrcpy`, `audio start`, `find`, or `open messages`.

<details>
<summary>All built-in Command Bar commands</summary>

| Category | Commands & Aliases |
| --- | --- |
| **Status & Discovery** | `status` (`s`, `st`), `peers` (`ls`), `bluetooth` (`permissions`, shown when Bluetooth setup is needed) |
| **Device Actions** | `find [peer]` (`ring`, `ping`), `clip send` (`cs`, `clipboard send`), `clip pause [11m\|21m\|45m\|3h\|9h\|until]` (`cp`), `clip resume`, `media` (`play`, `pp`), `msg <number> <message>` (`sms send`, `send message`, `text`), `mirror` (`mirror start`, `start mirror`), `mirror stop` (`stop mirror`, `stop mirroring`), `mirror cancel` (`cancel mirror`), `scrcpy` (`scrcpy start`, `start scrcpy`), `scrcpy stop` (`stop scrcpy`), `audio start` (`listen`, `start listening`, `audio listen`), `audio stop` (`stop audio`) |
| **Connections** | `connect [peer]`, `disconnect`, `lan on [peer]` (`lan connect`), `lan off` (`lan disconnect`), `pause [duration\|until]`, `resume`, `pair` (`pairing`) |
| **Transfers** | `review` (`incoming`, `accept`), `transfer decline` (`decline`, `reject`) when an incoming offer is pending |
| **Tools & Navigation** | `tray` (`clip tray`, `paste tray`), `kbd` (`keyboard`, `floating key`), `open overview` (`overview`, `home`), `open devices` (`devices`), `open features` (`features`), `open messages` (`messages`, `sms`), `open files` (`files`, `transfer`), `open clipboard` (`clipboard`), `open mirroring` (`mirroring`, `screen mirroring`), `open audio` (`audio`, `listen`), `open control` (`control`, `control android`, `trackpad`), `open playback` (`playback`, `now playing`), `open find` (`find device`), `open advanced` (`advanced`, `open scrcpy`, `adb`), `open settings` (`settings`), `open about` (`about`), `guide` (`help`), `minimize` (`hide`, `min`), `support` (`donate`, `heart`) |

</details>

### File sharing and clipboard

- **[File transfer](docs/features/FILE_TRANSFER.md):**
  - **Send:** Drag files to Edge Drop or the app window, or use Android **Share → Send to Mac**.
  - **Receiving:** Choose a local save folder and enable automatic receiving per trusted sender. Batches containing executable, installer, script, or configuration filename extensions still require explicit review before saving. Incoming files are verified and saved without overwriting existing files.
  - **Recovery:** Interrupted transfers retain verified progress for 15 minutes. LAN can resume automatically; Bluetooth continuation after LAN loss requires an explicit action.
- **[Clipboard sync](docs/features/CLIPBOARD.md):** Share text and links manually or enable automatic sharing separately on each device. Keep optional local history and open shared HTTP(S) links directly in the Mac browser. Android clipboard observation requires input focus; images and rich text are unsupported.

### Keyboard, trackpad and workspace controls

- **[Control Mac](docs/features/PHONE_TO_MAC.md):** Use your phone as a keyboard and trackpad to type, move the pointer, click, drag and scroll over an authenticated Bluetooth session. Mac input permission is required.
- **[Control Android](docs/features/KEYBOARD_TRACKPAD.md):** Use your Mac keyboard and trackpad through system Bluetooth HID, including Android Home, Back and Recents controls. Option–Command–K toggles the floating control; native Bluetooth pairing and an explicit device link are required.
- **[Mac Desk Deck](docs/features/MAC_DESK_DECK.md):** See CPU, memory, thermal pressure and power status on your phone. Request Mac lock, capture Mac screenshots (full screen with timer or selected area to Mac default or clipboard), toggle DND, adjust volume, switch audio output devices and launch Mac-approved apps. Screenshots stay on the Mac; controls depend on permissions and hardware.

### Audio & media

- **[Screen Mirroring](docs/features/SCREEN_MIRRORING.md):** View and control your Android screen on Mac in two modes:
  - **[`scrcpy` (Recommended, opt-in via Advanced)](docs/features/ADVANCED_SCRCPY.md):** USB or Wireless ADB mirroring with 1:1 mouse-to-touch, smooth scrolling, audio forwarding, and on-demand verified downloads—start or stop from Mac, Android, or the Command Bar, with active-session notifications.
  - **Built-in (Beta):** Zero-ADB end-to-end encrypted LAN mirroring in a native Mac window with Android capture consent, optional phone audio, and Bluetooth HID viewer control.
- **[Audio Sharing](docs/features/AUDIO_SHARING.md) (Experimental):** Stream audio in either direction over your local network with encrypted LAN sessions:
  - **Mac → Phone:** Listen to Mac system audio through Android headphones or the phone speaker, with **Balanced** and **Lower delay** buffering options.
  - **Phone → Mac:** Share eligible phone media and game audio to your Mac speakers or headphones; phone playback stays on, and calls and the microphone stay excluded.
- **[Now Playing](docs/features/NOW_PLAYING.md):** Control your Mac’s playback from your phone with live track details, album artwork, automatic or manual player selection, and supported play/pause, skip and seek controls. Adjust supported player and Mac output volume, including with the phone’s volume buttons. Use the full player or Android notification/lock-screen controls when background ownership permits; optionally show playback in the Mac companion. Artwork uses LAN; audio keeps playing on the Mac.

### Notifications and messages

- **[Notification mirroring](docs/features/NOTIFICATION_MIRRORING.md):** Act on selected phone notifications from native Mac alerts: send inline replies, use supported app actions, open the source app on Android and dismiss alerts across both devices. Source icons arrive over LAN; available content and actions depend on Android and the source app.
- **[Incoming calls](docs/features/NOTIFICATION_MIRRORING.md#what-is-mirrored):** Answer or decline supported incoming-call alerts from the Mac, with optional caller names or numbers after permission setup. Call audio stays on the phone.
- **[Messages](docs/features/SMS.md):** Browse and search Android SMS conversations, receive Mac alerts and send replies, with an active SIM choice where available. RCS and MMS sending are unsupported.

### Device utilities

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

<details>
<summary><strong>Do I need an account or cloud service?</strong></summary>

No. Pairing, file transfers, clipboard sync, Audio Sharing, notifications, and input stay peer-to-peer over Bluetooth and your local network. Only update checks and issue links contact GitHub.

</details>

<details>
<summary><strong>Why does macOS ask for Gatekeeper or Login Keychain access?</strong></summary>

Current Mac builds are self-signed (not notarized by Apple) and store this Mac's identity signing key in the login Keychain. Installing via Homebrew skips quarantine, and choosing **Always Allow** on the Keychain prompt lets your verified app copy authenticate sessions without repeating prompts.

</details>

<details>
<summary><strong>Do Bluetooth and Local Network both need to be connected?</strong></summary>

No. Bluetooth and LAN are independent. **Audio Sharing** and **Now Playing artwork** (plus notification icons) require LAN, while **Control Mac** uses authenticated BLE and **Control Android** uses system Bluetooth HID. Most other features—including Clipboard, Messages, Notifications, Now Playing controls, Desk Deck, Find Device, and DND sync—use LAN when connected and fall back to BLE so basic continuity keeps working without LAN (file transfers also work over BLE for slower/lighter batches, though BLE can feel sluggish under heavy load).

</details>

<details>
<summary><strong>How do I use the Mac Command Bar without leaving my editor?</strong></summary>

Keep aniCe running and press `⌃⌘A` (customizable in **Settings → Shortcuts**). Press `Esc` or click outside to dismiss the floating bar and return to your editor. See [Command Bar and keyboard navigation](docs/GETTING_STARTED.md#command-bar--keyboard-navigation-on-mac) for shortcuts.

</details>

## Build and contribute

Install the prerequisites in [Mac setup](apps/macos/README.md), [Android setup](apps/android/README.md) and [Rust setup](core/rust/pairing/README.md), then build from the repository root:

```sh
./scripts/dev.sh mac
./scripts/dev.sh android
./scripts/dev.sh android --serial DEVICE_SERIAL
```

Use `./scripts/dev.sh mac --preview` and `./scripts/dev.sh android --preview --serial DEVICE_SERIAL` to run the isolated **aniCe Preview** on both devices.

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

- [Architecture](ARCHITECTURE.md) · [Decisions](docs/decisions/README.md) · [Protocol contracts](protocol/README.md) · [Roadmap](docs/ROADMAP.md)
- [Design](docs/design/DESIGN.md) · [Performance](docs/PERFORMANCE.md)
- [Background Bluetooth](docs/BACKGROUND_CONNECTIONS.md) · [LAN ownership](docs/LAN_CONNECTIONS.md)
- [Changelog](CHANGELOG.md) · [Android changes](apps/android/CHANGELOG.md) · [Mac changes](apps/macos/CHANGELOG.md) · [Protocol changes](protocol/CHANGELOG.md)
- [Third-party notices](docs/THIRD_PARTY_NOTICES.md)

## Support and feedback

If you run into any issues, have feedback, or want to reach out directly:
- Open an issue on [GitHub Issues](https://github.com/anisharyal09/aniCe/issues)
- Or reach out via email: [anish.creations.hq@gmail.com](mailto:anish.creations.hq@gmail.com?subject=%5BaniCe%5D%20Feedback%20%26%20Support)

Licensed under [GPL-3.0-or-later](LICENSE).

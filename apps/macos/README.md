# aniCe for macOS

Swift 6 and SwiftUI provide persistent device identity, a main window and a menu-bar companion. Nearby numeric comparison and QR/PIN pairing use mutual approval and local peer trust. The nearby profile is provisional and requires independent security review. Feature behavior and limits are documented in the linked guides.

## Requirements and user setup

Apple Silicon and macOS 14.2 or newer; Intel is unsupported. Swift 6, SwiftUI/AppKit and a native Rust pairing bridge.

Latest release: **0.9.0-beta.4 · build 90024**. See [installation and updates](../../docs/GETTING_STARTED.md), [feature guides](../../README.md#features) and [architecture](../../ARCHITECTURE.md).

## Using the Mac app

- **Overview** shows the selected device and current activity; **Devices** owns pairing, trusted phones, automatic connection preferences and independent Bluetooth/LAN controls. Features and Favourites provide saved access to the implemented panels; the toolbar `?` action, Features footer (`More in aniCe · Guide`), and **Settings → Guide** open the offline **aniCe Guide** (including pairing methods, device nicknames, Quick Settings tile, shortcuts, and settings paths).
- The **menu-bar companion** shares connection owners with the main window. Closing the window keeps it running; Command-Q quits. It offers Send clipboard, Quick Paste Tray, Send files and Floating Key for the selected compatible phone.
- **Control Android** uses native Classic Bluetooth HID after OS pairing and one explicit link to the trusted phone. Option–Command–K toggles Floating Key; input starts deliberately in its capture area. See [keyboard, pointer and clipboard typing](../../docs/features/KEYBOARD_TRACKPAD.md).
- **Clipboard** offers manual sharing, separate automatic-sharing consent and optional local history. Option–Command–V opens the Quick Paste Tray even without a connected phone. Return copies selected history for normal paste; the tray does not type into another application.
- **Send files** accepts local file drops and the native picker. Edge Drop is on by default at the right edge and can be moved or turned off. Choose a local save folder and configure automatic receiving per trusted sender. [File transfer](../../docs/features/FILE_TRANSFER.md) documents approval, recovery and unsupported inputs.
- **Now Playing → Playback setup** configures supported playback controls for Android. Showing playback in Mac Overview/companion is separately optional and off by default. This controls local Mac players; it does not receive an audio stream from the phone.
- **[Audio Sharing](../../docs/features/AUDIO_SHARING.md)** (Experimental) sends Mac system audio to Android or plays eligible phone audio on the Mac over the local network.
- **Settings → Desk Deck** approves apps separately for each trusted phone. **Settings → Do Not Disturb** selects the phone-sync On/Off Shortcuts and the separate Desk Deck toggle. **Settings → Permissions** contains the Event Posting setup needed for Control Mac and supported lock requests, Screen Recording setup for Desk Deck full-screen screenshots, plus notes on Notifications, automatic pasteboard reading, and Login Keychain prompts.

Notification mirroring presents selected Android alerts as native Mac notifications, including supported inline replies, source-app actions and synchronized dismissal. Incoming-call alerts can offer Answer/Decline and optional caller identity after phone permission setup; call audio stays on Android. Source icons use LAN, and Android/source-app restrictions still apply. See [notification setup and limits](../../docs/features/NOTIFICATION_MIRRORING.md).

Messages, notification mirroring and Find Device use the existing trusted connection. Mac notification visibility still follows system notification and Focus settings. [Feature guides](../../README.md#features) retain their permission, content and platform limits.

## Code structure

```text
aniCe/
  Assets.xcassets/             aniCe development app icon, based on Android launcher artwork
  App/                         Assembly, navigation, window and companion
  Features/                    Identity, discovery, pairing and session presentation
    AudioSharing/              Mac/phone LAN audio capture, playback, packetizer and views
    DeskDeck/                  Session model, wire codec, native system access, Shortcuts and device power
    Clipboard/                 Clipboard model, pasteboard observation, manual/auto text sync
    FindDevice/                Peer ring request actions, sound player and notification setup
    KeyboardTrackpad/          Native input model/views, floating panel and Objective-C HID adapter
    PhoneInput/                Secured BLE receiver, native input adapter and receiver controls
    NowPlaying/                Playback model, native bridge, session link, codecs and views
      Adapter/                 Attributed helper sources, Perl loader and packaging
    Notifications/             Mirrored notification model, source icon attachment, action notifier and wire codec
    Sms/                       SMS relay model, wire codec, notifier and views
    Transfer/                  Transfer model, destination publisher, rolling rate, views and codecs
  Infrastructure/
    Connections/               BLE/LAN owners and feature-neutral DATA dispatch
    Identity/                  Keychain storage and identity lifecycle
    Bluetooth/                 Native peripheral adapter and framing
    LAN/                       Bonjour, TCP, framing and bounded ingress queue
    Pairing/                   Bootstrap, trust and native PAKE interface
    Session/                   EDHOC, encrypted records and readiness
  Update/                      GitHub discovery, archive/signature checks, staging and detached helper
  UI/                          Shared palette and components
  Info.plist                   Native service and permission declarations
  aniCe.entitlements           App Sandbox disabled; hardware/network entitlements
aniCeTests/                    Hosted suites and shared fixtures
  Clipboard/                   Clipboard model, debounce and wire codec test suites
  FindDevice/                  Find device payload and state transition test suites
  KeyboardTrackpad/            Input ownership, focus, gestures and native HID protocol tests
  PhoneInput/                  Phone-to-Mac receiver, event translation and wire codec tests
  NowPlaying/                  Media, packaged-adapter, parsing and scheduling suites
  Notifications/               Notification wire, snapshot, native presentation and action suites
  Sms/                         SMS wire codec, relay model and notifier test suites
  Transfer/                    Transfer model and wire codec test suites
IdentityInterchange/           Native test-only signature endpoint
SessionInterchange/            Native test-only session/TCP endpoints
aniCe.xcodeproj/               Target membership, build inputs and shared scheme
```

The window and companion share identity, connection state and the allowed-device selection. Connect freezes one selected Android credential or accepts any trusted Android, with only one admitted candidate at a time. The authenticated phone name is shown after readiness. The full nearby-discovery label toggles its content. When adding or moving Swift files, update Xcode target membership and any interchange compiler paths. Shared contracts and vectors live in the root [`protocol/`](../../protocol/).

Eligible authenticated BLE peers receive the Mac's numeric IPv4 locator when TCP admission is ready, independently of Bonjour registration. Capable LAN sessions renew through fresh EDHOC on the same socket without replacing active feature channels or transfers; old cryptographic material is never resumed. [LAN behavior](../../docs/LAN_CONNECTIONS.md) defines fallback, ownership and legacy-peer expiry.

All features use the shared LAN admission policy. Only new user file actions can resume transport Disconnect with automatic LAN enabled; other feature demand cannot. Connection Pause, trust and native eligibility remain authoritative. Run only one branch's Transfer Preview at a time: its bundle/data identity is shared across worktrees, not branch-isolated.

## Build and run

From the repository root:

```sh
./scripts/dev.sh mac
```

Requires an Apple Silicon Mac, a native arm64 shell, full Xcode and the [native Rust prerequisites](../../core/rust/pairing/README.md). Install an Apple Development certificate in Xcode, then set your team in ignored `scripts/dev.local.sh`:

```sh
ANICE_DEVELOPMENT_TEAM='YOUR_TEAM_ID'
# Optional: certificate name or SHA-1 when multiple certificates are installed.
# ANICE_CODE_SIGN_IDENTITY='Apple Development: Your Name (CERTIFICATE_ID)'
```

The normal script mode quits aniCe, builds Debug, verifies the signature/team and launches the exact output. If another copy remains open, it stops before building. It never resets permissions. Set `DEVELOPER_DIR` if Xcode is installed elsewhere.

- App: `build/dev-mac/<checkout>-<branch-key>/Build/Products/Debug/aniCe.app` under the checkout root.
- Display name: `aniCe (<branch>)`; the window header stays aniCe.
- Branch slashes are escaped as `_2F`, underscores as `_5F`, and percent signs as `_25` in folder names. This keeps branch copies distinct without percent escapes that break Xcode's SDK stat-cache paths. Detached checkouts use their commit ID.
- Worktrees have separate build folders but share app identity, permissions and device state. Run one copy at a time; Mac hosted tests also use aniCe, so let those finish before running the launcher. Each worktree needs its own local signing file or exported environment settings.
- Closing the window leaves the companion running. Dock reopen restores the main window even when companion or floating panels are open; activation restores it whenever no main window is visible. **Command-Q** quits.

Configure input access in **Settings → Permissions**. If an enabled permission still fails after restarting, use **Show this app in Finder** and re-add that exact copy in System Settings. See [permission recovery](../../docs/features/PHONE_TO_MAC.md#permission-recovery).

For a deliberate development reset of Event Posting consent:

```sh
tccutil reset PostEvent io.github.anisharyal09.anice
```

Use the preview bundle ID for a preview. Resetting removes consent; it does not grant access. See [Apple's reset guide](https://developer.apple.com/documentation/xcode/resetting-access-to-protected-resources-in-macos).

### Isolated UI preview

```sh
./scripts/dev.sh mac --preview
```

This builds **aniCe Preview** with bundle ID `io.github.anisharyal09.anice.preview`, separate preferences, identity keys and runtime files. It leaves installed aniCe copies running and does not load the normal private signing settings. The output is `build/preview-mac/<checkout>-<branch-key>/Build/Products/Debug/aniCePreview.app`.

The preview is ad-hoc signed for UI work and uses the app's native feature/lifecycle code under its isolated identity. Saved preview preferences and granted permissions determine which observers and automatic connections run. It cannot run release-update installation/recovery. Use the certificate-signed transfer preview for physical connection/permission testing and normal signed releases for beta-to-beta update testing.

### Isolated transfer preview

```sh
./scripts/dev.sh mac --transfer-preview
```

This builds **aniCe Transfer Preview** with bundle ID `io.github.anisharyal09.anice.preview.transfer`, separate preferences, identity keys, runtime files and update recovery. It leaves installed aniCe copies and the UI preview untouched. The output is `build/transfer-preview-mac/<checkout>-<branch-key>/Build/Products/Debug/aniCeTransferPreview.app`.

The transfer preview is Apple Development signed and contains the native feature, manual connection and automatic connection controls. Pair it with the isolated Android preview and configure its own permissions/preferences; it does not reuse the normal app's trust or settings. The menu-bar companion and lifecycle code operate within that isolated app, while release-update installation/recovery remains disabled. Its Edge Drop shelf starts disabled on the left edge; enable it and choose a different edge from production before testing.

Opening the project in Xcode and pressing Command-R uses its own DerivedData copy. The shared project defaults to ad-hoc signing; use the script for repeat permission testing.

## Archive and distribution

Product → Archive creates a Release app at `Products/Applications/aniCe.app`. The checked-in configuration is ad-hoc signed; copying this archive does not make it a production release or grant permissions on another Mac.

The GitHub release workflow overrides signing, embeds the update certificate pins and packages the signed helper. It currently uses a self-signed identity, without notarization. Developer ID distribution would require a deliberate signing/pin migration and notarization; see [Apple's distribution workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Checks

From the repository root:

```sh
python3 scripts/verify-suite.py --only macos
python3 scripts/verify-suite.py fast --macos --vector-python .venv/bin/python
python3 scripts/test_dev.py
```

`--only macos` is the CI lane. It requires a full Xcode, rebuilds `build/native/libanice_pairing.a` for Apple Silicon (`arm64`), compiles a native Release build with codesign verification, then runs the hosted suite. The `fast --macos` form also runs the local contract and Rust checks.

The Mac gate includes Keychain tests and rejects zero tests, failures, crashes and undocumented skips. The 40-minute hosted-test command limit covers both the Debug build and the full XCTest suite.

The gate reports real-player checks and the switch accessibility check when the runner cannot execute them. The switch check skips only when the runner cannot inspect even a native SwiftUI switch. `--strict-skips` rejects these omissions.

Timing checks require an awake Mac. Keep the lid open; `caffeinate -i python3 scripts/verify-suite.py --only macos` prevents idle sleep for the run without changing system settings. It does not prevent forced or lid-close sleep.

## Development storage

The storage backend remains the development login Keychain, without hardware isolation. Local app builds default to ad-hoc signing; developers may use a stable Apple Development identity locally when testing macOS permission persistence. Automated tests remain ad-hoc signed. Existing identity loads validate metadata, public key and protection policy without a preliminary signature; creation/reset still sign a challenge before committing, and every requested signature is verified. Older keys with the incorrect export policy require confirmed reset; identity is never silently replaced. Removing the app may leave Keychain items behind.

The separate data-protection/Secure Enclave backend requires certificate signing and authorized entitlements. Official builds, releases and updates support Apple Silicon (`arm64`) only; Intel Macs are not supported. The deployment target is macOS 14.2 for Core Audio process-tap support.

[Design](../../docs/design/DESIGN.md) · [Changelog](CHANGELOG.md)

Signing diagnostics log only operation counts under `identity-signing`; repeated UI prompts still require physical observation.

Licensed under [GPL-3.0-or-later](../../LICENSE).

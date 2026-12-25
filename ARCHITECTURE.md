<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Describes shared identity, trust, sessions and native transport ownership. -->
# Architecture

Pairing and transport owners share identity and trust services. BLE and LAN reuse the same session protocol while retaining independent keys and lifecycle ownership.

---

## Platform-Native Device Identity

- **Android:** P-256 signing keys in `AndroidKeyStore`, with actual hardware/software protection reported and metadata excluded from backup.
- **macOS:** Actor-isolated P-256 lifecycle through Security and Keychain. Current app builds select development Keychain storage. The separate data-protection/Secure Enclave backend requires certificate signing and authorized entitlements.
- **Boundary Format:** Signatures use ASN.1 DER at the native identity boundary. Identity reset retires sessions and automatic connection setup; trust bound to the previous identity no longer authorizes connections, so devices must pair again. It does not erase the other device's stored records.
- **Specifications & Decisions:** Defined in [ADR 0001 (Device Identity)](docs/decisions/0001-provisional-device-identity.md) and enforced by the [Identity Schema](protocol/schemas/identity.schema.json) with test cases in [`identity-vectors.json`](protocol/test-vectors/identity-vectors.json).

---

## Cryptographic Bootstrap & Mutual Trust

- **QR Pairing:** Ephemeral P-256 ECDH with a 256-bit PSK and SHA-256 identity fingerprint commitment. Android scans the Mac's invitation using CameraX/ZXing.
- **Manual 6-Digit PIN Pairing:** Password-Authenticated Key Exchange (PAKE) powered by an isolated, in-memory [OPAQUE bridge](core/rust/pairing/README.md) (`opaque-ke 4.0.1`, Argon2id).
- **Nearby Numeric Comparison:** Anonymous Mac availability and foreground Android RSSI-filtered discovery hand one unambiguous or explicitly selected candidate to the shared pairing owner; dismissed/verification-failed attempts require explicit retry. Pre-authentication transport failure has bounded foreground discovery recovery. [Method 3 SAS](protocol/pairing/SAS.md) commits P-256 ephemerals, random nonces and salted identities before reveal; both screens compare six digits and confirm. Identity disclosure/proofs follow mutual comparison, then existing signed trust receipts activate local trust. The native Mac floating/in-app card shares one attempt. First foreground connection uses fresh EDHOC; Android companion setup is offered afterward. A capability-gated, sixty-second [companion setup window](protocol/bluetooth/COMPANION_SETUP.md) filters native approval to the currently authenticated Mac without reopening its occupied BLE slot or creating trust. Nearby, QR/PIN and explicit Auto connect share this authenticated enrollment path; no broad native device chooser precedes it. The application profile is provisional and not audited.
- **Mutual Approval:** Both devices require explicit on-screen approval before local trust activation. Each device persists its own journal atomically; completion across devices is not a distributed atomic transaction.
- **Specifications & Decisions:** Full protocol flow, wire framing, and state machines are documented in the [Pairing Protocol Contract](protocol/pairing/README.md), recorded in [ADR 0003 (Pairing & Trust)](docs/decisions/0003-provisional-pairing-and-trust.md), and verified by [`pairing-vectors.json`](protocol/test-vectors/pairing-vectors.json).

---

## Authenticated Secure Sessions

- **EDHOC Handshake:** RFC 9528 EDHOC (method 0, cipher suite 5: P-256, SHA-256, ChaCha20-Poly1305) with mandatory message 4 authenticating pinned active trust.
- **Directional Record Channel:** Exporter-derived AES-256-GCM keys, strict ordered 64-bit counters, plaintext bounds of 4,000 bytes for standard records and 262,144 bytes for legacy LAN profile 3 or 524,416 bytes for LAN profile 4, one-hour lifetime, and hard limits of `2^20` records and `2^32` 16-byte AES-GCM blocks per direction. AES-GCM is aniCe's application profile; EDHOC suite 5 uses ChaCha20-Poly1305.
- **Encrypted Readiness:** Strict `ready` / `readyAck` handshake completion before any application payload can be submitted.
- **Specifications & Decisions:** Detailed wire envelopes, CBOR structures, and crypto derivation rules are specified in the [Session Protocol Contract](protocol/session/README.md), recorded in [ADR 0005 (EDHOC Secure Sessions)](docs/decisions/0005-edhoc-secure-sessions.md), and tested against [Session Test Vectors](protocol/test-vectors/session/).

---

## Independent BLE & LAN Transports

- **BLE Transport:** Unauthenticated 20-byte compatibility discovery and bounded GATT v2 session framing. Mac is peripheral; Android is central. Opt-in Android companion ownership supplies background BLE lifetime on supported API 31+ platforms in Debug and Release. Already-secured manual Android BLE retains a fifteen-second monotonic activity handoff grace; return does not reconnect or enable automation. Lock and explicit Disconnect still retire unowned access immediately.
  - Contract: [BLE Discovery Wire Format](protocol/bluetooth/README.md)
  - Lifecycle: [Background BLE Connections](docs/BACKGROUND_CONNECTIONS.md)
  - Decisions: [ADR 0002 (BLE Discovery)](docs/decisions/0002-provisional-ble-discovery.md) · [ADR 0004 (GATT Layout)](docs/decisions/0004-stable-ble-attribute-layout.md)
  - Vectors: [`discovery-vectors.json`](protocol/test-vectors/discovery-vectors.json)
- **LAN Transport:** Authenticated BLE IPv4 locators precede bounded anonymous Bonjour/NSD discovery (`_anice._tcp`); manual LAN remains available without BLE. A five-byte TCP frame header carries bounded envelopes. Android authenticates direct and resolved Wi-Fi candidates against the selected peer; Mac accepts local connections. LAN carries connection checks, subscribed media DATA and preferred file-transfer DATA, with a 4,000-byte standard plaintext bound or a 524,416-byte plaintext bound under negotiated profile 4 (legacy profile 3: 262,144 bytes). BLE retains standard records.
  - Mac frame assembly, submission accounting and watchdogs run in a transport actor; Android socket work runs on IO dispatchers. Frame parsing samples time once per receive buffer, retaining queue/nonce bounds. Secured encrypted-frame assembly allows ten seconds without byte progress, capped at sixty seconds total; pre-readiness assembly remains bounded to ten seconds.
  - Contract: [LAN Binding Contract](protocol/lan/README.md)
  - Lifecycle: [Independent LAN Connections](docs/LAN_CONNECTIONS.md)
  - Decisions: [ADR 0006 (Independent LAN Sessions)](docs/decisions/0006-independent-lan-sessions.md)
  - Vectors: [`lan-vectors.json`](protocol/test-vectors/lan/lan-vectors.json)
- **Concurrent Coexistence:** Simultaneous BLE and LAN sessions to the same pinned peer with independent session keys, nonces, and counters under a shared reservation lock.
- **Ownership:** Android idle LAN follows its configured background timeout after final activity stop or screen lock; bounded pickers, user-approved transfer-service leases and companion remote-playback demand retain active work. Network loss still retires the channel. Mac window and menu companion share its LAN owner; sleep and Quit retire it. Authenticated BLE rendezvous, enabled by default unless explicitly disabled, coordinates bounded LAN admission on BLE connection events, live BLE feature activity and feature demand while Android is foreground and interactive or holds an eligible picker, transfer or companion media lease. Every feature callback is gated by the authenticated channel instance, so a late retirement, capacity event or DATA callback from an old BLE/LAN session cannot affect its replacement.
- **Demand policy:** Features share the same LAN owners, trust and native eligibility gates. New user file actions use rendezvous-v2 state 5 to resume transport-only Disconnect when automatic LAN is enabled; ordinary feature demand and transfer recovery use state 4 without that exception. Neither overrides connection Pause, disabled automation or identity/trust invalidation. See [automatic rendezvous](protocol/lan/AUTOMATIC.md).
- **Temporary Guest LAN Lane (`_anice-guest._tcp`):** Isolated `1 Primary + 1 Guest` LAN-only lane (`GuestLanModel` on macOS, `GuestLanController` on Android) with RAM-only `EphemeralPeerStore`, two-port separation (`0x10` bootstrap withdrawn on commit; `0x04` Profile 4 EDHOC session), symmetric TTL drain (`+5 min` cap / `15 s` stall), same-peer conflict guard, and a separate `FeatureDispatch` allowing only explicit File Transfer (auto-receive and disk recovery disabled) and manual text Clipboard (`allowAutomatic = false`, `allowOpenLink = false`, no pasteboard observer or history persistence). See [Guest LAN Sessions v1](protocol/lan/GUEST_LAN.md) and [ADR 0009](docs/decisions/0009-temporary-guest-sessions.md).

---

## Encrypted Liveness & Session Renewal

- **Encrypted Liveness:** HELLO/ACK negotiation and Android-initiated PING/PONG with monotonic deadlines. BLE uses sixty seconds without activity and a twenty-second reply budget; LAN uses ten seconds for each, alongside bounded native TCP failure detection and generation-scoped checks prompted by peer BLE state.
- **Event-Driven Idle:** Connection maintenance replaced earlier periodic 1-second polling loops with absolute monotonic deadline waits and transport events. Quiet deadline evaluation performs zero storage or Keystore/Keychain reads; full native identity and active-trust validation are enforced on authenticated operations.
- **Automatic BLE Renewal:** Fresh EDHOC at 55 minutes or the `2^20 - 1024` record threshold. The old session retires before reconnection; keys and counters are never resumed.
- **LAN Fast-Path and Renewal:** Authenticated BLE rendezvous v2 supplies a numeric IPv4 locator before Bonjour registration, with bounded mDNS fallback. Mutually capable LAN peers use authenticated directional drain barriers and fresh EDHOC/readiness at the same renewal thresholds without closing TCP or replacing the feature-channel instance. Old cryptographic material is retired, not updated or resumed. Transfer waits account for the bounded maintenance interval; native owner/job work leases survive it. Legacy LAN peers retain hard expiry.
- **Specifications & Decisions:** Keepalive envelopes, event-driven scheduling, and renewal thresholds are specified in the [Session Protocol Contract](protocol/session/README.md) and recorded in [ADR 0005 (EDHOC Secure Sessions)](docs/decisions/0005-edhoc-secure-sessions.md).

---

## Now Playing

One application-scoped MacPlaybackModel owns playback state, selection and observation leases; its MediaProcessBridge owns the packaged native adapter and MediaSessionLink owns subscriptions. Android controls this owner through one existing secured channel, preferring compatible LAN and using BLE otherwise. Background requires existing companion ownership; bounded active-playback demand can retain LAN. Artwork stays on LAN; channel replacement requires fresh state and never replays commands, while successful retained-socket renewal preserves the channel and subscription.

Mac output volume and verified selected-player volume are independently negotiated controls. See [feature behavior](docs/features/NOW_PLAYING.md), [media contracts](protocol/media/README.md) and the [playback decision](docs/decisions/features/now-playing/0009-remote-playback-presentation.md).

App Sandbox is disabled for the entire Mac app. Identity/trust paths, Keychain policy and session cryptography remain unchanged; [ADR 0007](docs/decisions/0007-macos-unsandboxed-playback-prototype.md) records the access and signing consequences.

## Local File Transfer

- **Transfer Pipeline:** Streams sequential multi-file batches (1–128 files) between trusted peers over authenticated LAN or BLE DATA records, using negotiated cumulative credit flow control, recipient offer approval, exclusive partial staging with incremental SHA-256 verification and checked finalization, and full-duplex ACK pipelining. Presented across Features and Home live-activity. See [feature behavior](docs/features/FILE_TRANSFER.md) and [transfer contracts](protocol/transfer/README.md).
- **Subsystem Roles:** Each transfer subsystem decomposes into five focused domain roles: coordinator (`TransferController`/`MacTransferModel`), outgoing streaming (`TransferSender`), incoming assembly (`TransferReceiver`), checkpoint recovery (`TransferRecovery`), and filesystem persistence (`TransferStorage`). Android receive-storage instances share an injected IO dispatcher limited to one blocking operation at a time, with per-file mutex ownership; Mac receive storage remains actor-owned.
- **Receive Approval:** Receivers apply saved per-sender consent to eligible offers. A batch flagged by filename extension requires manual approval; the Mac's notification opens review for flagged offers. Each Mac offer can have only one acceptance or rejection in progress while destination preparation or submission is suspended.
- **Windowing & Recovery:** Capable LAN senders qualify their large window with a small acknowledged probe and constrain delayed paths to at most two 65,536-byte chunks within peer credit, amortizing per-record validation under a 128-KiB fallback backlog cap. Recovery retries after a five-second probe cooldown and drains outstanding data before a fresh probe; source preparation and fully drained idle time do not count as submission-to-ACK delay. Each transfer owner queues authenticated chunks in a bounded FIFO so shared feature delivery does not await decode or storage work.

The current native implementations advertise the following receive limits. These are negotiated maxima; startup probing and delayed-path fallback can use smaller chunks and credit.

| Channel / transfer capability | Maximum chunk | Maximum outstanding data |
| --- | ---: | ---: |
| BLE / capability 1 | 3,072 bytes | Four chunks / 12 KiB (protocol ceiling: 64 chunks) |
| Legacy LAN / capability 2 | 131,072 bytes / 128 KiB | Eight chunks / 1 MiB |
| Legacy LAN profile 3 / capability 3 | 262,016 bytes | Eight chunks / 2,096,128 bytes |
| LAN profile 4 / capability 4 | 524,288 bytes / **512 KiB** | Eight chunks / **4 MiB** |

Profile 4 reserves a 524,416-byte authenticated plaintext budget for each transfer envelope, including metadata. These bounds are defined in the [LAN profile](protocol/lan/TRANSFER_PROFILE.md) and [transfer contract](protocol/transfer/README.md). A 512-KiB chunk is 0.5 MiB.

## Audio Sharing

Android defaults receiving and built-in speaker fallback on for authenticated
Mac peers without saved choices. Speaker fallback adds no transport or wire field: the
native worker pauses/flushes and silently re-verifies output before current audio
resumes; revocation stops listening. Speaker playback is deliberately not private.

Mac process taps capture fixed 48-kHz stereo PCM16 for one authenticated Android peer over an already-secured LAN channel. Android receiving consent binds the full peer credential and current local identity; an eligible native mediaPlayback service owns headphone routing, focus and job-scoped LAN work. Mac suppresses tapped-process output only after phone Ready and keeps reading/discarding during interruptions. Existing channel maintenance preserves stream ownership across retained-socket renewal; actual retirement ends listening without replay.

Audio workers retain bounded plaintext/native queues. Android owns adaptive Balanced and opt-in Lower delay profiles, platform-aware native startup/write limits and local backlog diagnostics; none synchronizes arbitrary Mac video or changes wire PCM. App assembly switches phone media volume to local output and paces future transfer chunks/credit during listening without changing session framing, crypto validation or Connections feature dependencies. See the [Audio Sharing guide](docs/features/AUDIO_SHARING.md) and [Mac-to-Android audio contract](protocol/audio-sharing/README.md).

Android's shared feature dispatcher offers an opt-in synchronous worker-admission hook after record authentication. Audio Sharing uses it for fully validated Mac-to-Android Audio, fenced by the immutable channel and current stream's focus/maintenance gate; other messages and feature presentation remain ordered on Main. A service-owned audio-priority scheduler runs native playback separately from UI and file work. The feature dispatcher adds no audio codec, headphone policy or transport/security stack. Playback health gradually recovers bounded transfer credit inside negotiated limits, with immediate contraction on interruption or stale health.

Transfer also admits authenticated chunk-shaped DATA to its existing bounded FIFO through the worker hook when there is capacity; decoding/storage/ACK progress remains feature-owned. FIFO exhaustion retains the ordinary suspending delivery path, and the same queue precedes resume/drain barriers. No valid file bytes are discarded to schedule listening.

Phone Audio reverses the direction using its own `"aniCe phone audio"` envelope.
Android's locally granted single-use MediaProjection service owns eligible
playback capture and a shared job-scoped LAN lease. The sender holds three
unsent PCM packets when an activity is resumed or six when none is resumed,
plus one in-flight send on a serialized off-main dispatcher. Mac's default-off
receiving consent binds the local identity and full phone credential; its owner fences
native preparation/cleanup, retired stream IDs and output-device loss. Both
directions refuse conflicting starts, including native cleanup, rather than
silently replacing one another. Retained-channel renewal clears obsolete audio;
actual retirement never restarts capture. The phone is not muted and Mac output
is not promised private. The exact preview can emit bounded local timing counters
and the repository can summarize them without audio; these add no envelope field,
and their local clocks and queue states do not attribute a root cause. See
[Phone Audio v1](protocol/audio-sharing/PHONE_AUDIO.md).

## Screen Mirroring

Android uses one locally granted `MediaProjection`, one virtual display, and a hardware H.264 encoder. Mac decodes one ordered stream with VideoToolbox and submits the latest frame to Metal off the input thread. Feature ownership binds the authenticated LAN profile 4 channel, peer credential and stream ID; configuration, frames and feedback also use a codec generation. A retained-socket renewal discards obsolete video and resumes with fresh configuration and an IDR. A retired connection requires a new request and consent.

The Mac viewer automatically arms the existing Control Android HID owner for a linked mirrored peer while the viewer window has focus, hiding the Mac cursor over the video and keeping control active across toolbar navigation and video reconfigurations until paused or focus is lost.

Android's capture service holds eligible LAN work and excludes standalone Phone Audio. If selected on the phone, the service reuses Phone Audio's `AudioPlaybackCapture` capture and bounded send window on the same projection, while the Mac viewer starts muted and plays audio through `MacPhoneAudioOutput` without delaying Metal presentation. Video-only mirroring can coexist with Mac-to-phone Audio Sharing; transfer pacing tracks those owners independently. See the [feature guide](docs/features/SCREEN_MIRRORING.md) and [wire contract](protocol/screen-mirroring/README.md).

### Optional Advanced ADB (`scrcpy`) on macOS

An opt-in macOS **Advanced** workspace (`Infrastructure/ADB/` and `Features/Advanced/`) provides USB and Wireless ADB device management and a graphical `scrcpy` launcher. `scrcpy` and `adb` are never bundled in `aniCe-mac.zip`; the user can download the latest official `Genymobile/scrcpy` macOS release (verified via `SHA256SUMS.txt`) into Application Support or reuse an existing local install. Polling and passive mDNS `_adb-tls-*` discovery stay strictly scoped to open Advanced surfaces, and launched `scrcpy` child processes terminate cleanly on stop, Mac sleep, and app quit. When Advanced is enabled on Mac, paired Android phones can also query on-demand ADB readiness and trigger or stop `scrcpy` over existing authenticated Bluetooth or LAN channels using `"aniCe remote scrcpy"` v1 envelopes without adding any separate networking stack. See [Advanced scrcpy](docs/features/ADVANCED_SCRCPY.md).

## Application DATA and source organization

- **Offline Guide:** Native presentation content in each app (`GuideView` / `GuideScreen`). Its contextual topic, category filters and disclosures do not own feature state, request permissions or start connections. Feature guides under `docs/features/` describe behavior; `protocol/` remains authoritative for communication contracts.
- **Peer Names & Connections:** Device-owned name metadata uses [Device Names v1](protocol/device-names/README.md) over existing secured DATA via one platform-native `PeerNames` owner that persists local publication revisions, peer name floors and credential-scoped private nicknames separately from immutable trust evidence. Ordinary current-peer surfaces resolve the latest device name unless Use nickname is enabled; renaming never starts a connection or changes EDHOC credentials. Application-scoped BLE/LAN owners and nearby presence policy live under Connections, separate from native adapters and Session cryptography. Android companion service keeps its installed identity and setup uses one retained feature model in the normal app shell.
- **Feature Dispatch & Ordering:** App registers media and transfer `FeatureHandler`s before DATA delivery. Android feature mutations run on the main dispatcher while transport framing and cryptography remain off-main. `FeatureDispatch` publishes authenticated channel descriptors (instance ID, transport and peer identity/fingerprint), availability, retirement and capacity events; `SecuredChannel` rejects retired instances and bounds submissions to the authenticated channel profile. Authenticated application delivery remains ordered, and handlers distinguish handled, queued, discarded and unrecognized DATA (retaining connection-check fallback for unrecognized records). Dispatch owns no transfer scheduler or sealed-record queue.
- **Transfer Queuing & Session Admission:** Transfer chunks enter a feature-owned bounded FIFO so unrelated handlers proceed while its worker decodes and writes; a full FIFO suspends delivery without dropping valid chunks, and receiver resume verification shares the FIFO through channel rebinding. Cancellation and retirement invalidate pending work and fence active completions; normal EOF and authenticated close drain accepted work for at most ten seconds, with generation checks rejecting retired callbacks. Session DATA admission bounds unsealed callers, prioritizes standard-sized requests with bounded bulk turns, and removes cancelled waiters before nonce reservation; cancellation remains effective through pre-seal native validation.
- **Source Boundaries & Checks:** Native navigation types, **aniCe Guide**, and Features destination content are separated from app shells. `MacPlaybackModel` is the sole playback authority; its owned process bridge fences native delivery by launch generation, and its session link coalesces logical snapshots before sealing. `python3 scripts/check-structure.py` checks dependency direction, local documentation links and explicit Xcode membership.
- **Transfer Publication & Recovery:** Approved Android reception uses document-tree grants and provider preflight, with `TransferService` presenting foreground-approved jobs through the existing owner (unapproved offers have no transfer background lease). Mac publication uses an exclusive same-filesystem link, reconcilable by file identity and SHA-256; ambiguous provider/copy publication requires confirmation. Feature-owned recovery journals retain prepared jobs and verified prefixes across restarts for 15 minutes. Negotiated LAN renewal preserves the active batch without checkpoint restart, while transport loss retains feature-owned recovery.

## Messages (SMS relay)

Application-scoped SMS owners share authenticated LAN/BLE channels through FeatureDispatch. Android is the source of truth: provider reads, search and sending run off the presentation thread. Thread/history pages and multipart messages are bounded by the SMS contract; each link advertises its own page limits. Replies use the default SMS subscription unless an active SIM is selected explicitly.

The Mac holds conversation content in memory and drops peer data when the last link retires, trust is removed or the app quits. Live/provider fragments share one digest and reassembly path. Provisional outgoing rows retain submit ordering when provider copies arrive; uncertain send outcomes remain visible. Notifications are peer-scoped and do not create a disk history. Search scans bounded pages without a persistent index. See [Messages](docs/features/SMS.md) and the [wire contract](protocol/sms/README.md).

## Notification Mirroring

- **Alert Mirroring:** Android's `NotificationListenerService` sends selected active alerts over authenticated BLE/LAN DATA, with bounded source-app icons carried only over LAN. Package selection is explicit and excludes aniCe and the current default SMS app.
- **Incoming Calls & Caller ID:** A default-on call preference mirrors incoming `CallStyle` and supported system call notifications when their Answer/Decline actions are exposed. For SIM calls whose dialer does not publish a live actionable notification, an opt-in phone-state listener synthesizes an incoming-call alert after the user grants `READ_PHONE_STATE` and `ANSWER_PHONE_CALLS`; revision-bound Mac actions call Telecom only while ringing and leave audio on the phone. A separate protected phone-state broadcast supplies optional caller identity (`READ_CALL_LOG` for the number, `READ_CONTACTS` for local resolution) off the main thread and in memory only.
- **Mac Presentation & Lifecycle:** The Mac owns native notification presentation and revision-bound taps, text replies, action dispatch and user dismissal. Snapshots reconcile active notifications across transport changes; live alerts use active interruption while reconnect snapshots stay passive, subject to macOS notification settings. Alerts are dropped when the final peer link retires; aniCe keeps no notification history or offline queue. See [feature behavior](docs/features/NOTIFICATION_MIRRORING.md) and [Notification Mirroring v1](protocol/notifications/README.md).

## Mac Keyboard & Trackpad

The native Mac Keyboard & Trackpad panel publishes a system Classic Bluetooth HID service for local keyboard and pointer input to a selected aniCe-trusted Android identity, defaulting to the authenticated BLE-connected phone. A local namespaced association links that full peer credential to a system-paired Bluetooth device only after explicit confirmation. Successful authentication of the current Bluetooth connection gates HID writes; macOS manages encryption without independent aniCe verification. This transport is independent of BLE discovery and authenticated BLE/LAN sessions; it adds no aniCe network message or Android service. See [feature behavior](docs/features/KEYBOARD_TRACKPAD.md), the [Classic HID contract](protocol/bluetooth/classic-hid.md), and [ADR 0011](docs/decisions/features/keyboard-trackpad/0011-macos-classic-hid-input.md).

## Phone-to-Mac Input

Android's **Control Mac** feature lives in Features and uses the phone's normal keyboard and an in-app trackpad over authenticated BLE. Text reconciliation (`PhoneInputTextSync`) preserves shared prefixes and suffixes—moving the Mac caret with standard Left/Right HID arrow transitions (`0x50` / `0x4F`) for mid-text edits rather than deleting and retyping trailing text—while **Clear** resets the local phone buffer without erasing text on the Mac. Text commits remain separate from key transitions; pointer and scroll motion is coalesced. Leaving the feature stops input without directly disconnecting BLE.

Mac Event Posting setup and receiver status live under Mac Settings → Permissions. After permission is available, the Mac accepts an explicit Start from the authenticated phone without a Mac-side Features page or receiver toggle. See the [feature guide](docs/features/PHONE_TO_MAC.md) and [input v1 contract](protocol/phone-input/README.md).

## Mac Desk Deck

Android's Mac Desk Deck subscribes to one trusted Mac over an existing authenticated channel while the panel is foreground. V2 adds renewable subscriptions, Mac power state and per-phone approved app shortcuts; v3 refines memory readings, v4 adds a Mac-local DND Shortcut, and v5 adds a revisioned audio-output catalog. Temperature and display brightness are unavailable; microphone mute requires a writable CoreAudio mute property. See the [feature guide](docs/features/MAC_DESK_DECK.md) and [Desk Deck contract](protocol/desk-deck/README.md).

V6 adds direct Mac screenshots and Screen Recording status. One subscription owns interactive selection across the Android trackpad overlay; subscription stop, expiry or channel retirement cancels it. V7 samples report live selection state so the phone closes the overlay and stops its separate BLE input session when the Mac crosshair closes. V1–v6 retain their sample bounds. A separate [Device Power v1 capability](protocol/device-power/README.md) carries peer battery and charging state to Mac device-status surfaces and Android Home and Devices on an already-open channel.

Android presents Find Mac in Desk Deck through the existing application-scoped Find Device owner. It keeps its own advertised capability, peer/channel-bound requests and results, independent of telemetry subscriptions and sample freshness. The Android incoming Find Phone service and receiver remain separate from panel visibility; local notification recovery lives in Settings. This presentation merge adds no wire messages, connection demand, background lease, tracking or wake promise. See [Find Device behavior](docs/features/FIND_DEVICE.md) and its [contract](protocol/find-device/README.md).

## Clipboard

Application-scoped native clipboard owners register with FeatureDispatch and share authenticated LAN/BLE channels. Clipboard v1 bounds text to 64 KiB, applies complete items to native clipboards, and shares in-memory deduplication/revision floors across transports. Automatic consent is credential-scoped and off by default; Android reads require actual input focus, while Mac observation respects native pasteboard access behavior. A separate device-local, default-off history owner persists eligible items with a local 20/50/100-item capacity through bounded atomic file operations off the presentation thread. Its saved collection preference is independent of its retained entries; pausing collection, restarting, identity reset and trust removal preserve history. Android text-selection and text Share-sheet actions pass literal text or URLs directly into manual delivery without clipboard reads. A system-bound Quick Settings tile opens a focused manual-read panel without activating observers. One process-local successful activity retains eligible text for five minutes, independently of saved history, with a bounded preview and full-item local Copy on Android Home and the Mac overview/companion. See [feature behavior](docs/features/CLIPBOARD.md) and the [wire contract](protocol/clipboard/README.md).


## Do Not Disturb sync

Application-scoped DND owners register with FeatureDispatch independently of Desk Deck. Android sends local interruption-filter changes over an existing secured channel; Mac applies them through locally selected On and Off Shortcuts. Mac-to-phone DND sync is not supported. aniCe does not poll or replay disconnected changes. See [feature behavior](docs/features/DND_SYNC.md) and [DND sync v1](protocol/dnd-sync/README.md).

## Release and update boundary

Official GitHub release artifacts are `aniCe-android.apk` and `aniCe-mac.zip` for Apple Silicon. Release tags, Android version codes and Mac build numbers use the same ordering in `scripts/release_version.py` and both native version parsers. Pre-release tags support alpha, beta and rc stages; release metadata must agree with the tag and packaged version. For APK-accepting app stores that disallow self-updates, the Android `storeRelease` build produces `aniCe-android-store.apk` with the same package ID and signing certificate, `IN_APP_UPDATES_ENABLED = false`, and `REQUEST_INSTALL_PACKAGES`, `RECEIVE_BOOT_COMPLETED`, `UpdateInstallReceiver`, `UpdateClockReceiver`, and `UpdateCheckService` stripped from its manifest; CI uploads it as the separate `store-android` workflow artifact outside the GitHub Release draft and in-app updater path.

GitHub update discovery is separate from peer networking. It uses bounded HTTPS metadata/downloads, conditional requests, retry spacing and an Atom fallback on rate limiting. Android extracts bounded text, headings and list markers from the selected Atom entry for update review and caches them with its tag. Stable releases are the default; beta discovery is opt-in even when running a beta. Downloads are restricted to GitHub hosts and expected asset paths. Metadata does not authorize installation: Android checks package/version/signing lineage and uses the system confirmation flow; Mac checks archive paths, bundle identity/version, arm64 code and pinned leaf certificates.

Automatic checks are enabled by default with a saved device-local opt-out under Settings → Updates → More options; disabling cancels automatic metadata work and native scheduling/observation without cancelling manual checks, downloads or installation. Beta preference changes do not fetch metadata while automatic checks are off. Enabled checks use a 19:30 Nepal-time deadline (UTC+05:45), persisted successful-check timestamps and event-driven catch-up. Android uses a persisted, network-constrained native job; Mac uses one deadline timer plus network, wake and activation events while its process runs. Failed and cancelled attempts never advance the successful-check timestamp; failures retain existing backoff. Silent background notifications reuse granted permissions, retain separate stable/prerelease version floors across restarts and preference changes, and open review rather than installation.

Mac installation stages beside the destination and uses a separately signed helper with a nonce-bound record. Atomic bundle exchange retains the previous app until the new main window confirms startup. Failed launch or startup timeout attempts rollback and relaunch only while the install owns both bundles; failed exchange retains staging for recovery. A running build at the recorded destination supersedes an old attempt once it reaches the target version. Current Mac releases use self-signed certificates without Apple notarization. A certificate rotation requires planning for users who skip the intermediate release that introduces the new pin; discovery does not install a chain of intermediate updates.

The release workflow requires a commit on main with successful CI and valid signing configuration before builds. The selected workflow source must match the built commit, and release state is checked before building. Signed Android and Mac artifacts remain available for device testing. Draft preparation requires `RELEASE_DEVICE_VERIFIED_TAG`, `RELEASE_DEVICE_VERIFIED_COMMIT`, `RELEASE_DEVICE_VERIFIED_ANDROID_SHA256` and `RELEASE_DEVICE_VERIFIED_MACOS_SHA256` to match that tag, source and exact artifact bytes. After testing, set those release-environment variables and rerun only the publication job to reuse the artifacts; rebuilding either file invalidates its approval. The publication script also enforces this binding, rechecks source and draft state, and verifies uploaded asset digests before leaving a draft for maintainer review and publication. Repository protections and signing credentials are configured outside source control. See [user installation and recovery](docs/GETTING_STARTED.md).

## Complete Reference Index

### Architecture Decisions (ADRs)

See the [decision index](docs/decisions/README.md) for shared foundations and feature-specific decisions.

### Protocol Contracts & Schemas
- [Protocol Overview & Active Contracts](protocol/README.md)
- [Public Device Identity Schema v1](protocol/schemas/identity.schema.json)
- [BLE Discovery Wire Format](protocol/bluetooth/README.md)
- [Pairing Bootstrap Protocol](protocol/pairing/README.md)
- [Secure Sessions & Record Channel](protocol/session/README.md)
- [LAN TCP Stream & mDNS Binding](protocol/lan/README.md)
- [Now Playing DATA](protocol/media/README.md)
- [Mac Desk Deck](protocol/desk-deck/README.md)
- [Local File Transfer Protocol](protocol/transfer/README.md)
- [Android Notification Mirroring Protocol](protocol/notifications/README.md)

### Implementation guides
- [Background BLE Connections Lifecycle](docs/BACKGROUND_CONNECTIONS.md)
- [Local Network Connections Specification](docs/LAN_CONNECTIONS.md)
- [Local File Transfer Feature Guide](docs/features/FILE_TRANSFER.md)
- [Notification Mirroring Feature Guide](docs/features/NOTIFICATION_MIRRORING.md)
- [Authenticated Record Performance & Cost Model](docs/PERFORMANCE.md)
- [Design Guide & Palette](docs/design/DESIGN.md)

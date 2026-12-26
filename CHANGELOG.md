# Repository changelog

Shared product changes, repository structure, documentation and development conventions are summarized here. Android, macOS and protocol implementation details have dedicated component changelogs under unified project releases:

- [Android](apps/android/CHANGELOG.md)
- [macOS](apps/macos/CHANGELOG.md)
- [Protocol](protocol/CHANGELOG.md)

## [Unreleased]

### Added

- Add LAN-only **Temporary Guest Sessions** (`1 Primary + 1 Guest`) between macOS and Android with RAM-only `EphemeralPeerStore`, two-port `0x10` bootstrap / `0x04` Profile 4 EDHOC separation, selectable TTL (`15 min`, `30 min`, `1 hour`, `Until ended`) with bounded symmetric drain (`+5 min` / `15 s` stall), and explicit **File Transfer** + manual text **Clipboard** sharing without affecting primary device connections.

## [v1.2.0]

Application release v1.2.0, build 1020099.

### Added

- Add native Android-to-Mac Screen Mirroring over authenticated local network with Android capture consent and a dedicated Mac viewer.
- Add optional Bluetooth mouse, keyboard, and Android navigation controls to the Mac viewer.
- Add optional phone playback audio to Screen Mirroring using the Phone Audio capture and output pipeline.
- Add an opt-in macOS **Advanced** workspace for USB and Wireless ADB `scrcpy` mirroring (with on-demand verified downloads outside the app bundle) and remote start/stop control from paired Android phones over Bluetooth or LAN.
- Add Command Bar commands for Screen Mirroring (`mirror`, `mirror stop`, `mirror cancel`), `scrcpy` (`scrcpy`, `scrcpy stop`), Audio Sharing (`audio start`, `audio stop`), SMS (`msg`), and direct feature navigation, plus active-session mirroring/`scrcpy` notifications and live **Stop** rows on Android Home, Mac Overview, and the Mac menu-bar companion.

### Changed

- Use a curvier continuous-squircle macOS Dock and App icon silhouette across Dark and Light appearances.
- Relabel Audio Sharing from **Experimental** to **Beta**, move **Screen Mirroring** up to the second default slot in **Features** (and place **Audio Sharing** before **Find Device** on macOS), and add concise Guide and setup notes for macOS 27.3 Event Posting (**System & App Protection Override**) and Android Developer options (`scrcpy`).
- Streamline navigation across Android and macOS by removing **Favourites**, ordering Android's bottom bar as **Home**, **Features**, **Devices**, **Settings**, moving **Advanced** below **Features** in the macOS sidebar with a compact **Settings → Features** toggle, managing **Quick access** via context menus with tighter row spacing, upgrading Android segmented controls to Material 3 style, softening matte button styling, using Native Glass button styling in the macOS menu-bar companion, and defaulting clipboard history capacity to 20 items on Android and 50 on macOS (preserving existing saved capacities).

### Fixed

- Enforce the AES-256-GCM `2^32` 16-byte directional block limit with profile-scaled renewal across LAN transfer profiles, verify AEAD tags before native trust validation on macOS, require capability negotiation before automatic file reception, and require manual confirmation for leading-dot hidden filenames.

## [v1.1.0]

Application release v1.1.0, build 1010099.

### Added

- Add a keyboard-first macOS **Command Bar** (`⌃⌘A` globally, or `⌘K` and the **Navigate** menu inside aniCe) for quick `status`, `find`, `open messages`, and other actions without stealing focus from other apps, alongside **Navigate → Back / Forward** (`⌘[` / `⌘]`), **aniCe → Check for Updates…**, in-window `⌘1`–`⌘6`, `⌃Tab` / `⌃⇧Tab`, `Tab` / `Shift+Tab` focus navigation, and `Esc` shortcuts.
- Add offline **What’s new** on Android and Mac under **Settings → Updates**.

### Changed

- Rename the Runtime workflow to **Android Emulator Tests** and run the API 29 and 36 suites on demand.

### Fixed

- Restore the Desk Deck audio-output picker across supported Mac and Android versions.
- Show release notes in Android’s update review when GitHub rate-limits the API.

## [v1.0.0]

Application release v1.0.0, build 1000099.

### Added

- Add direct Mac Desk Deck screenshots with **Full screen**, **Selected area**, and local saving to Mac default or Mac clipboard. With v7, the optional phone trackpad closes when the Mac selection ends.
- Add [**Experimental** Audio Sharing](docs/features/AUDIO_SHARING.md) between
  trusted Macs and Android phones over encrypted LAN, one direction at a time,
  with live Home and Mac menu-bar companion status and Stop controls for both directions.
- Add inline automatic and manual LAN setup, clear Start/Stop controls, and a
  sharing notification with a Stop action.
- Play Mac audio through Android headphones or the phone speaker, with local
  volume and Balanced or Lower delay buffering. Share eligible phone playback
  to the Mac with one-time Android capture consent.
- Add opt-in audio diagnostics for capture, sending and playback.

### Changed

- Add a Quick Settings tile setup row in Android Settings → Features → Clipboard (alongside Clipboard → Share → More options), refine offline Guide copy/readability and Mac release-note spacing, and clean up v1.0.0 documentation and the bug-report template.
- Add a signed Android `storeRelease` APK (`aniCe-android-store.apk`) without in-app self-updates as a separate `store-android` release workflow artifact, add event-scoped concurrency cancellation to `security.yml`, and share Gradle and Cargo download caches in `release.yml`.
- Boost BLE connection priority/latency during active traffic, deliver live mirrored alerts before source-icon enrichment, speed up live SMS fallback, batch Android SMS thread lookups, and add session-local seen tracking in Messages across macOS and Android.
- Add a categorized offline Guide with contextual help, wrapping sticky filters and entry points in Features and Settings. Explain connection, permission and device limits for clipboard sharing, input, notifications, Audio Sharing, Mac login Keychain access and Find Device.
- Refine Android **Control Mac** typing and **Mac Desk Deck**, align persistent preference switches, segmented controls and Permissions organization, and extend Mac Native Glass surfaces.
- Bound release-note Markdown parsing and native inline styling across Mac and Android, and prevent stale update reviews from resurrecting or duplicating.
- Refine native notification attribution, quiet updates, and operation-bound actions for mirrored alerts, Messages, and file transfers.
- Require explicit review for incoming file batches with executable, installer, script, or configuration filename extensions (including review-only Mac notifications and full viewable file lists), and enable Mac background transfer notifications by default.
- Raise the macOS deployment target to 14.2 for system audio capture.
- Select native CI, dependency review and CodeQL work by changed inputs while preserving an always-reported merge gate and exact-commit release evidence. Share Cargo downloads across compatible jobs.
- Skip redundant nightly Android emulator runs after successful verification, retain full weekly checks, and run the physical device lab on demand.
- Cache Gradle downloads in the CodeQL Android job through `setup-java`, consistent with CI and Runtime.
- Use one isolated **aniCe Preview** per platform for UI and physical testing. The Mac launcher replaces other running preview copies.
- Add repository status badges and link the roadmap from `README.md` and `DOCS.md`.

### Fixed

- Enable **Automatically receive files** by default for trusted peers on both platforms (with Mac transfer notification sound off by default), default Desk Deck **Open Mac trackpad for selection** on, start Mac Desk Deck **Approved apps** empty, and show a vertical scrollbar in Mac Paste Tray.
- Toggle Mac Auto connect off on manual Disconnect or Cancel and restore it on Connect (matching Android), align Mac/Android `"Connect"` wording, and add Android **Transfer notifications** to Settings → Permissions with balanced button sizing.
- Fix Android Auto connect device lookup on unbonded phones (omitting public-only BLE address scan filtering while keeping exact pinned-address verification), harden Mac companion setup advertising confirmation and cancellation, and refresh Android's Bluetooth GATT cache automatically once on `GATT status 242`.
- Keep Paste Tray search arrow navigation linear across columns, reconcile Android Phone Audio capture consent state if invalidated externally, and preserve Guide topic routing from About.
- Keep file review actionable on both platforms: identify the recipient, reject oversized selections early, and list the extensions that require approval in **Send files** and the Guide.
- Clarify private-nickname editing, phone-speaker playback, and Messages permission guidance in the offline Guide and Messages panel.
- Describe automatic update checks in daily terms in both apps and the setup guide.
- Show inline errors for oversized clipboard pastes and confirm copy and send actions in Clipboard History on both platforms.
- Prevent duplicate approval or rejection of a Mac file offer while preparing its destination.
- Remove completed PAKE server handles immediately after `Op 5` and recover cleanly from `STATES` mutex poisoning in `core/rust/pairing`.
- Use `WIFI_MODE_FULL_LOW_LATENCY` for Audio Sharing Wi-Fi locks on all supported Android versions.
- Keep more phone audio queued during short background stalls and resume Mac
  playback after brief queue drains without another prefill.
- Keep Mac-to-phone startup from waiting on completed or cancelled transfers.
  Pace active transfers based on playback health.
- Keep Guide filter and expansion choices through Android recreation, make Guide bulk actions apply to every topic, and keep obsolete update actions from clearing a newer release notice.
- Explain why mirrored call alerts may appear outside the selected-app list and show actionable feedback when an alert tap expires, fails or goes unconfirmed.
- Include failing Android test names in GitHub annotations and preserve JUnit results when Gradle reports test failures.
- Replace Vision OCR in the macOS Guide test with direct `GuideTopicEntry` content checks and accessibility-node inspection.
- Prevent the Messages UI test from blocking while sending a synthetic click, and report when the hosted macOS runner cannot inspect a native switch.

### Known limits

Phone-to-Mac playback can stutter in the background. Bluetooth headphones can add delay when listening to Mac audio on Android.

## [v0.9.0-beta.4]

Application release v0.9.0-beta.4, build 90024.

### Added

- Add Email beside the About GitHub issue form and center support above a quiet repository-star link. All actions are user-initiated; email includes only the public address and fixed subject.
- Add a saved automatic update-check opt-out under Updates → More options on phone and Mac, keeping manual checks available.
- Add authenticated live/reconnect device-name sync and private credential-scoped nicknames with default-off display override across current device surfaces; preserve pairing evidence and secure sessions during metadata changes.
- Add seamless first-time nearby pairing with matching six-digit comparison, mutual confirmation, a native Mac floating/in-app card and immediate authenticated connection; keep QR/PIN fallback and offer Android background setup afterward.
- Show authenticated peer pause notices before connection teardown without changing the peer's saved automatic policy.
- Add authenticated BLE direct-endpoint LAN discovery and negotiated same-socket EDHOC renewal, preserving active transfers and native work ownership.

### Changed

- Set both apps to `0.9.0-beta.4` / `90024` and test shared version ordering.
  Update public download badges and Homebrew tap.
- Join wrapped documentation prose and list entries without changing contracts; clarify that verification timeouts are upper bounds, not required waits.
- Replace pairing fixture reflection with typed injected presentation and hardware-free handoff regressions; document credential matching and separate visible emulator skips from physical nearby-pairing acceptance.
- Refresh the host CBOR oracle and Kotlin/Compose build plugin for reviewed security fixes; move CodeQL off its discontinued bundled toolchain and extend code-owner review to shared contracts and native authentication foundations.
- Remove superseded Core Graphics feasibility probes, retain the focused IME diagnostic, and document each verification lane and its acceptance limits.
- Unify Android auto-connect entry points around one verified-device native approval; remove intermediate setup screens and unused scaffolding. Use native Mac glass for floating comparison.
- Speed up foreground nearby discovery and add bounded trusted reconnect attempts; retain explicit stop/verification boundaries and wait through Mac pairing handoff.
- Open first-pair comparison directly for one nearby Mac, make native auto-reconnect approval device-specific, and add direct Devices name editors with a smaller native Mac comparison card.
- Request Android discovery permission once on first unpaired launch, retain clear denial recovery on Home, and pin immediate Bluetooth handoff to the just-verified Mac.
- Clarify shared LAN demand gates, file-only Disconnect recovery and preview ownership across architecture and setup documentation.
- Document reusable Home action sizing, single-row transfer navigation and compact grouped Settings spacing.
- Preserve elapsed background LAN idle deadlines through socket replacement and lock/app handoffs; request enabled LAN for new local file actions and clarify Bluetooth fallback.
- Shorten LAN peer-loss detection without changing BLE liveness, and fix queued-envelope and picker/MTU handoffs that can interrupt a healthy Bluetooth transfer.
- Make Cancel invalidate pending Connect-to-Resume work, retain event-scoped recovery and close unfinished admission immediately on Pause.
- Make Resume immediate and group pause durations, indefinite pause and custom duration in the native menus.
- Restore the first-install Play Protect alternatives, including temporary scanning disablement and re-enablement afterward.
- Update LAN discovery/renewal and native background-work guides; separate behavior, contracts and developer instructions and remove public test diaries.
- Streamline README introduction with direct download badges, Homebrew instructions, and consolidated setup guide links.

### Fixed

- Avoid duplicate feature-branch push and PR CI builds while preserving main-push release evidence; isolate manual-run concurrency and document the required GitHub merge-gate setting.
- Preserve actionable Mac Bluetooth-off setup guidance after cleanup and remove an extra Android preparation frame before native auto-connect approval.
- Fence Mac invitation publication and discovery startup after suspended actor reads so Stop, sleep and replacement cannot revive a retired pairing owner.
- Isolate mocked Mac LAN lifecycle verification from host-network events while preserving production path gates and bounded admission deadlines.
- Verify all nineteen fixture configurations, including SAS and LAN profile 4, and independent crypto-oracle regressions; reject optimized-Python bypasses, duplicate/truncated evidence and skip-inflated test floors.
- Correct SAS sample identities to the required algorithm identifier and verify native decoding before checking their commitments and comparison digits.
- Isolate emulator instrumentation and native LAN evidence, preserve failure reporting through cleanup, and strengthen PAKE context, one-shot completion, attempt-limit and ABI-bound regression coverage.
- Retire verification child-process groups on interruption or timeout so failed native runs do not leave orphaned compilers or runner work.
- Stop unowned Android BLE immediately when the final work lease ends after screen-off; preserve the fifteen-second grace only for unlocked handoffs.
- Retire pending Android LAN work synchronously on Disconnect rather than publishing completion before its worker and reservation are released.
- Restore visible phone comparison/search progress and same-attempt Mac Confirm navigation; keep occupied or cooling-down pairing admission out of discovery.

## [v0.9.0-beta.3]

Application release v0.9.0-beta.3, build 90023.

### Added

- Add a user-reviewed GitHub bug-report form with app and OS version fields.
- **Control Android (Keyboard & Trackpad):** Added system-wide global hotkey (`⌥⌘K`) to toggle the floating controller; restored smooth pointer motion during trackpad gesture momentum.
- **In-App Auto-Updates:** Native Swift update engine for macOS (detached helper bundle swap with automatic rollback) and Android (streaming download with pre-install integrity checks and PackageInstaller handover).
- Add daily 19:30 Nepal-time update refresh with overdue catch-up, silent once-per-version release notices and native formatted release-note review.
- **Timed Connection Pauses:** Temporarily silence background auto-reconnects for 1h, 3h, 6h, a custom interval, or until manually resumed, with real-time countdowns on Mac menu bar and Android Home.
- **Live Device Power:** Inline peer battery percentage and charging indicator beside connection status on Mac menu bar companion and Android Home/Devices.
- **Appearance & Typography:** Fine-grained font scaling slider (80%–120%) in settings across both platforms.
- **File Transfer:** Drag-and-drop file shelf on Mac screen edges and modal file picker on the active display space.
- Add an Android telephony-state fallback for live SIM call alerts when the dialer publishes no incoming notification; expose explicit phone-state and call-control permission setup for Mac Answer/Decline.
- Add opt-in incoming Android CallStyle mirroring with stable Answer and Decline actions on Mac.
- Add app search and compact picker switches; use the standard checkbox row for incoming-call mirroring.
- Add phone-side selection of the Mac's default audio output in Desk Deck.
- Add selected-app Android notification mirroring to Mac over authenticated DATA, including native source actions, replies, synchronized dismissal and separately opted-in incoming call controls.
- Add a responsive Android Mac Desk Deck with live CPU, memory, thermal-pressure and reciprocal battery status, per-action feedback, Mac-approved app shortcuts, output volume and a charging-only keep-awake option.
- Add Mac Settings approval for per-phone app shortcuts; keep launch authorization on Mac and transmit only catalog IDs and revisions.
- Add authenticated phone power status to the Mac overview and menu-bar companion without creating a connection lease.
- Add `scripts/dev.sh` for branch-labelled, per-checkout signed Mac builds that stop the running copy before rebuilding and Android build/install/launch with automatic ADB discovery and explicit selection when multiple devices are connected.
- Add bidirectional Mac–Android file sharing with Mac drop targets, an Edge Drop shelf that is on by default and Android Share-sheet sending.
- Add Android-to-Mac text and trackpad control over authenticated BLE, using the phone's normal keyboard and a Mac receiver gated by Event Posting permission.
- Add macOS Keyboard & Trackpad controls for trusted Android phones, including an optional floating control.
- Add per-peer automatic receiving and saved default/custom destinations on both platforms.
- Confirm verified Edge Drop sends in the shelf, post optional Mac receive-completion notifications, and keep Android receive progress visible in the ongoing notification while the app is open.

### Changed

- Set the Android and macOS development version to `0.9.0-beta.3` (build `90023`) and update current-version documentation.
- Bind release device approval to the tag, source commit and SHA-256 of both signed artifacts; add current 512-KiB LAN benchmark selection.
- Reuse near-black Dock artwork for packaged/default app icons while keeping Mac Dock and Android launcher variants tied to system Light/Dark appearance.
- Refine Mac window and sidebar sizing while preserving native resizing and window restoration.
- Refine native beta opt-in confirmation, Android Updates spacing, About contact/report actions and Mac Settings readability; highlight window-free sharing and clarify Bluetooth HID setup.
- Add isolated development previews without replacing production app installations or their storage.
- Restore grouped README features, the native technical foundation and repository overview; clarify Now Playing, actionable notifications and the maintainer-beta-to-public-release sequence while retaining setup, privacy, recovery and platform limits.
- Require successful CI for the exact main commit before release signing, verify both draft assets, and leave final publication to the maintainer. Extend ownership review to release scripts and Android update code.
- Consolidate installation and update guidance, correct architecture/security claims, remove public maintainer/UX audit notes, and organize changelogs under Added, Changed and Fixed while retaining development history.
- **Menu Bar Companion & Quick Paste Tray:** Reorganized into a clean 2x2 grid with instant access to Clipboard Tray (`⌥⌘V`), Control Android, and transport status.
- **Branding & Visuals:** Adaptive light/dark SVG vector wordmarks with warm terracotta accent (`#D26458`) for GitHub.
- **Apple Silicon Standard:** Standardized native `arm64` as the official macOS architecture across the app, update helper, and Rust pairing libraries.
- **Android UI Navigation:** Outlined icons for inactive bottom tabs and filled icons for active tabs; compacted SMS composer and SIM selector rows.
- **CI & Security Governance:** Added CodeQL static analysis, fork-safe dependency review, workflow policy enforcement, and physical device lab verification guardrails.
- Show Bluetooth and LAN check feedback beside their received counts in Diagnostics.
- Open Home device selection in Devices with details collapsed and remove duplicate feature navigation links.
- Clarify QR and six-digit code selection during pairing on both platforms.
- Clarify first-launch device setup and hide file-send shortcuts until a device is trusted.
- Organize shared logo masters, exports and review previews under `assets/logo/`, update documentation references, and tighten README logo/title spacing. Replace the embedded-raster logo wrapper with a transparent, path-only SVG master.
- Document Mac Desk Deck and DND setup in the README feature guides.
- Show caller names or numbers in mirrored SIM call alerts with optional caller-ID permission; keep live Answer/Decline available independently.
- Enable incoming-call mirroring by default while preserving saved choices; Notification Access remains required.
- Match the Notifications card's inner spacing to Connection, keep one **Select apps** row, and hide its compact access action after permission is granted.
- Show Android launcher icons in the notification app picker.
- Include selected Android app icons alongside Mac mirrored alerts and replace the generic Mac bundle placeholder with aniCe's current development icon.
- Keep branch-specific Mac build folders percent-free and export the detected Android SDK path to Gradle.
- Keep DND sync phone-to-Mac only, simplify one-time setup, and label the Desk Deck toggle as Mac-local.
- Keep Desk Deck in the regular Android app shell and simplify trusted-phone app approvals in Mac Settings.
- Distinguish Control Mac from Mac Desk Deck in the Android feature list and label the deck control **DND mode**.
- Remove duplicate in-content Back controls while retaining platform navigation.
- Clarify Mac remote-control permission guidance and correct the transfer recovery description.
- Negotiate Desk Deck v4 for the new control while preserving v1–v3 behavior and action masks.
- Extend Desk Deck with backward-compatible v2 memory and power details, subscription renewal, paged approved-app catalogs, clear stale/failure recovery and responsive landscape/portrait layouts; keep the shell available before telemetry.
- Let Android file sends continue when the share panel is hidden and show progress for active sends and receives in notifications.
- Enable Edge Drop by default at the right edge; keep an explicit opt-out saved.
- Clarify Edge Drop placement, enlarge the Mac send target, and simplify transfer settings and result actions.
- Refine macOS Keyboard & Trackpad controls, floating-window behavior and gesture guidance.
- Keep confirmed Mac sends pinned to their trusted recipient and require an explicit Bluetooth choice when LAN setup is unavailable.
- Add LAN revision 3/profile 4 and transfer capability 4 for 512-KiB chunks with an eight-chunk maximum window; retain legacy Android LAN profiles and standard/BLE bounds.
- Redesign Android and macOS with shared neutral light/dark colors, compact controls and consistent navigation across Home, Devices, pairing, Features, Settings, About and feature screens; see the component changelogs for details.
- Expand the [design guide](docs/design/DESIGN.md) with screen layouts, interaction states, accessibility requirements and semantic palette samples.
- Run branch push CI for `seamless-redesign`.

### Fixed

- Preserve transfer publication recovery and correlate resume replies with their issuing channel and job epoch on both platforms.
- Correct device-lab temperature conversion, replace the public hardware serial with a placeholder, and remove unused resources and legacy notification builders.
- Create tagged release drafts through the Releases API, capture their IDs for verification, and fill marker-only drafts with generated notes while preserving maintainer descriptions.
- Disable injected debugger entitlements in signed Mac releases and bound signing cleanup so validation failures exit promptly.
- Check signing configuration, device-verification source and conflicting release state before signed builds; retain final publication checks.
- **Swift 6 Isolation:** Isolated `@MainActor` closure thunk synthesis in session and notification views, resolving compiler crashes under Xcode 26.3 Release optimizations (`-O`).
- Stop excluding clearable incoming-call alerts with explicit Answer/Decline controls.
- Recognize supported ongoing system call notifications, deliver live mirrors as active alerts, and send source-app icons only over LAN.
- Fix an Android Settings crash caused by nesting the notification app picker scroll inside the page scroll.
- Harden notification mirroring against disconnect and cross-transport delivery races, and repair notification Xcode navigation membership.
- Allow authenticated Mac notification actions to launch their source app under current Android background-activity rules.
- Allow each distinct action on a mirrored Mac notification once, instead of disabling every action after the first.
- Correct Desk Deck memory accounting, CPU sampling intervals and screenshot launch; compact the phone layout and add Events-access guidance.
- Fence Desk Deck commands and samples to the active peer, channel, subscription and generation; bound opening and recovery, renew visible v2 leases, retain at most 60 history points and disable controls while readings are stale.
- Keep opted-in Android receives active in the background and allow another send from terminal results.
- Move Mac Event Posting setup and receiver status to Settings → Permissions; accept authenticated phone starts automatically after access is granted.
- List Android Control Mac in Features and Favourites; keep BLE connected when leaving the feature, preserve the session when Live typing changes and open the keyboard only after tapping the text field.
- Clear stale Phone-to-Mac input after remote stops or send failures.
- Ignore stale macOS channel callbacks so an old BLE/LAN session cannot retire a replacement connection or make playback controls unresponsive.
- Remove transfer-chunk preparation from presentation threads, keep Find Device startup from blocking shared DATA delivery, and correct interrupted SMS and session-close handling.
- Keep artwork scoped to the current recording, reduce routine playback feedback flashing and bound notification retirement during transport handoffs; make manual LAN teardown tolerate an already-retired session.
- Retry constrained LAN transfer probes on cadence so a slow 64-KiB fallback cannot keep itself permanently rate-limited.

## [v0.3.0] — development milestone

Application release v0.3.0, build 3.

### Added

- Support matched raw TCP diagnostics with normal Wi-Fi policy or a temporary performance lock, independently of authenticated application transfers.
- Log Mac LAN waiting and failed states separately while preserving existing channel retirement and timeout behavior.
- Isolate authenticated transfer chunks in bounded feature-owned FIFOs while interactive delivery continues. Include active writes in byte/record accounting, fence cancelled generations, drain accepted work on normal close, and report successful receive activity only after handling. Android receiver storage shares one injected single-parallelism IO dispatcher; opt-in timings distinguish ingress admission, consumption and storage work.
- Shared session DATA admission keeps feature requests unsealed while waiting, bounds admission callers and schedules small requests ahead of large chunks with bounded bulk fairness. Cancellation remains effective until nonce ownership; session-owned completion protects sealed records while transfer cleanup cancels queued producers. Opt-in record timings correlate validation, encryption and submission by local generation, direction, profile and sequence.
- Connection diagnostics distinguish incomplete LAN frames by profile, byte counts and read age. Opt-in timings separate socket reads, Mac callback scheduling and Android writer admission, dispatch and blocking writes; Android recovery retains retry history across owner handoffs and validates the live BLE discovery payload before subscription.
- Linux CI for shared protocol and Android host checks, with pinned actions, dependency caches and failure artifacts. Verification writes isolated run reports under `build/reports/verification/` and emits GitHub error annotations; structure and Android native-build checks support Linux hosts.
- Keep implementation summaries focused on behavior and limits.
- SMS relay v3 connects Android Messages with Mac notifications, inline replies, paged conversations, history, phone-side search and per-reply SIM selection over secured LAN/Bluetooth. Content stays in memory on the Mac. Live receipts and sends retain local observation order across provider refreshes; thread scans complete timestamp groups and continue past unreadable rows. Native composers expose SIM choice beside Send, with per-phone Mac notification, sound and preview controls.
- Native Quick Paste Tray on macOS: lightweight floating card carousel invoked via global hotkey (`⌥⌘V`), menu-bar companion button, or in-app button, featuring instant real-time search, category filters (All, Pinned, Mac, Phone), smart card previews (live hex color swatches, URL link summaries, monospace code formatting), Space to expand full text in the tray, contiguous multi-selection via Shift + Click / Shift + Arrow, individual toggle via Command + Click, Backspace/Delete to delete selected items, and Return to copy (joining multi-selections with newlines). History capacity is configurable on both platforms (20 default, 50, 100); pausing collection, app restart, Forget device and Reset identity preserve saved items, with explicit Clear/Delete controls. Pinned snippets survive recent-item eviction within the 100-item absolute bound, and clear options offer unpinned or all deletion.
- Pause clipboard observation on macOS for timed intervals (11m, 21m, 45m, 3h, 9h) or indefinitely until re-enabled, with instant Resume controls accessible from the menu-bar status item right-click menu, the companion popover (organized into logical sections with dividers), the Quick Paste Tray, and the Clipboard panel settings.
- Clipboard adds Android Send to Mac actions for selected/shared text and URLs, plus a Quick Settings tile for explicit focused capture. Both platforms offer compact sharing controls and optional persistent local history grouped by date. Phone Home and the Mac overview/companion show a five-minute recent preview with local Copy.
- Strict verification gate (`scripts/verify-suite.py`) with `fast`, `device` and `all` modes. It parses Android JUnit XML and macOS result bundles, cross-checks `xcodebuild` test-case lines, and rejects zero-test runs, failures, crashes, truncated reports and undocumented skips. Adversarial meta-tests (`scripts/test_verify_suite.py`) exercise those false-success shapes.
- `--check` drift verification for every independent vector generator (clipboard, SMS, transfer, media, find-device, identity, pairing, session handshake/control/record, LAN framing, bulk probe and LAN transfer). Identity checking compares all non-randomized fields and verifies committed signatures with OpenSSL.
- Replaced the macOS transfer-ordering test that asserted a local reimplementation with a production-path test through `ConnectionPresentation.primaryPeers`, covering connected filtering, stored order and the all-disconnected fallback.
- Native text Clipboard v1 on Android and macOS, with manual sharing, per-device opt-in automatic sharing and direct native clipboard delivery over secured LAN or BLE.
- File transfers now pause instead of failing when the active LAN or Bluetooth channel drops mid-stream. The verified partial is retained for 15 minutes, local-network reconnection resumes automatically at the last verified offset, and either device can explicitly continue over Bluetooth when LAN stays down (the receiver asks the sender to validate the prefix it already holds). Paused cards show frozen progress, Continue over Bluetooth where available and Cancel; pause remains automatic on transport loss, with no manual pause action. A capable LAN that appears during a Bluetooth stream upgrades the active transfer in place through the same resume handshake, so continuing over Bluetooth no longer keeps streaming over Bluetooth after Wi-Fi returns. On Android, a paused or active batch retains a secured Bluetooth fallback lease so the fallback survives and the channel does not connect/disconnect repeatedly.
- Automatic BLE-coordinated LAN initiation on connection events, secured BLE feature activity, companion media demand and file selection. Automation is on when no preference is stored, a stored off still wins, and pairing exposes one post-pairing toggle that sets both the Bluetooth and LAN choices.

### Changed

- Set Android and macOS app metadata and About screens to display `v0.3.0` (build 3).
- Start Android LAN authentication as discovery candidates resolve, removing the fixed browse wait while retaining bounded discovery and selected-peer authentication.
- Qualify large LAN transfer windows with a small acknowledged startup chunk. Delayed acknowledgement constrains subsequent sender backlog to at most two 65,536-byte chunks within peer credit, amortizing native validation without restoring the full bulk window; drained senders can requalify after five seconds, each file/resume probes afresh, and fast paths retain negotiated large chunks.
- Retain the Mac Bluetooth service database across radio power-off and preserve LAN rendezvous capacity wakeups on both platforms. LAN reads stop at frame boundaries so ingress backpressure cannot consume the next frame's assembly deadline. Android distinguishes unsent media actions from submitted actions with unknown outcomes.
- Transfer preparation uses capability-aware LAN/BLE selection and cancellation-safe rendezvous; Android nearby recovery retains rediscovery eligibility after failed attempts.
- Raise authenticated LAN file-transfer chunks to 262,016 bytes under transfer capability 3, reducing per-byte record overhead while retaining profile-3 limits and old-peer negotiation.
- Clarified in-app Clipboard guidance for manual sharing, Android text-selection menu availability and connected-device requirements.

### Fixed

- Recover LAN after Wi-Fi address restoration and retain authenticated reconnect requests through delayed channel retirement.
- Avoid repeated transfer drain/probe cycles on delayed LAN paths and return receive credit immediately for chunks smaller than the negotiated LAN maximum.
- Deliver packaged Now Playing replies in pipe order and publish promptly resolved capabilities with metadata. Retain known support through discovery failures and timing only for the same recording. Position samples can recover duration; explicit support removal and invalid timing still disable seeking.
- Serialize receiver resume verification with chunk writes through transport takeover. Release cancelled macOS resume waiters and fence source-close completion before accessing replacement transfer results.
- Separate raw TCP diagnostic completion waiting from data-read timeout so locally accepted bytes can drain before peer confirmation.
- Preserve native Bluetooth write-admission failures through Android transport teardown instead of replacing them with cancellation; include operation context in failure and stale-callback diagnostics.
- Preserve Android Bluetooth retry history through brief secured intervals during approved-transfer recovery. Reset only after fifteen uninterrupted seconds of authenticated readiness.
- Repair transfer credit wakeups and ACK coalescing so window shrinkage and overlapping submissions cannot strand progress. Recover large LAN chunks under continuous traffic and exclude source preparation or fully drained idle time from slow-path classification.
- Tolerate progressing encrypted LAN frames after secured readiness with a ten-second no-progress deadline and sixty-second absolute assembly cap. Partial headers and handshake frames retain ten seconds absolute; wire bytes, record authentication and socket write deadlines are unchanged.
- Defer macOS LAN EOF retirement until accepted transport frames and feature work drain within ten seconds. Explicit close and failures remain immediate, and delivery errors retain their cause.
- Preserve independent BLE/LAN ownership while repairing BLE recovery, transfer cancellation and restart-safe pending work. Cap Android native GATT fragments at 512 bytes and serialize control issuance across DATA, receive and maintenance. Fence Mac LAN retirement to live routes/submissions and add file-transfer notification controls.
- Repair LAN transfer startup, bound automatic connection demand from BLE traffic, and calculate sender progress from receiver acknowledgements.
- Any feature communication or interaction over BLE (Now Playing, File Transfer, Find Device, etc.) now automatically triggers the LAN connection and opens the Mac Allow window when LAN is not yet connected. Android background Now Playing additionally requests and retains LAN (including artwork) while playing or inside the paused grace.
- File selection and a pending send no longer retire a secured BLE channel. A requested LAN route gets a bounded rendezvous before a compatible Bluetooth channel carries the offer; a LAN demand that cannot be served fails immediately instead of waiting for the connect timeout.
- Feature traffic no longer resumes LAN after an explicit Disconnect.
- Settings and pairing are decluttered: one post-pairing toggle, one local-network preference, and a collapsed Background timeout row that still defaults to Never.

## [0.2.0] — development milestone

Development milestone: 0.2.0-dev, build 2.

### Added

- **Find Device (Cross-Platform)**:
  - Peer-scoped Find Device over secured LAN/BLE connections with explicit capability negotiation, replay floors, and bounded request queues.
  - Android bounded alarm-stream ringing service that sounds even in Silent/Vibrate mode, with in-app dialog and high-priority Stop notification.
  - macOS native UserNotifications with explicit permission setup, identifier-bound dismissal, and application-owned expiry.
  - Localized `find_connected` status and peer-specific accessibility action labels (`find_peer_action` -> "Find %s" / "Find %@").
  - Pure Mac presentation policy helper `FindDevicePermissionPolicy` covering allowed, blocked, unknown, and error states.
- **Local File Transfer (v1 Protocol)**:
  - Bidirectional local file transfer engine with recipient approval, sequential multi-file batch streaming, and cumulative credit flow control (64-window / 3,072-byte chunks).
  - Incremental SHA-256 chunk hashing, exclusive job-owned partial staging, and checked non-overwriting publication.
  - Android Compose UI with Storage Access Framework (SAF) document picker and high-priority notification actions.
  - macOS AppKit/SwiftUI views with interactive UserNotifications (Accept to `~/Downloads`, Choose folder…, Decline, Show in Finder) and menu-bar companion live activity paging.
  - High-throughput LAN optimizations: 2-MiB socket buffers, decoupled ingress queues, cached identity digests, concurrent full-duplex ACK transmission, and pipelined backpressure tracking.
- **Now Playing & Remote Media Controls**:
  - Remote playback controls, track progress, volume management, and player selection over secured LAN/BLE DATA subscriptions.
  - Source-bound commands, atomic seek previews, and LAN-only artwork streaming with hash verification.
  - Verified player volume for Apple Music and Spotify, and separately advertised macOS output volume synchronization.
  - Silent Android media notifications with 90-second pause grace and background BLE lease.
- **Native Design System & UI Overhaul**:
  - Android bottom navigation (Home, Devices, Features, Settings) and macOS sidebar navigation with branded compact top bars.
  - Persistent System/Light/Dark appearance preferences with native typography and semantic tokens.
  - Dedicated About screen with installed version, project credits, source repository, and quiet support link (`ic_heart`).
- **Repository Hygiene & CI Foundations**:
  - Comprehensive `.gitattributes` configuration enforcing cross-platform LF normalization for text, CRLF for Windows batch files, and binary protection for icons, audio, keystores, protocol vectors, and native libraries.
  - Sanitized `AGENTS.md` instructions pointing exclusively to tracked documentation and contracts while maintaining strict commit authorization.
- **Test Harness & Conformance**:
  - 218 passing Android JVM unit tests and 207 passing macOS hosted tests with zero failures.
  - Adversarial test coverage for maximum profile-3 bounds, cipher tampering rejection, buffer independence, exact CBOR sizing, and single-copy framing.

### Changed

- **Repository Hygiene**: Added `.gitattributes` for LF normalization, Windows batch compatibility, and binary preservation; sanitized `AGENTS.md` to reference only tracked development and protocol documents.
- **Android Code Hygiene**: Reformatted `MediaController.kt` to idiomatic Kotlin with unpacked statements and standard operator spacing; removed dead `FindDeviceSetup` wrapper, stale imports, and unused parameters.
- **Navigation & Ergonomics**: Replaced full-window connection management on Home with compact summaries; moved detailed pairing, automatic preferences, and transport diagnostics to Devices with clickable fingerprint disclosures.
- **Zero-Copy Record Processing**: Eliminated intermediate allocations and copies across authenticated record paths on both platforms; reused directional ciphers, encoded CBOR into exact buffers, and decoded sliced frames without rebasing.
- **Transports & Concurrency**: Moved macOS LAN socket delivery, sliced frame parsing, write accounting, and watchdogs off the MainActor; decoupled Android socket reads into bounded ordered queues.
- **Development milestone**: Set the application milestone to 0.2.0-dev, build 2.
- **Test Accuracy**: Renamed macOS Find Device rendering test to `testFindDeviceViewRendersNonemptyLayoutWithAndWithoutPeers` to describe layout coverage without claiming OS permission evaluation.

### Fixed

- **Playback Controls Stability**: Retained same-source playback capabilities across track and context transitions to prevent controls flickering or disappearing; eliminated seekbar thumb jumps during drag interactions and reserved stable artwork dimensions.
- **Media Controller**: Deduplicated playback state, coalesced notification updates, ignored output-only provider churn, and properly restored dismissed notifications on Android.
- **Mac Notification Stability**: Suppressed spurious "Transfer unavailable" notification alerts when declining or interacting with already-handled or cancelled transfer offers in `MacTransferNotifier`, and immediately cleared delivered notification banners from Notification Center on user action.
- **Find Device Notification Lifecycle**: Replaced existing Find Device notifications on fresh requests instead of returning busy after banners fade; prevented duplicate requests and stale dismissal callbacks from reviving expired alerts.
- **Transfer Presentation & Progress**: Displayed peer name, direction, and actual destination folder in transfer panels; enabled Show in Finder for published files, reported indeterminate progress for empty batches, and labeled progress for screen readers.
- **File Finalization & Collisions**: Atomically suffixed conflicting destination file names (`name (1).ext`), published files by copying when destination volumes do not support hard links, reported exact POSIX error codes, and preserved verified partials on disk if finalization fails.
- **LAN Ingress Queues**: Decoupled socket reads from delivery with bounded ordered queues and record-sized buffers; released session processing gates before delivery to allow full-duplex control flushes and prevent stall amplification.
- **Rolling Transfer Rates**: Measured transfer speed over a bounded rolling sample window that decays promptly on stalls and omits rate display during finalization.
- **LAN Profile 3 Negotiation**: Negotiated domain-separated 256-KiB LAN records with 128-KiB chunks and up to 1 MiB credit while maintaining live native identity and trust validation.
- **Connection Retention**: Retained active Android LAN sessions during temporary IPv6 address rotation when interface addresses remain valid, and kept Connect LAN visible when only Bluetooth is connected.
- **Keychain & Keystore Caching**: Reused validated Keychain key handles and Keystore provider instances while re-verifying live aliases, public keys, and key protection on every operation.
- **Transfer Lifecycle**: Enforced LAN preference with BLE fallback, exclusive partial staging, and deterministic timer releases so notification denial never halts approved foreground transfers.

## [0.1.0] — development milestone

### Added

- Architecture overview (`ARCHITECTURE.md`) documenting shared identity, mutual trust bootstrap, secure session profiles, and independent native BLE/LAN transport ownership.
- Independent authenticated LAN sessions alongside BLE, with explicit transport controls, pinned same-peer ownership and bounded native TCP framing.
- Automatic nearby BLE recovery, shared Mac availability and coordinated fresh-session renewal. Notification-free Android companion ownership is enabled on API 31+.
- Negotiated encrypted BLE keepalive with legacy manual fallback and independent application-control conformance fixtures.
- Trusted-device BLE session integration with encrypted readiness, replay-protected directional AES-GCM records, lifecycle cleanup, shared GATT framing and explicit connection controls.
- Independent Python conformance oracle for record framing and test vectors covering directional AES-GCM traffic.
- Strict native-session instrumentation checks and adversarial runner/cleanup tests with automated verification metadata.
- Native EDHOC method 0 / suite 5 handshake engine, strict credential/signature codecs, and cross-platform handshake interchange.
- Pairing and trust: camera QR scanning and six-digit code entry with PAKE bootstrap, bounded GATT transport with automatic cache invalidation, mutual on-device approval, and atomic peer trust persistence.
- Hardened test harness and oracle coverage: baseline fixture floors, independent crypto-vector assertions, interrupted re-pairing at capacity limits, and direct write-failure fault injection on both platforms.
- Six-phase tracked roadmap, provisional BLE discovery architecture decision, and provisional device-identity architecture decision.
- Design guide covering Mac window, menu-bar companion, Android navigation, semantic colors, and native interaction constraints.
- Monorepo scaffold with Android, macOS, Rust pairing bridge, and protocol schemas.

### Changed

- Unify device connection controls, pairing handoff and management across Android and Mac; keep transport diagnostics and Debug events collapsed. Browsing Android discovery preserves both transports, while Scan retires Bluetooth only.
- Enable Android API 31+ notification-free companion auto-connect in main resources for Debug and Release; cap jittered retry backoff at 90 seconds.
- Refine neutral controls, accent checkboxes, phone-name editing and full trusted fingerprints. Resume saved automatic setup inline and retain eligible foreground BLE when automatic ownership is disabled.
- Add native Mac menu-bar right-click routes and readable typed session failures.
- Replace periodic BLE/LAN maintenance with deadline waits and transport events; keep native identity validation on authenticated operations and retire both owners on explicit security mutations.
- Simplify the README around a device-focused introduction with Android/macOS as initial platforms; move the architecture overview to root ARCHITECTURE.md and correct identity protection, transport ownership, renewal and platform baseline descriptions.
- Update repository structure trees, documentation links, and active contracts across root, Android, macOS, and protocol READMEs.
- Reduce secured BLE maintenance frequency while retaining per-operation trust and deadline checks; remove redundant Android identity signing during ordinary reads.
- Add concise purpose headers across source, configuration and design assets; replace conversational documentation attribution with technical verification facts.
- Update Bluetooth Low Energy GATT service and characteristic UUIDs.
- Add shared Mac allowed-device selector with credential pinning, full-label discovery disclosure, and compact Android fingerprint identifiers.
- Avoid private signing probes when loading an existing Mac identity; retain certificate-free local build defaults.
- Distinguish automated unit and contract test evidence from physical radio and manual acceptance criteria across project documentation.
- Simplify root and app READMEs with concise structure trees and direct documentation links.
- Correct Mac development Keychain export-policy handling and document explicit recovery for older development identities.
- Refine local device details on both platforms using the shared design tokens.

### Fixed

- Retire Android LAN ownership on network changes and Disconnect; configure bounded Mac TCP peer-loss detection while preserving foreground-only LAN lifetime.
- Retire Android session state and transport after authenticated Mac Disconnect instead of cancelling only its coroutine worker.
- Restore automatic BLE ownership on same-instance Android companion service rebind and reject callbacks after unbind.
- Resolve native pairing tool paths from private project configuration for IDE builds without shell overrides.
- Prevent stopped background setup from restarting through delayed validation; preserve newer radio modes and scope device settings to their selected relationship.
- Restore native Android background ownership after pause/process rebinding and remove presentation-dependent retry observation.
- Admit fresh trusted sessions on retained BLE indication subscriptions within an explicit Mac window while preserving exclusive admission and authentication.
- Replace roadmap placeholders in pairing completion messages with the saved trust state on both platforms.
- Send authenticated cancellation on Mac pairing Decline before Bluetooth cleanup; report cancellation and release GATT on Android.

Development milestone 0.1.0 records the initial protocols, dual transports, idle optimization and connection flow.

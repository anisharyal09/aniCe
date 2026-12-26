# macOS changelog

Changes to the aniCe Mac app. Repository-wide changes are recorded in the [root changelog](../../CHANGELOG.md).

## [Unreleased]

### Added

- Add **Temporary device** in **Devices** with duration options (`15 min`, `30 min`, `1 hour`, `Until ended`), QR and 6-digit PIN bootstrap (`_anice-guest._tcp`), explicit peer approval, and an isolated RAM-only Guest LAN lane (`GuestLanModel`) supporting manual File Transfer and manual text Clipboard sharing.
- Surface active temporary guest controls on **Overview**, **Devices**, and the menu-bar companion only while active, prompt **Primary or Guest?** in Overview, companion, and an in-place floating Edge Drop chooser when both devices are connected, wire temporary-device actions into the Command Bar (`status`, `peers`, `temp`, `review temp`, `end temp`), add an offline **Temporary devices** Guide topic, and refine menu-bar companion button styling.

## [v1.2.0]

Application release v1.2.0, build 1020099.

### Added

- Receive Screen Mirroring from a paired Android phone in a resizable VideoToolbox and Metal viewer.
- Show a waiting message in the Screen Mirroring viewer until the first frame is displayed.
- Control the mirrored phone with its existing Control Android link, including Back, Home, Recents, hardware mouse navigation buttons, and a Control options menu (Type clipboard, Pointer speed, Scroll speed, Reverse vertical pointer) from the viewer.
- Add Back, Home, and Recents buttons to the full-screen trackpad header and support hardware mouse navigation buttons in Control Android.
- Play optional phone audio in the Screen Mirroring viewer through Phone Audio's `AVAudioEngine` output; playback enables automatically when the stream advertises audio (unless another audio session is active), with a viewer speaker toggle to mute or unmute.
- Add an opt-in **Advanced** sidebar workspace (toggled under **Settings → Features** and linked from **Features → Screen Mirroring**) with a graphical **scrcpy** launcher for USB and Wireless ADB mirroring in a separate native window (audio forwarding on by default), event-driven `adb track-devices` updates, on-demand SHA-256-verified downloads of the latest official `Genymobile/scrcpy` macOS release into Application Support (not bundled in `aniCe-mac.zip`), one-click USB-to-Wireless upgrade, and passive mDNS discovery for Android 11+ Wireless Debugging.
- Allow paired Android phones to query on-demand ADB readiness and start/stop Mac's opt-in `scrcpy` window over Bluetooth or LAN (`"aniCe remote scrcpy"` v1) when Advanced is enabled on Mac and the same phone is authorized via USB or Wireless ADB, with a **USB / Wireless** transport selector and **Recommended** promotion in **Features → Screen Mirroring** when ready.
- Add Command Bar actions for Screen Mirroring (`mirror`, `mirror stop`, `mirror cancel`), `scrcpy` (`scrcpy`, `scrcpy stop`), Audio Sharing (`audio start`, `audio stop`), SMS (`msg <number> <message>`), and direct feature navigation, with subtle command hints on **Features**, active-session notifications for built-in mirroring and `scrcpy`, and live **Stop** rows on **Overview** and the menu-bar companion.

### Changed

- Remove the **Favourites** destination and inline star buttons; move **Screen Mirroring** to the second default slot and **Audio Sharing** before **Find Device** in **Features**; manage Overview **Quick access** shortcuts via feature context menus (**Add to Quick access** / **Remove from Quick access**) with tighter vertical row spacing, and place **Advanced** directly below **Features** in the sidebar with a compact toggle under **Settings → Features**.
- Soften matte button fills and Built-in **Beta** badge opacity, and apply translucent Native Glass button styling inside the menu-bar companion popover when Native Glass is active, while keeping main-window and non-glass buttons solid.
- Default macOS clipboard history capacity to 50 items while preserving existing saved capacities on update.
- Slim the Screen Mirroring viewer toolbar to 30 pt with a minimal borderless control/Pause button, keep phone control active automatically while the viewer window has focus, bridge exit-to-entry pointer deltas on re-entry, hide the Mac pointer over the video, isolate Mac Command shortcuts from Android, and preserve control across toolbar navigation and video reconfigurations (`⌘⇧Esc` or Pause stops control).
- Keep active Control Android surface control armed across UI Back, Home, Recents, and shortcut button taps (while remaining idle when clicked from idle) and flush queued motion ahead of clicks.
- Keep video rendering and steady-state VideoToolbox decoding off the input and LAN receive threads with zero-copy NV12 Metal presentation, periodic texture cache flushing, coalesced LAN session updates, closed-loop post-decode feedback ACKs, underrun-fade audio recovery, and 64 KiB / 128 KiB LAN file-transfer pacing with 20 ms inter-chunk spacing and inline small-record transfer ACK decoding during mirroring.
- Use a native `NSMenu` for the viewer's Control options menu (`⋯`), balanced viewer pointer/drag scaling with cursor-rect tracking, smooth paced single-tick viewer trackpad scrolling with immediate direction-reversal response, and responsive two-finger horizontal swipe with fling release.
- Keep the video’s aspect ratio when resizing the Screen Mirroring window.
- Render the macOS Dock and App icon in a curvier continuous-squircle silhouette with a top/bottom specular rim glint in Dark mode and a subtle perimeter rim in Light mode.
- Show macOS 27.3’s **System & App Protection Override** pane name and **Control Your Entire Mac and All Apps** instruction in **Settings → Permissions → Event Posting**.

### Fixed

- Stop reading orphaned `screenMirroring.allowIncoming` and notification-preference `UserDefaults` in `AniCeApp` so phone-initiated built-in Screen Mirroring is admitted by default.
- Open the received folder directly in Finder when choosing **Show in Finder** from a transfer notification, even if no Finder window is open.
- Recreate consumed PIN PAKE server handles on aborted attempts, enforce attempt-lease checks across QR and PIN pairing, serialize trust-store access per file URL without redundant startup rewrites, verify AES-GCM tags before native validation and enforce `2^32`-block directional limits in `SecureSession`, align `SessionConnection` peer-close and `SessionLiveness` backpressure state, validate Desk Deck `cancel` arguments, prevent wrong-device `scrcpy` selection in Features and Command Bar, and fence active-mirroring notification posting against immediate stops.

## [v1.1.0]

Application release v1.1.0, build 1010099.

### Added

- Add a draggable, non-activating **Command Bar** (`⌃⌘A` globally, customizable in **Settings → Shortcuts**, or `⌘K` and **Navigate → Command Bar…** inside aniCe) backed by a shared `CommandRouter` for `status`, `find`, `open messages`, and additional device, LAN, clipboard, and window actions, with inline confirmations for sensitive or destructive actions and a persistent empty-prompt suggestions toggle.
- Add **Check for Updates…** to the aniCe menu and add **Back** (`⌘[`) and **Forward** (`⌘]`) to the Navigate menu.
- Add `⌘1`–`⌘6` destination shortcuts, `⌃Tab` / `⌃⇧Tab` section cycling, keyboard-only `Tab` / `Shift+Tab` focus traversal across buttons, toggles, and disclosures, and `Esc` dismissal for visible feature panels in the main window, plus a **Command Bar & Shortcuts** Guide topic with the full command list.
- Show bundled, offline **What’s new** highlights in Settings → Updates, with links to the Command Bar guide and GitHub release notes.

### Changed

- Group **More options**, **What’s new**, and **Check for updates** below update status in Settings, with actions reflowing at narrow widths.
- Keep **What’s new** centered in the aniCe window with a lightly translucent background. Click outside the panel to dismiss it.
- Use slim native scrollbar thumbs across Mac scroll views, including Messages and the Quick Paste Tray.
- List **Command Bar** first in **Settings → Shortcuts** and link each shortcut name to its offline Guide topic with **All built-in commands** Guide label clickable..

### Fixed

- Use the negotiated Desk Deck version when sending audio-output pages and device-list changes.
- Clear superseded in-app update warnings after a same-version reinstall or newer installation. Stop rollback if another installer has replaced the app bundle.
- Keep arrow-key highlighting on the selected clipboard card.
- Open Finder without activating the aniCe window when choosing **Show in Finder** from a received-files notification.

## [v1.0.0]

Application release v1.0.0, build 1000099.

### Added

- Add an **Open aniCe at login** toggle under **Settings → General → Startup** backed by `SMAppService.mainApp` (off by default, with approval recovery).
- Add Desk Deck direct screenshot capture via `/usr/sbin/screencapture`, a **Screen Recording** permission row, and v7 selection status tied to its owning subscription.
- Send Mac system audio to Android with inline LAN setup, explicit capture
  preparation and Start/Stop controls. **Also play through Mac speakers** is
  off by default.
- Play eligible phone audio with per-device receiving consent, off by default.
- Add opt-in packet arrival and playback diagnostics in aniCe Preview.
- Add default-on combined keyboard/pointer control in armed native pads, with a saved exclusive-mode fallback, release on mode changes and Caps Lock transition tracking from each activation.
- Protect pinned clips from ordinary deletion, add local history Undo/Redo that respects current capacity and preserves newer captures, and add a separate persistent history pause with custom duration.
- Add independent sidebar feature pins, wrapping Overview/companion shortcuts and a quiet companion support link.
- Add configurable shortcuts for Clipboard tray, Floating Key visibility and Floating Key active typing (⌃⌘K by default), with focused recording, Reset and collision feedback that preserves the last working binding.
- Show a brief recipient-bound Edge Drop preparation acknowledgment before progress continues in aniCe; retain verified completion feedback.
- Add light haptics at Mac file-drop targets and on verified Edge Drop completion on supported hardware.
- Add default-on Native Glass with Standard/Vibrant styles across navigation and floating surfaces, native-material compatibility and a solid Reduce Transparency override.
- Add Settings categories with Appearance under General, preserving access to existing preferences.

### Changed

- Default Mac Sidebar pins to **Messages** and **Control Android**, default Favourites to **Control Android**, **Clipboard**, and **Audio Sharing**, default Menu Bar Quick Actions to **Control Android**, **Messages**, and **Audio Sharing**, and enable background transfer notifications by default.
- Require explicit confirmation for incoming file batches containing executable, installer, script, or configuration filename extensions even when **Automatically receive files** is enabled (omitting **Accept** from flagged notifications and showing full expandable file lists), and hold idle-sleep assertions only for approved transfers.
- Refine offline Guide copy/readability (`lineSpacing`, text selection, Native Glass & Phone Audio permission notes) and `ReleaseNotesView` line/heading spacing.
- Add a **Website** row (`https://getanice.app`) in About, point **Share aniCe** link sharing to it, and align Mac Settings Guide copy to reference **Paste tray**.
- Streamline **Control Android** initial system Bluetooth pairing setup and adapt trackpad height cleanly between combined and split input modes.
- Raise the macOS deployment target to 14.2 for system audio capture.
- Explain login Keychain and System Audio Recording access in Settings → Permissions and the offline Guide, add Share aniCe actions in About, surface active Phone Audio in Overview and the menu-bar companion, and refine Audio Sharing section organization.
- Add a categorized offline Guide with contextual help, wrapping sticky filters and entry points in Features and Settings. Explain connection, permission and device limits for clipboard sharing, input, notifications and Find Device. The Help menu also provides aniCe Guide (⌘?) and Support aniCe.
- Bound release-note Markdown blocks, lines and inline styling with linear-time source cleanup, pre-parse view blocks once and wrap update-review actions when narrow.
- Clear Mac update review on window close and app termination, verify notification tags and cancel unlaunched update work at shutdown without resurrecting sheets.
- Attribute mirrored alerts and SMS to their phone with credential-scoped native grouping; keep passive revisions list-only in foreground and preserve used actions during source-icon enrichment.
- Open SMS notifications in the original conversation with one-shot submission tokens and review-only uncertain-reply alerts; fence late native posts and preserve unrelated drafts.
- Bind transfer review, approval/decline and Finder actions to their original local target, recheck deferred actions, bound completion targets and clear owned notices at startup/Quit.
- Keep SIM-selection recovery in the affected Messages conversation, distinguish permission/provider/timeout outcomes and refresh choices on the current connection without changing default sending.
- Use compact, softly filled capsule switches with fuller inset thumbs, clickable labels and native accessibility for persistent preferences while retaining explicit consent controls.
- Use content-sized themed segments for glass style and Clipboard navigation/filters, roomier Share/History tabs and stronger theme-aware hover, pressed and focus feedback.
- Confine granted-access descriptions to Permissions, align glass/pause controls and support broader global shortcut combinations while preserving native system/editing keys and legacy bindings.
- Use desktop-sampling companion vibrancy, stronger light-mode Vibrant tint and quieter secondary button faces.
- Organize Settings into ordered category sections, remove the duplicate jump strip and route the Clipboard gear to its settings.

### Fixed

- Enable **Automatically receive files** by default (keeping transfer notification sound off by default), toggle **Auto connect** off on manual **Disconnect** or **Cancel** and restore it on **Connect**, start Desk Deck **Approved apps** empty, show a vertical scrollbar in Paste Tray, and align `"Connect"` status copy.
- Confirm Core Bluetooth advertising before acknowledging Android companion setup requests, coalesce duplicate setup windows, and fence stale cancel/retire teardowns without interrupting unrelated session advertising.
- Keep Paste Tray search `↑`/`↓` navigation linear across columns so items in columns 2 and 3 remain keyboard-selectable.
- Sign aniCe Preview with Apple Development for repeat Keychain access and show signing-key recovery when nearby pairing cannot authenticate.
- Keep the menu-bar companion header and footer clear of scrollable content, including when a disconnected phone has a paused transfer.
- Let the saved device name expand its fingerprint and private nickname controls in Devices.
- Label the picker’s next step **Review** and reject selections over 128 files before asking to send.
- Highlight the active pinned feature, make interrupted-update banners dismissible, and open Updates directly from Review.
- Give Devices a visible private-name editor, explain when Pause is unavailable, and show one fingerprint per details view.
- Match shortcut collision checks across all three actions and identify the device in Forget confirmation.
- Keep Quick Paste Tray search focused during arrow navigation; show oversized-paste errors, history action feedback, and an inline history opt-in.
- Separate pausing automatic clipboard sends from pausing local history and allow direct entry of history pause durations.
- Reuse the initial Audio Sharing preparation after a normal stop and show actionable audio errors.
- Request Messages notification permission through Settings instead of on launch or receipt, keep the guidance inline in Messages, and point SMS access errors to **aniCe → Messages** on the phone.
- Expose identity reset directly in This device instead of behind **Advanced**.
- Reopen the main window when reviewing a file offer or opening a Messages notification.
- Show missing Screen Recording access under Settings → All, and label the identity's current storage as **Login Keychain**.
- Serialize incoming file offer decisions so a second click cannot start another receive or replace the staging file.
- Include dates on older Messages timestamps (and years on prior-year items), show dates alongside times in Clipboard activity, Clipboard history, and the Quick Paste Tray, and align Clipboard activity origin labels and history metadata.
- Update `PairingTests` after `Op 5` server-handle consumption and update the `FeaturesView` guide footer label check in `NavigationAppearanceTests`.
- Isolate the Messages reply composer, auto-load conversations on LAN-only connect and after initial split-view history, queue rapid conversation switches, highlight the selected split-view thread, clear local unread badges once viewed, enrich live alerts quietly when LAN icons arrive, and request low BLE connection latency on central admission.
- Log non-backpressure capability send failures in `MacCompanionSetup` instead of silently dropping them.
- Resume phone audio after brief render-queue drains without another prefill.
  Keep up to eight packets waiting to render and fade in after packet gaps.
- Stop receiving when the Mac output changes. Clear queued audio during LAN
  renewal and resume with current audio.
- Restore normal Mac output during cleanup and prevent finished transfers
  from delaying a new stream.
- Apply Guide bulk actions to every topic, including a manually collapsed contextual topic. Expose a single set of category filters when the filter bar is pinned.
- Report expired, unavailable and unconfirmed mirrored actions in a single quiet native notice. Confirm call-action dispatch without implying that the call connected.
- Keep the latest SMS conversation preview when an older message arrives out of order.
- Release failed transfer-offer notification state so the current offer can be announced again. Ignore obsolete or untagged update taps without clearing the current notice.
- Restore the Mac Messages gear toggle so per-phone notification settings and **Connection details** open inline inside Messages instead of redirecting to Settings.
- Unify the Auto connect label and capsule action, and remove obsolete preference-size/theme configuration.
- Restore 20/50/100-item history capacity menus in compact Clipboard settings and History, retain paused/off access and remove duplicate feedback layers and unused clipboard helpers.
- Keep Shelf edge labels/helpers together, align intrinsic selector faces and Shortcut controls to the trailing edge, and reflow narrow rows without clipping.
- Preserve vertical trackpad inertia while releasing sideways drags, and explain Event Posting, notification and pasteboard access in Permissions.
- Keep Vibrant navigation on native window materials, hide the redundant keyboard area in combined control, remove duplicate tray overflow access and reflect live Edge Drop sending state.
- Keep clipboard-tray history consent inside its non-activating panel, avoiding detached alerts and main-window focus handoffs.
- Replace Vision OCR in `NavigationAppearanceTests` with direct `GuideTopicEntry` content checks and accessibility-node inspection.
- Check the Messages gear and its displayed connection status directly in hosted UI tests instead of relying on screenshot text recognition.

## [v0.9.0-beta.4]

Application release v0.9.0-beta.4, build 90024.

### Added

- Add a native About Email link beside the GitHub issue form, with independent click targets and a fixed-subject draft containing no diagnostics or attachments.
- Add a collapsed update-check preference that stops the deadline timer, native catch-up observers and automatic metadata work when off; retain manual checks and verify monitoring restarts from the saved preference.
- Add own-name editing to the pairing screen and private saved-device nicknames with an explicit Use nickname choice; leave trust credentials unchanged.
- Add authenticated live/reconnect device-name snapshots, revisioned no-backup display storage and shared label resolution for current device/companion and feature surfaces without recreating secure sessions.
- Add awake/unlocked first-pair availability, globally bounded request admission, six-digit verification in a non-activating floating or centered native card, deferred identity disclosure, trust receipts and existing session handoff.
- Add first-setup Find nearby/Pause controls on known-empty trust, using deadline-driven anonymous availability without opening pairing writes.
- Add opt-in non-expiring anonymous discovery lifetime and next-deadline scheduling support while preserving ordinary discovery bounds.
- Mirror authenticated phone pause notices in Overview, Devices and the companion without changing local automatic preferences.
- Publish authenticated BLE IPv4 locators as soon as TCP admission is ready and negotiate fresh EDHOC renewal on the retained LAN socket.

### Changed

- Set Debug and Release versions to `0.9.0-beta.4` / `90024`.
- Center About support with a quiet branded repository-star link beneath it; retain native link focus/hover behavior and scaled text.
- Move orphaned playback adapter parsing, selection and scheduling checks into hosted XCTest; consume the current LAN profile-4 resource in the native oracle.
- Use native Liquid Glass for the floating comparison card on macOS 26+, native material on older systems and a solid Reduce Transparency fallback; preserve legible code, same-attempt actions and non-activating focus.
- Compact the non-activating comparison card and remove an unused text-scale mapper; retain native focus, scaling and same-attempt approval.
- Open shared-name/private-nickname editors directly from held Devices names or native context menus, preserving normal click-to-details and save failures.
- Advertise the existing generic BLE service for bounded authenticated Android companion enrollment without reopening occupied session admission.
- Fence delayed native unsubscribe callbacks against the current characteristic and live subscription; report profile/read/write outcomes without peer payloads.
- Keep Overview transfer headings at one size across states and center native send confirmations on the initiating display.
- Match transfer actions to Overview controls, reflow narrow action groups and remove duplicate navigation and feature settings from Overview panels.
- Bound LAN loss checks to their socket generation, shorten native TCP detection and allow new file sends to request enabled LAN after transport Disconnect.
- Explain slower Bluetooth fallback with a LAN action, and keep the active BLE receive envelope separate from queued-envelope accounting.
- Close unfinished BLE/LAN admission immediately on Pause while retaining secured notice delivery, and emit one Resume notice per explicit paused Connect.
- Make Resume one-click with a play icon, show the armed automatic state and group the existing native pause-menu options.
- Keep transfer channels and transport-dependent waits intact across bounded LAN maintenance; retain cryptographic, frame and recovery deadlines.

### Fixed

- Keep Bluetooth-off nearby setup guidance and its settings action after cleanup; identify this Mac and direct explicit Find nearby retry.
- Recheck pairing ownership after invitation reads before publishing QR/PIN or starting discovery; cover Stop, sleep and replacement without real radio work.
- Keep mocked LAN listener regressions independent of live host-network events and wait for endpoint publication instead of assuming a 20-ms callback turn.
- Prevent a cancelled companion-window expiry from retiring a newer window on the same authenticated channel.
- Keep Settings animation completion and notification cleanup on the main actor; bound window-render owners and native window/screenshot lifetimes.
- Use a typed Core Audio UID output pointer, matching the Desk Deck adapter.
- Retain a capacity event arriving during a refused companion capability send so first enrollment does not wait for an unrelated later retry.
- Keep floating-card Confirm on the same attempt in normal Devices navigation; avoid competing sheet cancellation shortcuts and verify approval versus dismissal.
- Stop pairing advertising while its slot is occupied or admission is cooling down; resume eligible availability at the existing global deadline.
- Fence LAN deadline checks and renewal triggers to the current cryptographic session.

## [v0.9.0-beta.3]

Application release v0.9.0-beta.3, build 90023.

### Added

- **Control Android (Keyboard & Trackpad):** Added system-wide global hotkey (`⌥⌘K`) to toggle the floating controller; restored smooth pointer motion during trackpad gesture momentum.
- **In-App Auto-Updates:** Native Swift update engine (`MacUpdate*`, `UpdateHelper`) with pinned-certificate verification, detached helper bundle swap and rollback.
- Add 19:30 Nepal-time update deadlines with network/wake catch-up and passive once-per-version release notifications respecting beta preferences.
- **Timed Connection Pauses:** Temporarily silence background auto-reconnects for 1h, 3h, 6h, a custom interval, or until manually resumed, with real-time countdowns on menu bar companion and main window.
- **Live Phone Power:** Inline peer battery percentage and charging indicator beside connection status on menu bar companion and main window.
- **Appearance & Typography:** Fine-grained font scaling slider (80%–120%) in settings.
- **File Transfer:** Drag-and-drop file shelf on screen edges and modal file picker on the active display space.
- Present selected Android app notifications as native Mac alerts with source taps, available actions, text replies and synchronized dismissal.
- Show opted-in Android incoming-call alerts with Answer and Decline actions in a predictable order.
- Advertise available Core Audio outputs to Desk Deck and switch the Mac's default output after revalidating the selected device.
- Add Settings → Desk Deck with a native app picker and independent shortcut approval for each trusted phone; add phone battery and charging status beside connected-device state in Overview and the menu-bar companion.
- Add Mac v2 memory and battery samples, paged catalogs for up to 32 approved apps, renewable foreground subscriptions and the public Control–Command–Q lock request.
- Serve foreground Desk Deck samples and trusted-phone Mac lock, app-launch, screenshot, microphone-mute and output-volume commands over the existing authenticated session.
- Add the Phone-to-Mac input v1 codec and shared contract fixture coverage.
- Add the authenticated Phone-to-Mac receiver, with Unicode, key and pointer input, session cleanup, and Mac permission and receiver status controls.
- Add a draggable floating keyboard control that toggles phone typing, opens full controls on right-click, and restores its saved visibility collapsed and idle.
- Add a dedicated full-screen trackpad with local Stop and Done controls.
- Add a saved drag handle below the pointer pad to resize its height in both feature and floating controls; keep keyboard height fixed.
- Open validated HTTP(S) links shared from Android in the default browser without changing the clipboard.
- Add Home and File transfer drop targets, an optional right/left/top Edge Drop shelf, and saved receive destinations with per-phone automatic-receive consent.
- Confirm a verified Edge Drop send in the shelf, and optionally post a background notification when received files finish saving, including automatic receives, with a batch-bound Show in Finder action.
- Add Keyboard & Trackpad with native keyboard capture, pointer input, two-finger up/down scrolling and left/right pointer dragging, Back/Home/Recents, address-deduplicated device linking, clipboard typing, Caps Lock forwarding, compatibility with cached Android keyboard descriptors and lifecycle-safe HID release behavior.
- Native Back/Forward history with keyboard shortcuts and restoration of device and feature context.
- Review selected files and their recipient before sending; reject sends when the reviewed device changes.
- Retain each phone’s SMS draft and selected conversation across navigation and temporary disconnection.
- Offer feature preferences in place and open This device in a shared sheet from Devices or Settings.

### Changed

- Set Debug and Release marketing versions to `0.9.0-beta.3` and build numbers to `90023`.
- Render release notes as native headings, attributed text and list rows with rectangular themed review actions; hide source metadata only for display and retain the reviewed version during automatic refreshes.
- Reuse the near-black dark Dock icon for Finder and downloaded ZIPs; retain system Light/Dark Dock variants.
- Use a roomier 960 × 640 pt initial window, a content-fitting resizable sidebar and a 27 pt sidebar brand mark.
- Require confirmation before enabling beta updates and use compact, scalable text across Settings, including embedded feature preferences.
- Use Reach out for About contacts, keep the name/social actions together at the trailing edge, and open a user-reviewed GitHub report form with app and OS versions.
- Clarify aniCe trust versus system Bluetooth pairing in Control Android setup and device selection.
- Add an isolated preview bundle with separate identity, permissions and runtime storage.
- Separate Desk Deck wire validation, native system access, Shortcut execution and device-power reporting from its session model without changing behavior.
- Restore Mac companion, input, clipboard, file-transfer and setup entry points in the platform README, with links to their detailed limits.
- **Menu Bar Companion & Quick Paste Tray:** Reorganized into a clean 2x2 grid with instant access to Clipboard Tray (`⌥⌘V`), Control Android, and transport status.
- **Branding & Visuals:** Adaptive light/dark SVG vector wordmarks with warm terracotta accent (`#D26458`) for GitHub.
- **Apple Silicon Standard:** Standardized native `arm64` as the official macOS architecture across the app, update helper, and Rust pairing libraries.
- Use the path-only SVG master across Mac surfaces, set 21.5 pt menu-bar artwork, and inset the appearance-aware Dock tile while preserving the silver mark's size. Give the Dark Dock tile a near-black graphite glow with fine rim and top/bottom highlights.
- Document Mac Desk Deck and DND setup in the README feature guides.
- Attach the Android source app icon to mirrored Mac alerts and add aniCe's development mark as the macOS app/sender icon.
- Keep phone-to-Mac DND sync, remove Mac-to-phone automation, and tuck one-time Shortcut setup under a disclosure.
- Label the Desk Deck DND toggle as Mac-only with no phone sync.
- Simplify trusted-phone app approvals and remove internal bundle identifiers from the Desk Deck settings list.
- Remove duplicate Back buttons from feature panels; retain the sidebar and toolbar history controls.
- Shorten Mac input permission and connection guidance.
- Remove feature-level Back links that duplicate titlebar navigation.
- Use consistent Add device language in the Mac pairing flow.
- Guide first-launch users to add their Android phone and hide empty file-send shortcuts until a device is trusted.
- Enable Edge Drop by default at the right edge; keep an explicit opt-out saved.
- Clarify File transfer settings and Edge Drop placement; enlarge send and result controls.
- Pin each Mac send to its selected phone, prefer LAN, and require an explicit Bluetooth fallback choice.
- Compact Keyboard & Trackpad into a shared vertical layout, with inline connection actions, consistent hover feedback and distinct focus and active-input styling in the feature and floating controls.
- Highlight active typing on the floating keyboard button with the accent fill and a contrasting icon.
- Remove the rectangular native panel shadow around the floating keyboard controls; retain the rounded content shadow.
- Simplify expanded floating controls to the selected phone, Open in app, input actions and contextual recovery details.
- Reduce unused space below the expanded floating controls.
- Refine Keyboard & Trackpad headers and gesture guidance, preserve keyboard focus across layout changes and saved position after hiding expanded controls, and document the native adapter's aniKey provenance and idle behavior.
- Keep the floating keyboard button in a stable compact position across expand, collapse, hide and reopen, add a direct Keyboard toggle to the menu-bar companion popup, and remove the confusing keyboard shortcut hint.
- Make expanded floating controls movable, pass inactive-pad scrolling to the local panel, reduce repeated header details and clarify Bluetooth HID state.
- Correct default vertical pointer direction, save independent pointer/scroll speeds, and apply scroll speed to both trackpads and mouse wheels.
- Reduce Keyboard & Trackpad callback scheduling and duplicate modifier reports; use monotonic motion pacing and cancel pending motion timers when capture stops.
- Keep keyboard shortcuts, Back/Home/Recents and clipboard typing together in one compact, responsive action row.
- Allow Type clipboard during direct control, releasing held input only after validating the text.
- Automatically connect after linking and reconnect once when Keyboard & Trackpad opens, defaulting to the authenticated BLE-connected phone. Use aniKey's system-paired, authenticated Bluetooth policy; macOS manages encryption without an additional aniCe encryption-status gate.
- Move SMS stream assembly and live/provider/search row admission into a focused receiving extension while preserving the model's message handling.
- Organize the Mac transfer engine into coordinator, sender, receiver, recovery, storage and wire files; keep the view and notification handling separate.
- Add LAN revision 3/profile 4 and transfer capability 4 for 512-KiB chunks with an eight-chunk maximum window; pre-size Mac CBOR output to avoid payload-sized growth copies and retain legacy Android LAN profiles and standard/BLE bounds.
- Apply neutral light/dark colors, a split window header, compact controls and consistent hover, pressed and focus feedback.
- Reorganize Overview with device status, send actions, responsive playback/transfer columns and recent activity.
- Rework Devices and pairing with compact transport rows, security and trust disclosures and native approval sheets.
- Replace feature launcher tiles with compact rows; group Settings with section shortcuts and center About content at wide sizes.
- Reorganize playback, file transfer, Messages and Clipboard, including split conversations, a bottom SMS composer and separate Share/History tabs.
- Rework the menu-bar companion and Quick Paste Tray with compact actions, device context, responsive previews and copy feedback.

### Fixed

- Cancel queued automatic clipboard work when paused without cancelling explicit manual sends or replaying paused copies on resume.
- Reject oversized SMS sends and preserve full notification replies in the Messages draft instead of truncating them.
- Bind transfer status waiters to their issuing channel and job epoch; retain publication checkpoints after a verified file fails to save.
- Bound notification inventories and removal tombstones, prune unused native action categories, and preserve first-alert presentation through pending revisions.
- Move ordered playback-helper input writes off MainActor with bounded pending bytes and nonblocking cancellation.
- Use explicit closures in SMS phone/conversation selection to avoid Swift Release compiler crashes.
- Relaunch the restored app after an immediate update-launch failure, and persist the failure before relaunch so recovery is reported in its first window. Preserve recovery state if rollback cannot exchange bundles.
- **Swift 6 Isolation:** Isolated `@MainActor` closure thunk synthesis in session and notification views, resolving compiler crashes under Xcode 26.3 Release optimizations (`-O`).
- **Coordinate Handling:** Translated pause menu popup coordinates into flipped `NSHostingView` space and re-anchored custom pause popover directly to the button.
- Keep live mirrored alerts active, quietly enrich Bluetooth-first notifications with icons when LAN becomes available, and reject icon records over BLE.
- Keep distinct actions on a mirrored Android notification available independently while rejecting duplicate callbacks for each action.
- Use Carbon-compatible event parameter types in the system-wide keyboard and clipboard shortcuts.
- Show the latest Bluetooth and LAN connection-check feedback beside received counts.
- Route Home device selection to Devices and keep connection details collapsed.
- Use percent-free branch build folders so the developer launcher avoids ClangStatCache failures on branch names containing slashes.
- Cancel notification presentation still pending at disconnect, keep reconnect snapshots silent, preserve concurrently registered action categories and reject delayed copies of removed alerts across BLE/LAN.
- Sample anonymous app memory separately from cache, handle native CPU counter rollover and open the native Screenshot controls.
- Keep one Mac sampling task per active Deck session, fence cleanup by generation, coalesce pending telemetry to the latest sample and expire v2 subscriptions without renewal.
- Revalidate approved app bundle identity immediately before launch; move legacy Blender/Terminal launch codes out of v2 requests.
- Keep development-signing warnings out of Release permission UI and document archive naming, signing and distribution.
- Reveal the running signed app from blocked input permission settings so stale macOS permission entries can be reauthorized against the correct copy.
- Leave **Send files** available after a receive or terminal result.
- Check Event Posting before accepting a phone start, report denials to Android, and refresh permission status after returning from Settings.
- Move Mac input permission and receiver status from Features to Settings → Permissions; keep receiving automatic after a phone start.
- Ignore stale BLE/LAN callbacks from retired channel instances so an old disconnect cannot retire a replacement session or consume playback commands.
- Prepare transfer chunks in the source-storage actor without a second full-read buffer, and defer native Find Device startup so shared DATA delivery can continue.
- Retry constrained LAN transfer probes on cadence so slow fallback ACK intervals cannot permanently keep transfers at 64-KiB chunks.
- Prepare playback thumbnails off the UI thread, keep the current recording’s cover through temporary metadata gaps and suppress repeated unchanged volume snapshots, isolate command confirmation from discovery, retain navigation through a bounded inactive grace and preserve seek previews until confirmation.
- Confine pointer movement and scrolling to the visible pad, releasing sideways drags that end outside.
- Preserve fractional pointer and wheel movement, and prevent delayed focus-loss or connection completion callbacks from disarming newly started input.

## [v0.3.0] — development milestone

### Added

- Distinguish native LAN connection waiting and failure transitions in transport diagnostics before channel retirement.
- LAN frame timeout diagnostics include pending-read age and last-read progress; opt-in timings separate socket reads from transport-actor callback delay.
- Queue authenticated transfer chunks in a bounded feature-owned FIFO while other handlers continue. Count active writes against capacity, keep storage actor-owned and presentation on MainActor, fence cancelled generations, and drain accepted work on normal close. Add opt-in ingress admission/consumption and storage-operation durations, including failed storage operations.
- Bound unsealed DATA admission to eight waiting callers, prioritize standard-sized requests ahead of large chunks, and grant bulk a turn after four small-record requests. Cancellation and retirement clear waiting admissions before sealing. Transfer cleanup cancels queued stream, ACK and upgrade work; nonce-owned submission and post-write validation finish under session ownership. Opt-in timing separates admission, ingress backpressure, validation, encryption and authenticated receive delivery, with monotonic stage timestamps and record direction/profile/sequence correlation.
- LAN frame-assembly timeout diagnostics include profile and received/expected byte counts.
- Messages provides native SMS notifications with inline Reply, paged phone conversations and history, bounded phone-side search and optional SIM selection. Per-phone notification, sound and preview controls are shared by Settings and the panel. Provisional replies use wall-clock timestamps and remain separate from history until confirmed; known provider identities and send-queue bounds prevent unrelated identical replies from merging. Local submit/receive order survives provider refreshes and carrier clock differences. Content remains in memory and clears with the last secured link.
- Native Quick Paste Tray: lightweight floating card carousel invoked via global hotkey (`⌥⌘V`), small tray icon beside Send clipboard in the companion, or in-app button, featuring instant real-time search, category filters (All, Pinned, Mac, Phone), smart card previews (live hex color swatches, URL link summaries, monospace code formatting), Space to expand full text in the tray, stable contiguous multi-selection via Shift + Click / Shift + Arrow, individual toggle via Command + Click, Backspace/Delete to delete selected items, and Return to copy (joining multi-selections with newlines). Search and filters have separate rows, cards retain visible actions, and failed native copies remain open for retry. The full Clipboard panel offers a direct tray entry, small horizontal insets, and History search/source filters. Pausing collection preserves saved history across restart, Forget device and Reset identity, with explicit Clear/Delete controls. History capacity is now configurable (20 default, 50, 100), pinned snippets survive recent-item eviction within the 100-item absolute bound, and clear options offer unpinned or all deletion.
- Pause clipboard observation for timed intervals (11m, 21m, 45m, 3h, 9h) or indefinitely until re-enabled, with instant Resume controls available from the menu-bar status item right-click menu, the companion popover (organized into logical sections with dividers), the Quick Paste Tray, and the Clipboard panel settings.
- Compact Clipboard Share/History views and optional device-local history with source-device labels and Copy/Send/Delete controls independent of automatic sharing. The overview and companion show five-minute recent clipboard previews with local Copy; the companion also offers direct clipboard sending.
- Replaced the transfer-ordering test that reimplemented compact/none-connected ordering locally with a production-path test through `ConnectionPresentation.primaryPeers`, covering connected filtering, stored order and the all-disconnected fallback. The strict local verification gate now cross-checks hosted-suite result bundles against `xcodebuild` test-case lines and rejects zero-test runs, failures, crashes and undocumented skips.
- Clipboard panel, favourites and companion entry with credential-scoped automatic consent, permission-aware pasteboard observation, sensitive-content confirmation and bounded LAN/BLE delivery with idempotent fallback. Manual sends survive automatic clipboard changes during preparation; disabling automatic sharing immediately cancels pending automatic preparation.
- Resilient file transfers: a mid-stream LAN or Bluetooth loss now pauses with retained partial storage, frozen progress in the transfer panel and menu-bar companion. A reconnected LAN to the same peer resumes automatically at the verified offset; either device can explicitly continue over Bluetooth from the panel when LAN stays down, with the receiver asking the sender to validate the prefix it holds. Cancel deletes the partial, and a 15-minute pause timeout fails and cleans it up.
- A live LAN that becomes capable during a Bluetooth stream upgrades the active transfer in place through the resume handshake, so a Bluetooth continuation moves back to local network as soon as Wi-Fi reconnects.
- Automatic LAN is on when no preference has been stored; a stored off still wins, and pairing exposes one post-pairing toggle for both Bluetooth and LAN. Authenticated BLE admission coordination opens bounded Allow windows on connection events, successful BLE feature traffic, media demand or file-transfer demand; coordination traffic cannot initiate another window.

### Changed

- Set the marketing version to `0.3.0`, build number to 3, and About to display `v0.3.0`; removed the development-channel suffix from release metadata.
- Qualify large LAN transfer windows with a small acknowledged startup chunk. Delayed acknowledgement constrains subsequent sender backlog to at most two 65,536-byte chunks within peer credit, amortizing native validation without restoring the full bulk window; drained senders can requalify after five seconds, each file/resume probes afresh, and fast paths retain negotiated large chunks.
- Preserve the published Bluetooth service table across powered-off states; reset states still invalidate it. LAN rendezvous retains capacity notifications arriving during a pending submission. Frame-bounded LAN reads keep ingress queue waits outside the next frame's assembly deadline.
- Reserve file preparation before LAN rendezvous, wake on capability events under one deadline, and retire the wait on cancellation or dismissal. An incapable LAN channel no longer hides compatible Bluetooth.
- Post-command playback samples use the observation queue so a slow MediaRemote read cannot block the next playback command.
- Session-control classification avoids copying file payloads before feature decoding while retaining CBOR validation.
- LAN write watchdog failures preserve their timeout cause instead of reporting session expiry or generic cancellation.
- Late file-transfer completion cannot clear a replacement batch after cancellation.
- File-transfer ACK failures wait for a new capacity or receive event instead of immediately resubmitting themselves.
- Advertise a capability-2 baseline before negotiating 262,016-byte LAN file-transfer chunks with capability 3; older peers retain their supported limits.
- Clipboard and file sending use compact labeled native controls. Clipboard preferences use small accent-colored checkboxes; History groups entries by date with a count/Clear all toolbar and adaptive row actions in both appearances. Clipboard help explains Android selection, Share-sheet and Quick Settings routes, connected-device requirements and manual sharing with automatic sharing off.

### Fixed

- Retain authenticated LAN reconnect requests received while the old channel still appears secured, consuming them only when a fresh attempt starts.
- Keep delayed LAN transfer pipelines running until recent ACK timing qualifies recovery; return credit immediately for qualification probes and chunks smaller than the negotiated LAN maximum.
- Drain packaged-helper replies through one bounded MainActor FIFO and wait up to 200 ms for native command discovery before publishing metadata; playback commands retain their separate queue. Late capability replies remain recording-bound; discovery failures preserve known support, and position samples can recover duration.
- Run receiver resume verification and channel rebinding in the chunk FIFO. Release resume continuations before invalidating their tokens and cancel abandoned pending request submission. Reject cancelled or replaced senders after source closure before they consume or install file-result waiters.
- Re-arm ACK coalescing for newer written bytes when their timer expires during a pending submission. Clear credit continuation ownership before resumption; failed ACK submissions still wait for an external capacity event.
- Tolerate progressing encrypted LAN frames after secured readiness with a ten-second no-progress deadline and sixty-second absolute assembly cap. Partial headers and handshake frames retain ten seconds absolute; wire bytes, record authentication and socket write deadlines are unchanged.
- Defer LAN EOF retirement until accepted transport frames and feature work drain within ten seconds. Explicit close and failures remain immediate, and delivery errors retain their cause.
- Recover automatic Bluetooth startup failures with supervised backoff that resets only after fifteen seconds of secured continuity; native radio and permission blocks retain state observation without retries.
- Permit writing to the reply indication characteristic descriptor so CoreBluetooth allows Android clients to subscribe without reporting GATT status 3 (writeNotPermitted).
- Separate LAN listener retention from bounded admission, rearm automation on local-path recovery and retire failed DATA submissions through the session owner.
- Decode transfer payloads off the main actor while preserving ordered delivery, cancellation and channel-generation checks.
- Complete BLE submissions from native callbacks and preserve admitted records across transfer upgrades. Retain interrupted offers, checkpointed streams and verified receipts for 15 minutes across restarts, reconcile native hard-link publication by file identity and hash, and bound BLE transfer credit below the ingress capacity. Reduce routine checkpoint flushes and keep pause/result/failure notices inside the app; background offers are opt-in. Keep live LAN sessions through unrelated interface changes, fence stale write retirement callbacks, and expose saved transfer notification/sound controls in Files and Settings. Route paused notification actions through the delegate with batch correlation and respect silent foreground presentation. Measure transfer rates over a five-second window and distinguish native frame/write timeouts in diagnostics.
- Bound traffic-triggered LAN attempts, preserve LAN offer priority, and wait for a requested LAN route for a bounded interval before offering over a ready Bluetooth channel. Report receiver-confirmed progress with consistent speed sampling and stalled-rate refreshes.
- SMS requests negotiate capability per channel, stage provider thread snapshots until completion, retain failed drafts and discard stale asynchronous assemblies. Notification settings and submission failures are visible; counters advance after macOS accepts a notification, and peer retirement clears notification targets.
- A lost active connection no longer fails the batch or deletes its verified partial; streaming losses pause instead, and a paused batch keeps its sleep assertion, destination and secured Bluetooth fallback so automatic LAN or explicit Bluetooth continuation can finish it. The paused panel offers Continue over Bluetooth on the receiving device as well as the sender.
- Any feature communication or interaction over BLE (Now Playing, File Transfer, Find Device, etc.) now automatically triggers the LAN connection and opens the Mac Allow window when LAN is not yet connected, even on fresh installs with no stored preference.
- Feature traffic no longer resumes LAN after an explicit Disconnect; manual Allow/Connect or a preference change resumes automation.

## [0.2.0] — development milestone

### Added

- **Find Device**:
  - Integrated Find Device into connected-peer actions and the menu-bar companion.
  - Native UserNotifications with explicit permission setup, identifier-bound dismissal, and application-owned expiry/cleanup.
  - Localized `find_connected` status and peer-specific accessibility action labels (`find_peer_action` -> "Find %@").
  - Extracted pure presentation policy helper `FindDevicePermissionPolicy` with automated coverage across allowed, blocked, unknown, and error states.
- **Local File Transfer**:
  - Native bidirectional file transfer engine (`MacTransferModel`, `TransferView`, `TransferWire`) with 64-chunk cumulative credit flow control.
  - Sequential multi-file batch streaming, exclusive partial staging with checked non-overwriting finalization, and sleep assertion management.
  - Interactive file transfer notifications (`MacTransferNotifier`, `UNUserNotificationCenter`) with Accept (saves to `~/Downloads`), Choose folder…, Decline, and completion notices with Show in Finder.
  - Menu-bar companion live activity (`CompanionView`, `TransferView(compact: true)`): two-activity paging (`1 of 2`), attention indicators for incoming offers, isolated swipe gestures, and active transfer state awareness.
  - LAN throughput optimization: direct `SessionCrypto.kid` digest extraction from decoded public key bytes, decoupled `sendData` and `receive` locking in `SessionConnection` for concurrent full-duplex ACK transmission, and pipelined ACKs every 8 chunks.
- **Now Playing & Media Controls**:
  - Event-driven Now Playing owner supporting Home view, menu-bar companion, and remote Phone controls.
  - Source-bound controls for native and scriptable media players, recovering late capabilities and publishing position samples.
  - Explicit volume verification for Apple Music and Spotify gating player sliders, and native system output-device observation for volume synchronization.
- **Native Navigation & Appearance**:
  - Sidebar navigation with Home, Devices, Features, and Settings destinations.
  - Saved native window appearance preference supporting System, Light, and Dark modes with SwiftUI and AppKit inheritance.
  - Concise About view with installed version (0.2.0-dev, build 2), purpose summary, project links, and support link.
- **Test & Conformance Coverage**:
  - 207 automated hosted Mac tests with 0 failures and 6 explicit manual skips.
  - Adversarial test coverage for maximum profile-3 bounds, cipher tampering rejection, sliced-buffer decoding, and buffer independence.

### Changed

- **Layout & Structure**: Aligned macOS window around content-sized activity panels in at most two columns, dedicated feature workspaces, and separated Devices, Favourites, and About.
- **Companion & Menus**: Filtered companion devices to connected-only peers when active devices exist, made disclosure labels clickable, routed companion clicks to Devices, and omitted empty dividers.
- **Record Pipeline & Zero-Copy**: Assembled records and TCP frames into single reserved buffers, and decoded sliced buffers directly without re-basing copies.
- **Concurrency & Transports**: Moved LAN socket delivery, sliced frame parsing, bounded write accounting, and assembly watchdogs off the MainActor to run concurrently with native interchange.
- **Test Precision**: Renamed `testFindDeviceViewRendersPermittedAndBlockedStates` to `testFindDeviceViewRendersNonemptyLayoutWithAndWithoutPeers` to accurately reflect layout assertion coverage without claiming OS permission evaluation.

### Fixed

- **Playback Controls**: Retained same-source playback capabilities across track and context changes to prevent controls flickering or disappearing when track metadata updates.
- **Now Playing Snapshots**: Merged resolved media capabilities into initial adapter and command snapshots for immediate, glitch-free UI updates.
- **Notification Routing**: Routed transfer and Find Device notifications through a unified `AppDelegate` listener, registering all notification categories together.
- **Notification Stability**: Suppressed spurious "Transfer unavailable" notification alerts when declining or interacting with already-handled or cancelled transfer offers in `MacTransferNotifier`, and immediately cleared delivered notification banners from Notification Center on user action.
- **Find Device Notification Lifecycle**: Replaced existing Find Device notifications on fresh requests instead of returning busy after banners fade; prevented duplicate requests and stale dismissal callbacks from reviving expired alerts.
- **Transfer Presentation**: Displayed peer name, direction, and actual destination folder in the transfer panel; enabled Show in Finder for published files, reported indeterminate progress for empty batches, and labeled progress for VoiceOver.
- **File Finalization & Collisions**: Atomically suffixed conflicting destination file names (`name (1).ext`), published files by copying when destination volumes do not support hard links, reported exact POSIX error codes, and preserved verified partials on disk.
- **LAN Ingress Queues**: Decoupled socket reads from delivery with bounded ordered ingress queues and record-sized buffers; released session processing gates before delivery to allow full-duplex control flushes.
- **Rolling Transfer Rates**: Measured transfer speed over a bounded rolling sample window that decays promptly on stalls and omits rate display during finalization.
- **LAN Profile 3 Negotiation**: Negotiated domain-separated 256-KiB LAN records with 128-KiB chunks and up to 1 MiB credit while maintaining live native identity and trust validation.
- **Keychain Handles**: Reused validated native Keychain key handles across lookups while re-verifying key presence, protection, and trust journals on every operation.
- **Transfer Routing & Recovery**: Enforced LAN-preferred transfer routing with BLE fallback, exclusive partial staging, checked finalization, and isolated reply correlation.

## [0.1.0] — development milestone

### Added

- Shared manual Bonjour/TCP admission, encrypted LAN connection checks, same-peer reservations and sandbox network declarations.
- Shared automatic nearby admission with five-failure cooldown, persisted allowed-phone policy, paused Disconnect and sleep/wake restoration.
- Coordinated encrypted renewal requests before session lifetime or record limits.
- Session control negotiation and encrypted keepalive replies, sharing existing record limits, trust validation and bounded transport queues.
- Shared CBOR conformance fixtures and hosted tests for control ordering, timeouts, legacy peers, submission failure and suspended-send cancellation.
- Allow connections and session controls shared by window and companion, native AES-GCM record actor, admission failure/window limits, advertising-independent established traffic and sleep/Quit cleanup.
- Actor-isolated EDHOC method 0 / suite 5 handshake engine, pinned CCS credentials, strict CBOR/signature codecs, and shared conformance tests.
- Pairing: QR and six-digit code invitations with PAKE bootstrap, stable three-characteristic GATT peripheral adapter, mutual approval, atomic peer trust store, dedicated pairing and trusted-devices panels.
- Explicit bounded BLE peripheral discovery shared by window and companion, read-only rotating nonce payload, sandbox/usage configuration, and sleep/Quit cleanup.
- Persistent P-256 identity with immutable Keychain generations, atomic reset/recovery, typed errors, and signing snapshots.
- Native SwiftUI application with resizable single-instance window, menu-bar companion, and system light/dark appearance using the shared palette.

### Changed

- Share readiness-based summaries and neutral connection controls across the window and companion; retain full-width details and accent automatic checkmarks in Devices. Successful pairing returns to the overview and opens fresh Bluetooth admission after guarded cleanup.
- Use an AppKit status item/transient popover with a compact device summary, persistent footer and native right-click routes to main-window device controls.
- Provide full-width Diagnostics controls for transport checks and discovery; keep LAN/manual recovery independent. Translate typed session failures into readable reasons.
- Replace repeating BLE/LAN maintenance timers with revision-guarded deadline tasks; separate visible admission countdowns from security work.
- Match service-level trust revocation to the owning journal and retire both transports on identity reset/recovery.
- Update macOS code structure tree, test inventory, and manual LAN documentation in README.
- Document source/configuration responsibilities and session invariants inline: trust revalidation, nonce ownership, readiness, bounded fragmentation, submission semantics and best-effort secret cleanup.
- Load existing public identity state without a startup signing challenge; retain creation/reset checks and verification of requested signatures.
- Merge secured state and authenticated-device feedback into one status line in window and companion.

### Fixed

- LAN TCP enables bounded native keepalives and retransmission timeout so an unreachable phone is detected before the authenticated idle limit.
- Keep delayed pairing cleanup from replacing a newer pairing or discovery radio owner with automatic session admission.
- Allow fresh session admission on retained Core Bluetooth indication subscriptions during an explicit window while preserving exclusive admission.
- Show pairing actions on an unpaired Mac; hide unavailable connection controls in window and companion while retaining active-operation controls.
- Declare finite session-task ownership explicitly while retaining weak transport/channel callbacks, resolving Swift nested-capture diagnostics.
- Retain session termination reason and distinguish idle/lifetime limits, authenticated peer closure and trust failure.
- Show pairing completion and saved trust without placeholder text.
- Send encrypted cancellation on pairing Decline with bounded transport draining before invitation cleanup.

The initial release targets macOS 14 as a provisional minimum.

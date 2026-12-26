# Android changelog

Changes to the aniCe Android app. Repository-wide changes are recorded in the [root changelog](../../CHANGELOG.md).

## [Unreleased]

### Added

- Add **Connect temporary Mac** in **Devices** and unpaired **Home** with QR scanning / URI paste, 6-digit PIN + `_anice-guest._tcp` discovery, Mac-selected TTL approval, an ongoing silent **Temporary session** foreground service (`GuestSessionService`) with a **Disconnect** action, and an isolated RAM-only Guest LAN lane (`GuestLanController`) supporting in-app File Transfer (with `Downloads/aniCe` receive fallback) and manual text Clipboard sharing.
- Surface active temporary guest controls on **Home** and **Devices** only while active, prompt **Primary or Guest?** on Home Send files, `ShareFilesActivity`, and `SendToMacActivity` when both Macs are connected, and add an offline **Temporary devices** Guide topic.

## [v1.2.0]

Application release v1.2.0, build 1020099.

### Added

- Capture video for Screen Mirroring with Android's system consent and foreground service (targeting up to 1,600 px, 60 fps, 6 Mb/s, 5-second keyframe interval, single-pass AVCC framing on a display-priority encoder thread, and a 4-in-flight / 2-pending send window with worker-thread feedback ACKs and inter-chunk LAN file-transfer pacing). Screen Mirroring and Phone Audio take turns using screen capture; Mac-to-phone Audio Sharing can run alongside video.
- When selected on the phone (default on), capture eligible app audio with the same Screen Mirroring permission session using Phone Audio's capture and send window, prioritizing audio ahead of video over LAN.
- Show an optional **scrcpy on Mac** card (promoted as **Recommended** when ready, with a **USB / Wireless** selector when both ADB transports are available) inside **Features → Screen Mirroring** when the paired Mac has Advanced enabled, allowing one-tap **Start with scrcpy** and **Stop scrcpy** over Bluetooth or LAN, plus an offline **Advanced (scrcpy)** Guide topic.
- Add high-priority Mac mirroring request notifications with **Decline**, silent ongoing `scrcpy` notifications with **Stop**, and live **Screen Mirroring** / **scrcpy** Stop rows on **Home**.

### Changed

- Use a sculpted luma-alpha glyph for `ic_notification_small` and `ic_brand_monochrome` so Android notification tinting and themed launcher icons preserve internal ribbon folds.
- Streamline bottom navigation to four tabs (**Home**, **Features**, **Devices**, **Settings**), move **Screen Mirroring** to the second default slot in **Features**, remove **Favourites** and inline feature-row star buttons, manage **Quick access** via long-press menus with tighter vertical row spacing, upgrade segmented controls across Clipboard, Desk Deck, and Screen Mirroring to Material 3 outlined style, and preserve existing saved clipboard history capacities on update while keeping the 20-item default for new installs.

### Fixed

- Isolate scrollable release-note content inside the **Review update** and **What’s new** bottom sheets from Material 3’s sheet drag anchor so scrolling does not bounce or jitter the sheet while preserving swipe-to-dismiss on the handle and header.
- Bound BLE `SessionController` disconnect and renewal teardown to two seconds with generation-fenced capacity callbacks, keep `PeerTrustStore` memory aligned when post-commit directory sync fails, enforce `2^32`-block directional GCM limits in `SecureSession` and revert liveness issuing state on backpressure, report API 34+ NSD service loss as `IOException`, require capability negotiation and manual confirmation for leading-dot files in `TransferReceiver`, mark `ShareFilesActivity` with `FLAG_SECURE`, and notify invite clearance on stale-channel `declineInvite()`.

## [v1.1.0]

Application release v1.1.0, build 1010099.

### Added

- Show bundled, offline **What’s new** highlights in Settings → Updates, including in store builds.

### Changed

- Separate release notes, status messages and install actions in the **Review update** sheet. Offer a direct GitHub link when notes are unavailable.

### Fixed

- Keep Desk Deck’s output picker compatible with older Macs and offer Refresh when the output list cannot load.
- Show and cache release notes from GitHub’s release feed when an update check is rate-limited.

## [v1.0.0]

Application release v1.0.0, build 1000099.

### Added

- Add the Desk Deck **Screenshot** sheet with **Full screen**, **Selected area**, **Save to**, and **Cancel capture**. The opt-in v7 phone trackpad returns to Desk Deck when selection ends; Cancel stays reachable when readings are stale.
- Play Mac audio with local media volume, verified headphone or speaker
  output, and adaptive Balanced and Lower delay modes. Receiving and speaker
  fallback default on for trusted Macs without saved choices.
- Share eligible phone playback with one-time Android capture consent.
  Sharing stops if consent is revoked. The notification shows the destination
  or explains that call audio is excluded, and offers Stop.
- Add inline LAN setup, a playback buffer readout, and opt-in audio timing diagnostics in aniCe Preview.
- Add active Audio Sharing (both directions) live status/Stop controls on Home, an on-demand screen-capture row in Settings → Permissions, and a Share aniCe action in About.

### Changed

- Install and relaunch aniCe Preview on an explicitly selected phone or emulator after verifying the APK's isolated package.
- Require explicit confirmation for incoming file batches containing executable, installer, script, or configuration filename extensions even when **Automatically receive files** is enabled, with full expandable file review.
- Add a **Quick Settings tile** setup row in **Settings → Features → Clipboard** (alongside **Clipboard → Share → More options**) and clarify Phone Audio microphone permission, tile setup, and store updates in the offline Guide.
- Add a **Website** row (`https://getanice.app`) in About, point **Share aniCe** to it, and show an Android 13+ **Allow restricted settings** hint with an **App info** shortcut for blocked Notification Access.
- Streamline **Control Mac**'s **Type on Mac** bar, keep composing text silent across editors until committed, add a **Start control** action in full-screen trackpad mode, and add tactile feedback with clearer hold-to-drag hints.
- Add a signed `storeRelease` APK (`aniCe-android-store.apk`) with in-app updates disabled, `REQUEST_INSTALL_PACKAGES`, `RECEIVE_BOOT_COMPLETED`, and update components stripped, one-shot cleanup of leftover direct-release schedules/notices, and store-aligned Settings, About, and Guide copy.
- Add a categorized offline Guide with contextual help, wrapping sticky filters and entry points in Features and Settings. Explain connection, permission and device limits for clipboard sharing, input, notifications, Audio Sharing and Find Device.
- Clarify call mirroring and show a recovery action when Notification Access is allowed but the listener isn’t connected.
- Optimize **Control Mac** live typing with cursor-aware middle-edit reconciliation (`MoveCursor` via Left/Right arrow transitions instead of deleting and retyping trailing text) and add a **Clear** button in **Type on Mac** and fullscreen trackpad to reset only the phone's local buffer.
- Refine **Mac Desk Deck** onto calm `surfaceContainer` sheets with soft catchlight highlights, tabular meters and volume readout, inline **Ping Mac**, and grouped **Output device** + **Output volume** controls.
- Bound release-note Markdown blocks, lines and inline spans in linear time, add horizontal rules and duplicate version-heading suppression, and dismiss update review on activity termination without cancelling active downloads.
- Expand native transfer progress with current-file context and private visibility, update state/job actions immediately and open only the original active transfer from a notice.
- Show a **Files received** notification when a receive finishes in the background.
- Place Find Mac below Desk Deck status with independent capability/readiness and peer-scoped feedback; move incoming Find Phone notification recovery to Permissions and keep its native ringing service/receiver unchanged.
- Redirect saved Find Device routes, order and favourites into one Desk Deck entry; preserve explicitly empty favourites, wrap Mac choices and keep compact last-reading timestamps visible.
- Add direct SIM-selection permission recovery and refresh choices on conversation resume; serialize local/remote SIM-list reads off the UI thread and fence obsolete request results.
- Use compact, softly filled capsule switches with fuller inset thumbs for persistent preferences, preserving one accessible touch row and unchanged confirmation flows.
- Use themed Clipboard segments with accent selection, muted inactive faces, native hover/focus/ripple feedback and 48 dp interaction targets.
- Keep granted-access details in Permissions only, space permission rows consistently and remove the phone keyboard-shortcut category; tile setup remains in Clipboard.
- Wrap Home quick-access shortcuts into additional rows with native touch targets instead of horizontal scrolling.
- Group Settings under All, General, Permissions and Features with wrapped category controls and a direct Messages setup link.

### Fixed

- Enable **Automatically receive files** and Desk Deck **Open Mac trackpad for selection** by default, add **Transfer notifications** to Settings → Permissions, tighten **Send files** top spacing, balance Settings permission button heights, and align Mac reconnect prompts to **Connect**.
- Match unbonded Macs in Auto connect's BLE service filter (without public-only address scan filtering) while still verifying the pinned Mac address on approval, add a Location hint on discovery timeout, and refresh Android's Bluetooth cache automatically once on `GATT status 242`.
- Reconcile Phone Audio capture consent state if invalidated externally or after process restoration, and preserve a specific Guide topic when returning from About.
- Open the Send to Mac Quick Settings panel without bringing the main app forward. Keep text shares with preview links on the clipboard path and forward only the selected attachments for file shares.
- Keep selected files and their reviewed recipient through rotation and reconnects. Reject oversized batches before reading metadata, and mark flagged incoming offers **Review required**. Keep Android share progress and recovery bound to the original batch.
- Keep Notification Sync app rows in place during selection, load icons as needed, and link blocked call permissions to App info.
- Show connection failures on Home, expose Bluetooth and permission recovery in Devices, and show camera settings after a QR permission denial.
- Restore the originating screen on About Back, preserve Live typing, and support two-finger right-clicks in Control Mac.
- Use private nicknames on current-peer surfaces and treat Desk Deck selection reporting as a v7-or-newer feature.
- Keep oversized clipboard pastes from clearing the editor, show history action feedback, and add an inline history opt-in.
- Refresh headphone options as devices change, keep pending Phone Audio consent across rotation, and offer microphone permission recovery.
- Honor the pairing reconnect choice for automatic LAN and later Bluetooth reconnection, including after app restart.
- Preserve shared files while opening aniCe to connect, and offer **Continue over Bluetooth** for eligible paused shares.
- Show failed or unconfirmed sends in the affected Messages conversation, and return to Conversations from either Back control.
- Let Control Mac retry a cancelled or unanswered start on the same Bluetooth connection.
- Expose identity reset directly in This device instead of behind **Advanced**, and explain private nicknames from both the device row and **Trust and saved devices**.
- Show dates alongside times in Clipboard history and activity cards.
- Request high BLE connection priority during active GATT bursts (relaxing to balanced when idle), reduce SMS live ACK/retry delays, deliver mirrored alerts before source-icon packets with cached app labels, batch SMS canonical-address and unread-count queries per page, add session-local seen tracking and day headers in Messages, and cache `DateFormat` instances.
- Catch `IllegalStateException` (`ForegroundServiceStartNotAllowedException`) in `TransferService` and cancel stale clipboard-prune jobs on an app-owned `SupervisorJob` scope in `AniCeApplication.invalidateSessions()`.
- Lay out the nearby pairing failure banner as a full-width message with retry actions beneath it, and explain that **Find nearby** must be started on the Mac when it isn’t already offering comparison.
- Use `WIFI_MODE_FULL_LOW_LATENCY` for Audio Sharing Wi-Fi locks on all supported Android versions.
- Run capture on an audio-priority thread and sending off the UI thread.
  Keep up to six unsent packets in the background and only the newest three
  when returning. Refresh the wake lock off the UI thread.
- Use only the `mediaProjection` foreground service type for phone capture
  and retain the previous AudioRecord buffer request.
- Verify the output silently before playback, including after route changes.
  Account for Android's native startup buffer, recover from packet gaps
  without repeating route setup, and trim older audio as the target falls.
- Ignore finished transfer counters during startup and adjust active transfer
  limits based on playback health.
- Verify the bytes Android storage saved before publishing a receive. Publish known file types, including JPEGs, with the correct type in Downloads.
- Resume pending Downloads files even when Android normalizes their temporary names.
- Retain the Guide category, scroll position and expanded topics when the activity is recreated. Expand all and Collapse all use the same state as individual topics.
- Withdraw the incoming-offer notice while the app is open without disturbing ongoing transfer progress. Ignore obsolete or untagged update taps without clearing the current notice.
- Remove redundant switch semantics, guard disabled accessibility activation and align presentation checks with Compose's role; initialize emulator accessibility before permission fixtures.
- Restore the 20/50/100-item history capacity menu in grouped Clipboard settings and History without enabling collection; correct segmented selection colors and no-match history copy.
- Restore compact Home/Settings action faces and show granted/missing SMS, notification, call, caller-ID and DND access with their purposes.
- Show native app-bar Back on About and apply safe drawing/keyboard insets to full-screen Mac control.
- Exercise synthetic LAN address restoration without host Wi-Fi, and report native Wi-Fi or Bluetooth regressions as skipped when their required capabilities are unavailable.
- Wait for the right-to-left settings fixture to draw before checking update-action alignment.
- Guard `AccessibilityNodeInfo.stateDescription` check in `SettingsRefinementTests` to API 30+ for Android 10 (API 29) compatibility.

## [v0.9.0-beta.4]

Application release v0.9.0-beta.4, build 90024.

### Added

- Show phone-side Mac input setup only after an access rejection or revocation; hide it after successful Start.
- Add a separate 48 dp About Email action beside the GitHub issue form, with narrow/large-text reflow and a visible fallback when no email app is available.
- Add a collapsed update-check preference that cancels automatic checks and persisted jobs when off, preserves manual checking and saves the choice across restarts; cover real scheduler re-arming, cancelled redirects/body reads and cached-check ownership.
- Add credential-scoped private nicknames and an explicit Use nickname choice in saved-device details without modifying authenticated peer identity.
- Sync device-owned names over capable existing BLE/LAN channels, retain revision floors and local aliases separately from trust, and resolve current peer labels across Home, Devices, feature selectors and destination controls.
- Add selected-candidate nearby Pair, a native attempt-bound six-digit comparison sheet, deferred identity verification and trust receipts, fresh foreground connection and a post-connection background setup offer.
- Scan for anonymous nearby Macs on unpaired Home while foreground/unlocked; present qualified signals in a dismissible Material bottom sheet with manual-pair fallback and explicit permission/retry actions.
- Add a memory-only proximity signal filter with median smoothing, sustained qualification, hysteresis, expiry and deterministic tests.
- Mirror authenticated Mac pause notices on device surfaces without changing local automatic setup.
- Dial authenticated BLE LAN locators before bounded NSD fallback and negotiate fresh EDHOC renewal without replacing the socket or active feature channel.

### Changed

- Set `versionName` to `0.9.0-beta.4` and `versionCode` to `90024`; retain release-workflow overrides.
- Center About support and repository-star text links, preserve inline `Ce` branding, and keep accessible touch targets and narrow/large-text reflow.
- Align Updates → More options beside the manual check action, remove the extra disclosure row and shorten the schedule label to 7:30 PM NPT.
- Use the UI-preview package for emulator instrumentation and inject typed comparison presentation without reflecting compiler-generated fields or exposing writable live authentication state.
- Test candidate handoff, changed-key rejection and reported fixture skips without treating emulator layouts as physical native approval.
- Update Kotlin/Compose to 2.4.20 for the build-cache metadata security fix; consume current LAN profile-4 fixtures and remove redundant notification checks and unused strings.
- Unify nearby, QR/PIN and Devices Auto connect around one authenticated Mac approval; remove the separate Connection settings activity and broad association chooser. Keep a short reconnection note and resume valid saved setup without asking again.
- Re-enable saved Auto connect without flashing the setup notice; the inline card appears only when Android must ask again or a retry needs attention.
- Remove unused device-list/setup scaffolding; retain regression coverage and distinguish reconnection consent from feature permissions.
- Retain already-secured manual Bluetooth through brief Home/Recents and activity handoffs with a fifteen-second monotonic grace, without enabling auto-connect; lock, explicit Disconnect and trust/radio loss still stop access.
- Start discovery with a bounded fast foreground scan, retry pre-auth transport failures twice and try three foreground trusted reconnects while preserving cancellation, permission and authentication boundaries.
- Prepare comparison automatically once for a single qualified Mac; preserve multiple-candidate selection, explicit retry and mutual approval.
- Show default-on Reconnect automatically during comparison, then open native approval for the authenticated Mac without a connection-settings detour.
- Long-press Devices names to edit this phone's shared name or a paired Mac's private nickname directly, retaining explicit details actions.
- Ask for Nearby Devices access automatically once on unpaired Home, start discovery on grant and keep an obvious permission/settings action after denial.
- Reconnect after SAS using a one-use credential-pinned native locator, wait briefly for pairing availability to retire and preserve saved trust on GATT failure.
- Unify transfer and Share actions with Home, wrap long action groups and tighten Settings card/helper spacing with shorter LAN and DND copy.
- Retain background LAN idle deadlines through replacement, enforce elapsed time on return/unlock, and show the active work retaining LAN.
- Let new file actions request enabled automatic LAN after transport Disconnect; retain Bluetooth through picker return, bound ingress separately from its active envelope and honor late successful MTU callbacks.
- Fence pending Resume lookups on Cancel; restore a retained companion monitor on foreground return without rearming from duplicate presence callbacks.
- Make Resume one-click, show the armed automatic state and group the existing pause-menu options.
- Reference-count job work under eligible native owners; preserve leases through renewal and restore the configured idle interval after final background/locked work release.

### Fixed

- Launch ready native auto-connect approval without an extra rendered preparation frame; stop duplicate app progress while Android's scan/approval UI owns it.
- Align Home fixtures with current device-detail and unpaired navigation, await coalesced media retirement, and keep the opt-in physical benchmark JUnit method void; retain SDK and native-eligibility gates.
- Keep unrelated first-launch permission prompts out of emulator presentation fixtures and restore the prior preference without granting native permissions.
- Retire unowned BLE immediately when the last approved-work/picker lease ends after screen-off, including before Activity stop; do not grant unlocked handoff grace while locked.
- Cancel pending LAN discovery/authentication synchronously on Disconnect; reserve the best-effort encrypted close only for an already-secured channel.
- Prepare first post-pair auto-reconnect approval inline on Home instead of opening a second aniCe activity; explain native approval, background reconnection and Pause. Preserve setup capability/request capacity events and give acknowledgment its own bounded wait without replaying submitted messages.
- Keep first auto-reconnect setup in a stable floating panel without a full-screen launch flash or transient retry controls; retain one native request across rotation and reject late cancelled, expired or process-restored results.
- Make nearby comparison method observable so the phone opens its prompt from idle/QR state; show the same code and attempt-bound actions inside Add device.
- Show search progress immediately and separate presentation changes from explicit comparison dismissal.
- Fence LAN deadline checks to the current cryptographic session during retained-socket renewal.
- Route automatic setup through the compiled activity class in normal and isolated preview packages.
- Preserve paused setup and release synthetic work leases in native tests.
- Correct LAN background-timeout and approved-work diagnostics.

## [v0.9.0-beta.3]

Application release v0.9.0-beta.3, build 90023.

### Added

- **In-App Auto-Updates:** Native auto-update manager (`AndroidUpdateManager.kt`, `UpdateUI.kt`) supporting GitHub Releases API and Atom feed fallback with live streaming progress and PackageInstaller handover.
- Add persisted, network-constrained update checks at 19:30 Nepal time, overdue retry catch-up and silent once-per-version notifications respecting beta preferences.
- **Timed Connection Pauses:** Silence background auto-reconnects for 1h, 3h, 6h, custom duration, or until manually resumed, with real-time countdowns on Home and Devices.
- **Live Mac Power:** Inline Mac battery percentage and charging indicator beside connection status on Home and Devices.
- **Appearance & Typography:** Fine-grained font scaling slider (80%–120%) matching Mac's Appearance row layout.
- Add **Allow caller ID** for incoming-number access and local contact lookup; discard caller details when ringing ends.
- Add a separate opt-in for incoming CallStyle alerts, pairing Android's answer/decline PendingIntents and prioritizing them in the Mac alert.
- Add case-insensitive app search, compact picker switches and use the standard checkbox-style row for incoming-call mirroring.
- Add Notification Access setup and an empty-by-default app picker; exclude aniCe and the current default SMS app from notification mirroring.
- Add a revisioned Mac output-device picker beside Desk Deck's output-volume control.
- Add Do Not Disturb control for Desk Deck v4, with explicit status checks after uncertain Shortcut results.
- Add a responsive Android Mac Desk Deck with CPU and memory history, memory breakdown, Mac and phone power state, trusted quick actions, Mac-approved app shortcuts, output-volume control, a locally cached stale snapshot and a charging-only keep-awake option.
- Add bounded v2 subscription renewal and approved-app catalog requests while retaining v1 Mac support; store the selected Mac and per-Mac shortcut pin/order locally.
- Send files to a connected Mac from Android’s Share sheet.
- Add Control Mac to Android Features and Favourites, with the normal keyboard, IME-aware text correction, pointer and scroll input, and full-screen trackpad text entry.
- Add the Phone-to-Mac input v1 codec, including Mac session-ended notices, for authenticated BLE text and control events.
- Offer **Open in Mac** for shared HTTP(S) links on compatible Macs, alongside **Send as clipboard**.
- Save incoming files to `Downloads/aniCe` by default, with a remembered custom folder and reset action.
- Add off-by-default automatic-receive consent for each trusted Mac.
- Review selected files and their recipient before sending; require renewed review when the connected device changes.
- Keep SMS drafts and SIM choices across navigation, and prevent duplicate sends while a draft is pending.
- Offer feature preferences in place and open This device in a shared sheet from Devices or Settings.
- Keep full bottom-navigation labels accessible through horizontal scrolling at text sizes of 150% or above.

### Changed

- Set `versionName` to `0.9.0-beta.3` and `versionCode` to `90023`.
- Reuse the opaque near-black Dock background for the default/Dark launcher; retain native adaptive sizing and the explicit system Light tile.
- Present update review in a dismissible bottom sheet with scalable native Markdown, rectangular themed actions, sticky progress and secondary actions under More; retain the reviewed version during automatic refreshes.
- Use the shared checkbox row, matching Connection's padding, and explicit confirmation for beta updates; group available/busy status with a minimal trailing check action and reflow at narrow widths or larger text without an extra divider.
- Rename the About contact row to Reach out, with the label leading and the name/social actions kept together at the trailing edge, including larger text sizes.
- Open a user-reviewed GitHub report form with app and OS versions from About.
- Add an isolated Debug preview package and verify its identity before installation.
- Restore Android app entry points, Share/Quick Settings guidance, permission distinctions and background-connection limits in the platform README.
- **Navigation & Icons:** Outlined icons for inactive bottom destinations and filled icons for the active destination.
- **Reordering:** Long-press context menu to reorder Features and Favourites.
- **SMS Composer:** Compacted composer row with reduced send button and SIM selector height.
- **Settings:** Unified vertically scrollable page with top category shortcut jump navigation.
- **Incoming Transfers:** Placed file-approval prompts directly below device summary on Home for immediate visibility.
- **Branding:** Terracotta/coral accent on TopAppBar and About view; streamlined About with updated tagline and understated support link.
- Regenerate adaptive launcher, app-bar and About artwork from the path-only ribbon master. Preserve launcher foreground size and monochrome artwork; use a near-black graphite glow with a subtle edge highlight for the Night launcher background and a softly warm Light background.
- Document Mac Desk Deck and DND setup in the README feature guides.
- Fold parallel dialer alerts into the active SIM ringing alert while preserving missed-call notifications.
- Clarify call permission status in Settings, retain accessible permission-button touch targets and ignore call callbacks after tracking stops.
- Detect incoming SIM ringing through Android telephony when the dialer omits a live call alert, and provide revision-bound Answer/Decline through Telecom after the user grants phone-state and call-control permissions.
- Detect incoming CallStyle alerts from Answer/Decline controls even when Samsung omits call-type metadata, while continuing to skip outgoing calls.
- Detect persistent system call notifications that expose incoming Answer/Decline controls, and send source icons over LAN only.
- Enable incoming-call mirroring by default while preserving saved choices; Notification Access remains required.
- Keep notification app choices in the Settings page's existing scroll container to prevent a Compose nested-scroll crash.
- Resolve and export the local Android SDK for Gradle when using the development launcher, and retain the ignored SDK path in new worktrees.
- Skip queued notification snapshot entries after removal, replacement or Notification Access revocation.
- Match the **Notification sync** section's inner spacing to Connection, keep one **Select apps** row, and use compact permission buttons that disappear after access is granted.
- Show launcher icons alongside notification app choices.
- Send bounded Android launcher icons with mirrored notifications so Mac can display them alongside alert content.
- Opt in to Android's background-activity launch rules when forwarding a user-invoked notification PendingIntent from Mac.
- Explain that Desk Deck can mute only a controllable Mac default input and that its DND action does not sync to the phone.
- Keep DND sync phone-to-Mac only and remove the Mac-originated phone DND control path.
- Label the Desk Deck DND macro **DND mode** and use a keyboard icon for Control Mac.
- Keep Desk Deck inside the regular app bar and bottom navigation like other feature panels.
- Document the remote-control source layout and remove outdated blanket validation claims.
- Explain what to review before accepting files and confirm the saved folder after receipt.
- Remove feature-level Back links that duplicate system navigation.
- Highlight the selected QR or six-digit code method and clarify the next pairing action.
- Guide first-launch users to add their Mac from Home with clear QR and six-digit code instructions.
- Preserve the highest supported Desk Deck action mask while older compatibility capabilities arrive.
- Keep the Share-to-Mac panel compact and hideable during transfers; show send/receive progress in the ongoing notification, including while the app is open.
- Clarify File transfer settings with a named receive folder and sender, clearer control order, and tighter spacing.
- Separate Android player and Mac output volume handling into a focused media controller file while retaining the existing command API.
- Move Android SMS provider queries into their own implementation file while preserving the bounded store and paging contract.
- Extract Android SMS thread, history, SIM and search request serving into a focused controller file while retaining channel dispatch and local presentation.
- Organize the Android transfer engine into controller, sender, receiver, recovery, storage and wire files; keep the view, notification, service and action handling separate.
- Add LAN revision 3/profile 4 and transfer capability 4 for 512-KiB chunks with an eight-chunk maximum window; retain legacy Android LAN profiles and standard/BLE bounds.
- Replace the app palette and control styling with neutral light/dark colors, compact button faces and native accessible touch targets.
- Reorganize Home around device status, send actions, playback, transfers and available recent activity.
- Rework Devices and pairing with direct transport controls, inline security and trust disclosures, QR scanning and code entry.
- Use compact feature rows, grouped Settings and a responsive About layout.
- Reorganize playback, file transfer, Messages and Clipboard with contextual controls, chronological message threads, a bottom SMS composer and separate Share/History tabs.

### Fixed

- Commit identity and trust journals with checked file sync, atomic replacement and directory sync; restore legacy backup-only journals without resetting trust.
- Bind transfer status waiters to their channel and job epoch; retain verified partial checkpoints and destination grants after publication failure.
- Resynchronize notifications on capacity restoration, retain bounded capability/action-result retries, and leave incomplete snapshots open rather than dropping current state.
- Pin NDK r27d to match the native pairing build and import saveable settings state needed for compilation.
- Compact the six-digit pairing field and align Find Device permission and peer actions with the standard outlined controls.
- Show sent or received Bluetooth and LAN check feedback in Diagnostics while the transport is secured.
- Keep connection details and diagnostics collapsed when Home opens a device in Devices.
- Show v3 app, cache, free and swap readings; keep volume and actions near usage meters and move details into dialogs.
- Keep Desk Deck shell responsive while subscriptions start; fence timeouts, acknowledgements and slider previews to the live channel generation, stop retry loops after one resubscription, and mark old readings stale before disabling actions.
- Keep a first sample live when it cancels an in-flight subscription send instead of treating that cancellation as a failed connection.
- Add actionable SMS permission recovery in Settings and retain it across rotation; use compact permission buttons in both Settings and Messages.
- Align File transfer padding, keep large-text guidance visible, and handle older background timeout preferences without crashing Settings.
- Keep opted-in receives active under the companion owner and leave **Send files** available after a terminal result.
- Show a numeric percentage and the transfer icon in progress notifications.
- Show Event Posting setup guidance when macOS rejects a Control Mac start.
- Keep the Bluetooth link when the Control Mac screen closes, avoid opening the keyboard on Start, and preserve the session when Live typing changes.
- Discard queued Phone-to-Mac input when the Mac ends a session, and retire failed input channels before allowing another start.
- Retain uncertain SMS duplicate protection across channel retirement, release the session lock before draining accepted work, defer Find Device native startup, and prepare transfer chunks off main. Write encrypted records directly into their output buffer.
- Keep artwork only for the current recording, avoid clearing it for control-only revisions, and bound media-notification retirement during a connected transport handoff; preserve uncertain-action feedback and refresh native playback timing when its sample timestamp changes.
- Keep a same-recording cover through temporary metadata gaps and tolerate an already-retired session during manual LAN disconnect.
- Retry constrained LAN transfer probes on cadence so slow fallback ACK intervals cannot permanently keep transfers at 64-KiB chunks.

## [v0.3.0] — development milestone

### Added

- Record stale GATT callback drops and include connection/write failure stage, status, MTU, queue depth, write state, and operation epoch in BLE transport diagnostics. Successful fragment callbacks no longer emit routine log entries.
- Parameterize the isolated raw TCP diagnostic by payload size and Wi-Fi lock request, reporting lock ownership alongside bidirectional rates and checksum results.
- Opt-in LAN timings distinguish writer admission, IO dispatch, blocking socket writes and reads.
- Queue authenticated transfer chunks in a bounded FIFO before returning to shared feature delivery. Count active writes against capacity, preserve write/ACK order, invalidate pending work on cancellation or retirement, and drain accepted work on normal EOF or authenticated close. Run receiver storage, provider setup, cleanup and checkpoint writes on one injected single-parallelism IO dispatcher, with opt-in ingress and storage wait/work timing.
- Bound unsealed DATA admission to eight waiting callers, prioritize standard-sized requests ahead of large chunks, and grant bulk a turn after four small-record requests. Cancellation and retirement clear waiting admissions before sealing. Transfer cleanup cancels queued stream, ACK and upgrade work; nonce-owned submission and post-write validation finish under session ownership. Opt-in timing separates admission, ingress backpressure, validation, encryption and authenticated receive delivery, with monotonic stage timestamps and record direction/profile/sequence correlation.
- Messages provides SMS permission setup, live relay, paged conversations and history, phone-side search and active-SIM selection over existing secured sessions. Multipart replies report radio acceptance or an unconfirmed outcome without automatic resend. Provider scans complete timestamp groups and retain continuation cursors across unreadable batches; partial reads preserve completed state. Live receipts and sends keep local observation order when carrier clocks differ. The composer keeps SIM choice on the left and Send SMS at the far-right edge, with keyboard sending and readable long-label truncation.
- Send to Mac through supported text-selection menus, the text Share sheet and a Quick Settings tile with a compact screen-and-arrow icon. The tile uses native placement setup, one focused capture and sensitive-text confirmation. Clipboard retains Share/History views, with optional device-local history, 20/50/100-item capacity choices, date groups, source-device labels and Copy/Send/Delete controls. Home shows the latest successful clipboard activity for five minutes with an eligible-text preview and local Copy.
- Strict local verification gate for the shared JVM/Android checks. It parses JUnit reports and rejects zero-test runs, failures, crashes, truncated reports and undocumented skips; shared vector generators now support `--check` drift validation.
- Clipboard panel and shared per-peer settings, actual-focus automatic reading, marked background incoming writes, sensitive-content confirmation and bounded LAN/BLE delivery with idempotent fallback. Manual sends survive automatic clipboard changes during preparation; disabling automatic sharing immediately cancels pending automatic preparation. A focus-triggered sample waits for clipboard negotiation when the connection becomes ready after aniCe opens.
- Resilient file transfers: a mid-stream LAN or Bluetooth loss now pauses with retained partial storage, frozen progress and one silent service notice. A reconnected LAN to the same peer resumes automatically at the verified offset; either device can explicitly continue over Bluetooth when LAN stays down, with the receiver asking the sender to validate the prefix it holds. Cancel deletes the partial, and a 15-minute pause timeout fails and cleans it up.
- A receiver-initiated Bluetooth continuation now works end to end: the receiving device hashes its retained bytes, sends the resume request itself, and the sender answers with the validated offset. A live LAN that becomes capable during a Bluetooth stream upgrades the active transfer in place, so the stream moves off Bluetooth as soon as Wi-Fi reconnects.
- Automatic LAN is on when no preference has been stored; a stored off still wins, and pairing exposes one post-pairing toggle for both Bluetooth and LAN. Authenticated BLE readiness coordination permits one bounded foreground Wi-Fi initiation on BLE/eligibility events, successful BLE feature traffic, file selection, companion media demand or explicit transfer demand, without independent LAN retries. The background idle timeout defaults to Never while preserving saved finite choices.
- Background companion playback holds a bounded media demand lease while playing or inside the paused grace, so Now Playing can request and retain LAN (and receive artwork) in the background.

### Changed

- Set `versionName` to `0.3.0`, `versionCode` to 3, and About to display the `v0.3.0` prefix.
- Resolve LAN services during the bounded browse and stream at most eight deduplicated endpoints into authentication. Stop remaining discovery on selected-peer secured readiness; route producer failures through connection error handling, fence lost services and late callbacks, serialize legacy resolution, and release browse resources on consumer exit, cancellation or deadline.
- Qualify large LAN transfer windows with a small acknowledged startup chunk. Delayed acknowledgement constrains subsequent sender backlog to at most two 65,536-byte chunks within peer credit, amortizing native validation without restoring the full bulk window; drained senders can requalify after five seconds, each file/resume probes afresh, and fast paths retain negotiated large chunks.
- LAN rendezvous retains capacity notifications arriving during a pending submission. Frame-bounded LAN reads keep ingress queue waits outside the next frame's assembly deadline. Playback and volume actions that expire before submission report that they were not sent; submitted actions with missing results remain uncertain and are never replayed.
- Foreground and companion-service handoffs retain Bluetooth retry history and candidate exclusions until authenticated readiness remains stable.
- Bluetooth setup validates the existing discovery payload before subscribing to replies; stale read targets and duplicate pairing profiles share the single service-cache refresh budget without retrying authentication errors. Persistent duplicate profiles stop connection setup without assuming extra Mac app copies are running.
- Keep capable Bluetooth available while LAN capability is pending. Repeat bounded rediscovery after failed automatic attempts, reset backoff only after stable readiness, and preserve native GATT write failures through teardown.
- Session-control classification avoids copying file payloads before feature decoding while retaining CBOR validation.
- LAN write watchdog failures preserve their timeout cause instead of reporting session expiry or generic cancellation.
- File-transfer source opening and delayed completion discard retired batch callbacks before touching replacement state.
- File-transfer ACK failures wait for a new capacity or receive event instead of immediately resubmitting themselves.
- Bluetooth setup refreshes a stale service cache once when macOS rejects an indication subscription with status 3 or 245, sharing the existing invalid-handle recovery budget. Persistent rejection preserves the native status; authentication and authorization errors do not trigger a refresh.
- Advertise a capability-2 baseline before negotiating 262,016-byte LAN file-transfer chunks with capability 3; older peers retain their supported limits.
- Clipboard and file sending use quiet outlined icon-and-label controls. Clipboard preferences use the compact LAN-style checkbox; History shows a saved-count and Clear all toolbar. Pausing collection preserves saved history across app restarts, Forget device and Reset identity; Clear/Delete remain explicit. Clipboard content has a small horizontal inset.
- Clipboard help explains Share → Send to Mac for text and links, the small sending panel, and the difference between manual sending and focus-limited automatic sharing.

### Fixed

- Retire LAN when its bound local address disappears, detect address restoration on the same Wi-Fi network, and retain pending reconnect requests until channel retirement.
- Gate LAN recovery probes on one second of timely advancing ACKs, and return credit immediately for qualification probes and chunks smaller than the negotiated LAN maximum.
- Run receiver resume verification and channel rebinding in the chunk FIFO so later old-channel writes cannot invalidate the reported resume offset.
- Give the raw TCP diagnostic's final receiver-confirmation ACK sixty seconds to drain locally accepted TCP backlog; data reads retain their ten-second no-progress bound.
- Preserve immediate native Bluetooth write-submission errors through adapter teardown and pending-send completion. Distinguish synchronous `BluetoothStatusCodes` from asynchronous GATT completion status; legacy rejection reports unavailable status without inventing a code.
- Stop resetting transfer-owned Bluetooth retry history immediately at secured readiness. Evaluate the existing fifteen-second stability deadline across progress transitions and clear it on recovery cancellation; retain the bounded retry schedule for short-lived connections.
- Preserve replacement credit waiters when immediate coroutine resumption shrinks the LAN send window. Re-arm ACK coalescing for newer written bytes after a pending ACK succeeds, without retrying failed submissions in a loop.
- Tolerate progressing encrypted LAN frames after secured readiness with a ten-second no-progress deadline and sixty-second absolute assembly cap. Partial headers and handshake frames retain ten seconds absolute; wire bytes, record authentication and socket write deadlines are unchanged.
- Retire failed authenticated DATA submissions through their BLE/LAN owner while preserving recoverable backpressure and native Bluetooth subscription error statuses.
- Bound unsubmitted media intents, coalesce continuous controls and show explicit pending/expiry feedback; uncertain commands never replay across connections.
- Allow environment-configured native pairing builds without `local.properties`, while retaining incremental input tracking for local tool overrides when present.
- Cap GATT fragment values at 512 bytes when MTU 517 would otherwise create invalid 514-byte writes, and refresh a stale descriptor handle within the existing single layout retry. Serialize session control issuance with receive/maintenance so concurrent DATA cannot issue a stale pending control on BLE or LAN. Coalesce concurrent BLE connection requests, recover saved setup on foreground return, and bound stale-locator rediscovery. Transfer leases survive channel replacement; BLE credits leave ingress headroom, admitted records finish across route changes, and prepared jobs retain checkpointed progress and completion receipts across restarts for 15 minutes. Publish terminal LAN state before retirement callbacks so paused work can request reconnection. Reduce routine checkpoint flushes and retain only silent service/background-offer notices. Show the active transfer route and log negotiated source limits and LAN failure categories. Wait for requested LAN setup for a bounded interval before falling back to a compatible Bluetooth offer, and measure transfer rates over a five-second window.
- Prefer negotiated LAN for transfers, bound traffic-triggered LAN attempts, and report receiver-confirmed progress with consistent speed sampling and stalled-rate refreshes.
- SMS reception uses the platform decoder for GSM/CDMA and framework multipart batches, with bounded broadcast completion. Live acknowledgements validate result and channel; expired queues and replies are retired, duplicate reply commits reuse bounded in-memory results, and provider paging preserves each source position and rejects oversized timestamp groups.
- A lost active connection no longer fails the batch or deletes its verified partial; streaming losses pause instead, and paused batches keep the transfer foreground service, LAN work lease and a secured BLE fallback lease so automatic LAN or explicit Bluetooth continuation can resume them.
- Continuing over Bluetooth no longer causes the BLE channel to connect and disconnect repeatedly, and the paused card offers Continue over Bluetooth on the receiving device as well as the sender.
- Selecting files or starting a send no longer retires a secured BLE channel: picker leases follow secured transports instead of the transfer's transiently selected channel, and a LAN attempt preserves existing transfer leases.
- A failed LAN demand now releases a waiting send to the best secured channel immediately. A requested LAN route gets a bounded rendezvous before a ready Bluetooth channel carries the offer, so transfers do not start on Bluetooth while Wi-Fi is still connecting.
- Feature traffic and playback demand no longer clear an explicit LAN Disconnect; manual reconnect or a preference change resumes automation.
- Snapshot blocked transfer senders before resuming capacity waiters, preventing startup capability exchange from spinning on the main thread when BLE remains busy.
- Settings collapses the background-timeout choices into one row (default Never) and renames the LAN toggle to Use local network automatically.

## [0.2.0] — development milestone

### Added

- **Find Device**:
  - Request and receive Find Device alerts with bounded alarm-stream ringing service that plays even in Silent/Vibrate mode.
  - Dedicated in-app dialog and high-priority notification with explicit "Stop ringing" action.
  - Localized `find_connected` status and peer-specific accessibility action labels (`find_peer_action` -> "Find %1$s").
  - Automatic 60-second alert timeout, audio-focus handling, and companion BLE background ownership.
- **Local File Transfer**:
  - Full bidirectional transfer controller and Compose UI (`TransferController`, `TransferView`, `TransferWire`).
  - 64-chunk cumulative credit flow control, sequential multi-file batch streaming, and incremental SHA-256 validation.
  - Storage Access Framework (SAF) document picker integration, exclusive partial staging, and checked non-overwriting renames.
  - High-priority heads-up transfer notifications with tap-to-open and Decline actions.
  - LAN throughput optimization: pre-allocated 2-MiB TCP send/receive socket buffers, decoupled record delivery via bounded queue, cached `DeviceIdentity` cryptographic verification, concurrent recipient ACKs over full-duplex TCP, and pipelined flow-control ACKs every 8 chunks.
- **Now Playing & Media Controls**:
  - Remote playback controls, player selector, and Features workspace over secured LAN/BLE.
  - Source-bound commands, atomic seek and elapsed previews, and LAN-only artwork fetching.
  - Silent media notifications with 90-second pause grace and background BLE lease.
  - Verified player volume and separately advertised Mac output volume controls.
- **Native Navigation & Appearance**:
  - Bottom navigation bar with Home, Devices, Features, and Settings destinations.
  - Branded compact aniCe top bar and System/Light/Dark theme selector with persistent state.
  - Dedicated About screen with installed version, project credits, source repository, and quiet support link (`ic_heart`).
- **Test & Conformance Coverage**:
  - 218 automated JVM unit tests with 0 failures and 0 skips.
  - Adversarial test coverage for LAN profile 3 bounds, cipher tampering rejection, buffer independence, exact CBOR sizing, and single-copy framing.

### Changed

- **Navigation & Layout**: Reworked phone navigation with branded compact Home, dedicated feature panels, fluid card rows, and isolated Devices view.
- **Device Management**: Grouped Bluetooth and LAN actions by connected peer in Devices, separated local identity from saved trust, and added clickable fingerprint disclosures.
- **Record Pipeline & Zero-Copy**: Reused AES-GCM provider ciphers and key specs per direction; encoded CBOR directly into exact-size buffers and eliminated intermediate byte copies during chunk framing.
- **Code Organization**: Grouped Now Playing under `features/nowplaying`, isolated connection owners under `infrastructure/connections`, and moved media dispatch into secured data handlers.
- **Code Hygiene**: Formatted `MediaController.kt` to idiomatic Kotlin by unpacking multi-statement lines, standardizing operator spacing, and removing semicolons without changing coroutine flow or logic.
- **Find Device Cleanup**: Removed dead `FindDeviceSetup` wrapper, removed stale import in `FeaturesScreen.kt`, and dropped unused `hasAvailablePeer` parameter and dead early return in `FindDeviceFeedback`.
- **Tooling & Prerequisites**: Documented persistent Cargo/Rustup and Android NDK paths for offline native JNI pairing rebuilds (arm64-v8a, armeabi-v7a, x86_64) with 16-KiB alignment checks.

### Fixed

- **Now Playing Playback**: Eliminated seekbar thumb jumps during drag gestures, reserved stable artwork dimensions to prevent layout shift, and retained controls across track metadata changes.
- **Media Controller**: Deduplicated playback state, coalesced notification updates, ignored output-only provider churn, and properly restored dismissed notifications.
- **Find Device Routing**: Avoided materializing candidate channels and full deadline lists during route resolution; preserved LAN preference with BLE fallback.
- **Transfer Publication**: Suffix duplicate destination file names atomically (`name (1).ext`), confirmed SAF provider renames, fell back to copying when folders reject hard links, and preserved verified partials on disk if finalization fails.
- **LAN Ingress**: Decoupled socket reads from delivery through bounded queues, sized read buffers to whole records, and released session mutexes before application delivery to allow concurrent full-duplex ACKs and prevent stalls.
- **Transfer Rates & Progress**: Calculated transfer speed using a bounded rolling sample window that decays promptly on stalls, marked unavailable rates explicitly, labeled progress for screen readers, and corrected notification counts.
- **LAN Profile 3 Negotiation**: Correctly negotiated domain-separated 256-KiB LAN records with 128-KiB chunks and up to 1 MiB credit while maintaining live native validation.
- **Connection Retention**: Retained active Android LAN sessions during temporary IPv6 address rotation when interface addresses remain valid, and kept Connect LAN visible when only Bluetooth is connected.
- **Keystore & Identity**: Reused Keystore provider instances while re-validating live aliases, public keys, and key protection on every operation to catch external deletions or replacements.
- **Transfer Lifecycle**: Enforced LAN preference with BLE fallback, exclusive partial staging, and deterministic timer releases so notification denial never halts approved foreground transfers.

## [0.1.0] — development milestone

### Added

- Opt-in physical connected-idle CPU test with channel continuity, encrypted-operation validation budgets and unchanged identity/trust journal assertions.
- Foreground LAN sessions with Wi-Fi-bound sockets, scoped IPv6, bounded NSD resolution and independent Bluetooth/local-network controls.
- Notification-free companion auto-connect on API 31+ in Debug and Release, with pinned saved setup, a device-level preference and Disconnect pause.
- Coordinated fresh EDHOC renewal before lifetime/record limits, with encrypted backpressure, Stop and key-reuse regressions.
- HELLO/ACK compatibility and encrypted PING/PONG in the shared session controller; legacy peers retain manual operation and unsupported background probes stop.
- Adversarial control tests for malformed encodings, ordering, deadlines, backpressure, transport failure and hard session lifetime.
- Native companion association/presence handling with pinned EDHOC authentication, explicit cleanup, API 31–36 dispatch and Debug-only bounded event logs.
- Trusted Mac Connect/Disconnect/Retry controls, native AES-GCM record channel and EDHOC/BLE ordering owner, foreground cleanup and shared v1/v2 GATT transport with bounded queues and submission deadlines.
- Native EDHOC method 0 / suite 5 handshake engine with active-trust pinning, bounded deterministic CBOR, DER/COSE signature conversion, and cancellation guards.
- Pairing: CameraX QR scanning and six-digit code entry with PAKE bootstrap, bounded GATT transport with automatic cache invalidation, mutual approval, atomic peer trust persistence, and local forgetting.
- Foreground service-filtered nearby BLE discovery with on-demand permissions and bounded candidate validation.
- Persistent P-256 device identity with Android Keystore signing, actual protection reporting, and backup-excluded metadata.
- Initial Android app with aniCe top bar, device list home, and system light/dark theme using the shared palette.

### Changed

- Cap nearby retry delays at 90 seconds after jitter, with saturation/reset and invalid-jitter regressions.
- Unify device summaries, compact neutral connection controls and inline transport details. Keep checks and Debug events collapsed; pairing returns to Home and starts fresh Bluetooth work.
- Make the accent automatic checkbox observable and resume saved setup inline. Disabling automatic ownership retains eligible foreground BLE as manual work; background/lock cleanup and hard limits remain.
- Add atomic 1–64-code-point phone-name editing, compact identity details with neutral confirmed-reset controls, full trusted fingerprints and native Back/close icons. Keys and trust stay unchanged.
- Expose the existing 15-second LAN browse in progress text; preserve authenticated candidate selection and manual retry policy.
- Replace BLE/LAN maintenance polling and idle TCP read timeouts with cancellable deadline waits; use elapsed realtime for authentication, record and fragment deadlines.
- Retire both session owners from identity reset and trust-store revocation/replacement, including mutations outside presentation callbacks.
- Update Android code structure tree, test inventory, and manual LAN documentation in README.
- Load existing identity state without a signing challenge; retain creation/reset proof and validate the active journal binding and requested signature before return.
- Add file-purpose summaries to Android sources, tests, resources, manifest and build configuration.
- Document shared session controller architecture, companion device lifecycle boundaries, and native API paths in docs/BACKGROUND_CONNECTIONS.md.
- Display eight-hex-digit fingerprint prefix instead of placeholder text; complete semantic color tokens using DESIGN.md palette.
- Document session security and lifecycle invariants inline: trust revalidation, nonce ownership, readiness, bounded fragmentation, submission semantics and best-effort secret cleanup.
- Record native GATT write status and session mode in transport diagnostics without recording payloads or keys.
- Extract app shell and device-identity screen/state from MainActivity into lifecycle ViewModels.

### Fixed

- Keep BLE and LAN connected when opening discovery; only Scan suspends/retires Bluetooth, and completion restores eligible automatic work. Preserve LAN across setup navigation; device-level Disconnect, final activity stop and screen lock still retire it.
- LAN network-change and Disconnect callbacks retire their owner instead of cancelling only the callback coroutine; stale callbacks cannot close a newer attempt.
- Retire controller state and transport on authenticated Mac closure, manual disconnect and renewal requiring manual reconnection; explicitly qualify cleanup inside coroutine receivers and publish terminal feedback before retry observation.
- Restore companion ownership on same-instance rebind without presence replay and reject stale unbound callbacks.
- Read private Cargo, Rustup and NDK paths during native pairing builds; preserve explicit environment overrides.
- Cancel retired Resume results and lookup failures before they can overwrite Stop or newer setup.
- Scope automatic setup and reset to the displayed Mac; retire the previous association on explicit replacement.
- Restore native companion ownership after pause/process rebinding and observe background session/radio changes independently of Compose presentation.
- Normalize companion association addresses for native Bluetooth lookup and identify failed setup stages; collapse test diagnostics behind an explicit disclosure.
- Distinguish authenticated Mac closure and idle/lifetime limits from trust failure; serialize session health checks with incoming close processing.
- Show pairing completion and saved trust without placeholder text.
- End pairing promptly on authenticated Mac cancellation, clear temporary channel state, and show cancellation recovery message.

The foundation uses development version `0.0.0-dev` (code `1`), targets Android 16 (API 36), and has a provisional Android 10 (API 29) minimum.

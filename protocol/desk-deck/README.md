# Mac Desk Deck v1–v7

Mac Desk Deck carries Mac telemetry and explicit controls in existing authenticated DATA while the Android panel is foreground. V2 adds renewable subscriptions, memory and power readings, and approved app shortcuts. V3 refines memory readings; v4 adds a Mac-local Do Not Disturb action; v5 adds the Mac output picker. V6 adds direct screenshots and Screen Recording permission status. V7 adds live area-selection state to the existing sample. Older versions retain their original fields and bounds. Envelopes are limited to 512 bytes in v1 and 3,800 bytes in v2–v7.

The Mac advertises supported versions highest first when a secured channel becomes available. Android subscribes at the highest mutually supported version with a fresh random UUID. The Mac sends an initial snapshot; CPU is `-1` until a second Mach counter reading establishes a baseline. Periodic samples run once per second; local state changes can trigger an additional sample. Android renews v2 and newer subscriptions every five seconds; the Mac stops sampling after fifteen seconds without renewal. Stopping the panel, backgrounding, channel retirement, or trust change ends the subscription. Commands are never replayed after a channel or subscription change.

## Envelope and messages

The deterministic CBOR envelope is `["aniCe desk deck", version, kind, fields]`.

| Kind | Direction | Version | Fields |
| --- | --- | --- | --- |
| 1 capability | Mac → Android | 1–7 | `[actionMask]` |
| 2 subscribe | Android → Mac | 1–7 | `[subscription]` |
| 3 sample | Mac → Android | 1 | See `v1-sample` in CDDL |
| 3 sample | Mac → Android | 2 | `[subscription, sequence, cpuPercent, activeBytes, wiredBytes, compressedBytes, physicalBytes, thermalState, actionMask, outputSupported, outputTarget, outputRevision, outputLevel, microphoneSupported, microphoneTarget, microphoneRevision, microphoneMuted, powerState, powerPercent, powerSource]` |
| 3 sample | Mac → Android | 3 | V2 sample fields followed by `[appBytes, cachedBytes, freeBytes, swapBytes]` |
| 3 sample | Mac → Android | 4 | V3 sample fields with the v4 action mask |
| 3 sample | Mac → Android | 5 | V3 sample fields with v5 action mask and selected output ID |
| 3 sample | Mac → Android | 6–7 | V5 sample fields with the negotiated version's action mask |
| 4 command | Android → Mac | 1–7 | `[subscription, commandID, action, target, revision, value]` |
| 5 result | Mac → Android | 1–7 | `[subscription, commandID, result]` |
| 6 stop | Android → Mac | 1–7 | `[subscription]` |
| 7 renew | Android → Mac | 2–7 | `[subscription]` |
| 8 catalog request | Android → Mac | 2–7 | `[subscription, page]` |
| 9 catalog page | Mac → Android | 2–7 | `[subscription, page, pageCount, catalogRevision, [[shortcutID, name]…]]` |
| 10 catalog changed | Mac → Android | 2–7 | `[subscription, catalogRevision]` |
| 11 output catalog request | Android → Mac | 5–7 | `[subscription, page]` |
| 12 output catalog page | Mac → Android | 5–7 | `[subscription, page, pageCount, catalogRevision, [[outputID, name]…]]` |
| 13 output catalog changed | Mac → Android | 5–7 | `[subscription, catalogRevision]` |

V3 appends `[appBytes, cachedBytes, freeBytes, swapBytes]` to the v2 sample. V4 keeps the v3 layout and adds the Do Not Disturb action bit. V5 appends the selected output's opaque ID, or an empty string when unavailable. V6 and v7 keep the v5 sample layout. Both use a `0..255` capability mask; only v7 samples allow `0..511`. Commands, results, renewal, and catalogs use the subscription version. For compatibility with older Mac builds, Android also accepts v5 kinds 12 and 13 on the same authenticated v6/v7 subscription; the fields are identical and all page and revision checks still apply.

Each v2 catalog page has at most eight entries. A catalog has at most 32 apps and four pages. Names are nonempty, control-free UTF-8 text no longer than 80 UTF-16 code units. IDs and revisions are canonical lowercase UUIDs. After an approval changes, the Mac sends kind 10 with the new revision. Android discards partial pages and requests page zero for that revision; pages from a different revision are ignored. A command using a previous revision cannot launch a revoked entry.

Each v5 output catalog page has at most eight entries, with at most 32 outputs and four pages. Output IDs are opaque UUIDs scoped to the Mac process; they do not expose CoreAudio device UIDs. Names use the same text bounds as app shortcuts. Device-list changes invalidate the revision and send kind 13; Android reloads the catalog. Output action `10` carries the selected output ID and current output-catalog revision. The Mac resolves the current device by UID immediately before setting the default and rejects a removed device or stale revision.

## Samples and power values

`cpuPercent` is `-1` when the first or native CPU sample is unavailable; otherwise it is `0..100`. V1 memory is used physical-memory bytes and total. V2 reports active, wired, compressed and total physical-memory bytes; its historical sum of the first three is not Activity Monitor’s Memory Used. V3 retains those raw categories and adds app memory (anonymous pages minus purgeable pages), cached files (file-backed plus purgeable pages), free pages, and swap usage. Used memory is physical − free − cached; cache is separate and swap is disk usage. App + wired + compressed may leave an additional resident remainder, which clients show separately rather than silently omitting it. Each resident category must fit physical memory; cached + free cannot exceed physical memory, and app + wired + compressed cannot exceed used memory. The four added fields are all `-1` if native memory statistics are unavailable; swap alone may be `-1` if its native query fails. Values are bytes; clients may display GiB. Native counters are sampled together, but tools with different intervals need not match at every instant. `thermalState` is the macOS thermal-pressure state: nominal `0`, fair `1`, serious `2`, critical `3`. It is not a temperature reading.

V2 `powerState` values are unavailable `0`, no battery `1`, on battery `2`, charging `3`, fully charged `4`, and plugged in but not charging `5`. `powerPercent` is `-1` when unavailable or no battery is present; otherwise it is `0..100`. `powerSource` is unavailable `0`, battery `1`, AC `2`, or UPS `3`.

Unsupported output controls use `supported=false`, empty target and revision strings, and level `-1`. Microphone support is a separate boolean and identity pair. V1 retains its historical brightness fields for compatibility; v2 does not advertise brightness.

## Commands and approval

`actionMask` bit 0 is Lock Mac, bits 1–2 are legacy Blender and Terminal launches, and bit 3 is the native Screenshot toolbar. Bit 4 is the configured Do Not Disturb Shortcut; bit 5 is output switching. Bit 6 (`64`) advertises direct screenshot support; bit 7 (`128`) indicates Screen Recording access for full-screen capture. In v7 samples only, bit 8 (`256`) reports an active crosshair on the owning subscription. Output-volume and microphone support are reported separately in each sample.

Action codes are lock `1`, set microphone mute `2`, launch Blender `3` (v1 only), launch Terminal `4` (v1 only), Screenshot toolbar `5`, set output volume `6`, brightness `7` (v1 only), and launch an approved app `8` (v2+). V4 adds the approved Do Not Disturb Shortcut `9` (empty target/revision, value `-1`). V5 adds set default output `10` (output ID, catalog revision, value `-1`). V6 and v7 use the same direct screenshot action `11`:

| Target | Revision | Value | Result and effect |
| --- | --- | --- | --- |
| `full` | `default` or `clipboard` | `0`, `3`, or `5` seconds | Runs `/usr/sbin/screencapture -T <delay>` with `-p` or `-c`; waits for exit, bounded to the delay plus eight seconds after launch. Returns `0`, `2`, `3`, `6`, or `7`. |
| `selection` | `default` or `clipboard` | `0` | Runs `/usr/sbin/screencapture -i -s` with `-p` or `-c`. `0` acknowledges an active crosshair, without confirming an image was saved. A superseded or already ended start returns `1`; other failures use `2`, `6`, or `7`. |
| `cancel` | `""` | `-1` | Requests termination of the owning subscription's crosshair. Returns `0` when termination was requested or `5` when that subscription owns no active selection. |

One selection owns the Mac capture process at a time. The subscription remains active while Android shows its trackpad overlay. Stop, lease expiry, and channel retirement cancel the owned selection; the Mac also ends it after 180 seconds. For v7, the Mac publishes an updated sample promptly on local exit, accepted cancellation, or that timeout if the subscription is still live. The phone uses the latest ordered v7 sample as the authority for opening or closing the overlay, regardless of when the command reply arrives. V6 peers keep direct capture and cancel with the original sample mask; the phone uses the Mac's mouse or trackpad for v6 area selection.

V2 app launch carries the opaque approved `shortcutID` in `target`, the current catalog revision in `revision`, and value `-1`; it never carries a filesystem path, shell command, script, or URL. The Mac resolves the current locally approved bundle and verifies its bundle identifier, path, and resource identity immediately before launch. The Shortcut action similarly uses only the locally selected Shortcut identifier; the phone cannot choose an arbitrary Shortcut or supply executable content.

Microphone and volume commands require a current nonempty hardware target and revision. Volume levels are integers `0..100`; microphone value `0` unmutes and `1` mutes. Lock (`action = 1`) and legacy screenshot toolbar (`action = 5`) require empty target/revision and value `-1`. Commands use increasing IDs within one subscription and are not accepted twice. Results are applied `0`, stale `1`, unsupported `2`, permission-needed `3`, denied `4`, unavailable `5`, busy `6`, or failed `7`. A submitted request without a result remains unconfirmed; clients must not replay it automatically.

Because action `9` toggles Focus, Android tells the user to check the current Focus state before retrying when the Shortcut result is unconfirmed or failed. It never replays the toggle automatically.

For action `9`, result `0` means the selected Shortcut command finished successfully. It does not assert that macOS Focus changed to the intended state.

## Platform behavior

- CPU and memory use Mach host statistics; thermal pressure uses `ProcessInfo.thermalState`. The supported APIs used here do not provide a temperature in degrees.
- Output volume reuses the existing native default-output implementation and is available only for a settable output device.
- Output selection uses public Core Audio enumeration and the system default-output property. The Mac observes device-list and default-output changes only while a v5 Desk Deck subscriber is active; a switch is acknowledged after the default device reports the selected UID.
- Microphone mute is available only when the current default input exposes a writable CoreAudio mute property. It is a system-device mute, not a hardware kill switch, and apps may use another input.
- Lock uses the public Control–Command–Q event sequence and requires Mac Event Posting permission. The action is advertised only when permission is available; an acknowledgement reports that the lock was requested.
- Do Not Disturb uses one dedicated Shortcut selected in Mac Settings → Do Not Disturb. The selection is shared with trusted phones and can be removed there. The action runs through the macOS Shortcuts command-line interface with the permissions granted to Shortcuts. A successful command result does not verify the resulting Focus state.
- Screenshot toolbar (`action = 5`) opens the native macOS Screenshot application. Direct screenshot (`action = 11`) runs `/usr/sbin/screencapture` with allowlisted flags for full-screen capture (requiring Screen Recording permission) or interactive crosshair area selection; images stay on the Mac and are not sent to the phone.
- App shortcuts are approved per trusted phone in Mac Settings → Desk Deck. Terminal and Blender are offered when installed. Replaced or removed apps fail identity checks and cannot be launched by stale catalog entries.
- Brightness remains unsupported. aniCe does not use a private display API or helper tool for it.

## Device power

Phone power is a separate shared capability in [`device-power`](../device-power/README.md). It uses only the already authenticated DATA channel and does not keep a connection alive. Mac Desk Deck v2 carries Mac power to the phone; the separate capability carries phone power to existing Mac device-status surfaces, including the menu-bar companion.

## CDDL

See [`desk-deck.cddl`](desk-deck.cddl) and [`../device-power/device-power.cddl`](../device-power/device-power.cddl) for exact bounded shapes. Cross-platform codec fixtures are in [`test-vectors/desk-deck-vectors.json`](../test-vectors/desk-deck-vectors.json) and [`test-vectors/device-power-vectors.json`](../test-vectors/device-power-vectors.json).

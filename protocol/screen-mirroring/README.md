<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Defines opt-in Android-to-Mac H.264 screen mirroring inside authenticated LAN profile 4 DATA. -->
# Screen Mirroring v1 — Android → Mac

Screen Mirroring streams a live SDR H.264 view of an Android display to a paired Mac viewer over the existing authenticated LAN DATA channel. It adds no pairing, trust, or network stack.

Its separate `"aniCe screen mirroring"` envelope tag isolates mirroring control and video frames from Audio Sharing, Phone Audio, File Transfer, and other LAN features. See [screen-mirroring.cddl](screen-mirroring.cddl).

## Transport and Record Bounds

- Requires an authenticated LAN session negotiated at **profile 4** (`524,416`-byte max DATA record) and mutual capability advertisement.
- Every message is canonical CBOR: `["aniCe screen mirroring", 1, kind, fields]`.
- Control, configuration, feedback, and stop messages (kinds `0..4`, `6`, `7`) are at most **`4,000` bytes** encoded so they remain interactive in `SessionDataAdmission`.
- Video `frame` messages (kind `5`) carry one complete H.264 access unit in 4-byte big-endian length-prefixed AVCC NALU format (no B-frames) and are at most **`262,144` bytes** (`256 KiB`) encoded, with `payload` in `1..261,888` bytes.
- Every `uuid` is a canonical lowercase UUIDv4. Video dimensions (`width`, `height`, `max-long-edge`) are even integers; `rotation` is `0`, `90`, `180`, or `270`.

## Message Kinds

| Kind | Direction | Fields | Max Encoded Size |
| --- | --- | --- | --- |
| `0` capability | Either | `[maxLongEdge, maxFps, maxFrameBytes, enabled]` | `4,000` B |
| `1` invite | Mac → Android | `[streamId, maxLongEdge, maxFps]` | `4,000` B |
| `2` start | Android → Mac | `[streamId, codec: 1, width, height, rotation, maxFps]` | `4,000` B |
| `3` start-result | Mac → Android | `[streamId, result: 0..9]` | `4,000` B |
| `4` codec-config | Android → Mac | `[streamId, generation, width, height, rotation, sps, pps]` | `4,000` B |
| `5` frame | Android → Mac | `[streamId, generation, sequence, ptsUs, flags: 0..3, payload]` | `262,144` B |
| `6` feedback | Mac → Android | `[streamId, generation, ackSequence, flags: 0..3]` | `4,000` B |
| `7` stop | Either | `[streamId, reason: 0..8]` | `4,000` B |

### Codec, Flags, Result, and Stop Codes

- `codec`: `1` = H.264 AVC SDR (BT.709, `KEY_MAX_B_FRAMES = 0`).
- `frame.flags`: bit `0` (`1`) = `KEYFRAME` (IDR), bit `1` (`2`) = `DISCONTINUITY`.
- `feedback.flags`: bit `0` (`1`) = `REQUEST_IDR`, bit `1` (`2`) = `CONGESTED`.
- `start-result.result`:
  - `0` = `ready`, `1` = `disabled`, `2` = `busy`, `3` = `unsupported-format`, `4` = `blocked-startup`, `5` = `consent-denied`, `6` = `unavailable-display`, `7` = `decoder-setup`, `8` = `native-failure`, `9` = `timeout`.
- `stop.reason`:
  - `0` = `user-stop` / `consent-withdrawn` (including `MediaProjection` revocation), `1` = `peer-disconnected`, `2` = `busy-conflict`, `3` = `encoder-failure`, `4` = `decoder-failure`, `5` = `timeout`, `6` = `window-closed`, `7` = `sleep-or-quit`, `8` = `protocol-error`.

## Consent, Ownership, and Coexistence

- Android capture always requires an explicit local user action and a single-use native `MediaProjection` grant bound to the full peer credential, channel instance, and `streamId`. A Mac `invite` may present a local prompt on Android, never auto-start capture.
- Grants are never persisted or replayed across process restarts, reconnects, or channel replacement.
- `MediaProjection` ownership is mutually exclusive with standalone Phone Audio (`FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION`); Mac-to-phone Audio Sharing may coexist with video-only mirroring.
- `codec-config` advances `generation` on initial start, rotation/resize reconfiguration, fallback profile switch, and post-renewal rebuild. Stale `frame` or `feedback` messages for retired generations or streams are ignored.
- Android bounds unacknowledged in-flight video to at most `4` frames and `384 KiB` (plus up to `2` queued unsent frames), drops obsolete P-frames before sealing, and emits a fresh IDR on `REQUEST_IDR` or after discontinuity.
- Retained-socket LAN renewal pauses frame forwarding, flushes obsolete unsent frames, and resumes the active session with a fresh `codec-config` and IDR after verifying `MediaProjection` and viewer ownership.

## Optional phone audio

Audio uses the separate `"aniCe screen mirroring audio"` tag so video-only v1 peers can ignore it. It stays on the same authenticated LAN channel and shares the existing mirroring stream ID and projection. Each canonical CBOR v1 record is at most `4,000` bytes.

| Kind | Direction | Fields |
| --- | --- | --- |
| `8` audio-capability | Mac → Android | `[enabled]` |
| `9` audio-state | Android → Mac | `[streamId, available]` |
| `10` audio-packet | Android → Mac | `[streamId, generation, ptsUs, pcm]` |

- The phone offers audio only after receiving enabled audio capability, explicit local audio selection (default on), Android playback-capture permission and approval of the same mirroring `MediaProjection`. It sends no microphone, call, or opted-out app audio. The Mac enables playback automatically when `audio-state` reports `available = true` (unless another audio session is active), with a local speaker button in the viewer to mute or unmute. The phone is not muted.
- The phone sends `audio-state` true on a live accepted stream before any audio packets and false if audio capture becomes unavailable. It never sends audio for an unaccepted or video-only stream. Loss of audio support returns the current session to video only.
- Audio is fixed 48-kHz stereo little-endian PCM16, 960 sample frames (20 ms) per packet. `ptsUs` advances monotonically by `20_000` µs per captured packet (`sequence * 20_000`) within the stream. The receiver ignores packets from obsolete generations, drops duplicates, and flushes queued output on codec reconfiguration or LAN renewal.
- Android reuses the Phone Audio send window (three unsent packets in foreground or six in background), drops backpressured audio rather than accumulating stale delay, drains queued audio strictly before queued video frames, and caps concurrent in-flight video while audio is active. Mac decodes live video frames off the receive path, acknowledges after decode completion, and plays accepted PCM through `AVAudioEngine` / `AVAudioPlayerNode` without delaying video presentation.
- Standalone Phone Audio remains mutually exclusive with Screen Mirroring. Mirroring with phone audio also excludes Mac-to-phone Audio Sharing to avoid a feedback loop. Video-only mirroring can coexist with Mac-to-phone Audio Sharing.

## Optional remote `scrcpy` trigger (Android → Mac)

When a Mac user opts into **Advanced (`scrcpy`)** and has an authorized USB or Wireless ADB connection to the same paired phone, Android can query readiness and launch or stop the Mac's native `scrcpy` window using the separate `"aniCe remote scrcpy"` tag over **any authenticated channel** (Bluetooth or LAN). Each canonical CBOR v1 record is at most `1,024` bytes.

| Kind | Direction | Fields |
| --- | --- | --- |
| `0` capability | Mac → Android | `[enabled]` |
| `1` query | Android → Mac | `[deviceModel]` |
| `2` status | Mac → Android | `[state: 0..4, transport: 0..2, detail, ? availableTransports: 0..3]` |
| `3` command | Android → Mac | `[action: 0..1, deviceModel, ? preferredTransport: 0..2]` |

- `state`: `0` = `disabled` (Mac Advanced disabled or `scrcpy` not installed), `1` = `unavailable` (`scrcpy` installed on Mac, waiting for authorized USB/Wireless ADB for this phone), `2` = `ready`, `3` = `running`, `4` = `error`.
- `transport`: `0` = `none`, `1` = `usb`, `2` = `wireless`.
- `availableTransports`: optional bitmask (`1` = USB ready, `2` = Wireless ready, `3` = both ready).
- `action`: `0` = `stop`, `1` = `start`.
- `preferredTransport`: optional `0` = auto, `1` = USB, `2` = Wireless.
- Mac never spawns `adb` during capability advertisement; ADB probing happens only on demand when Android queries or issues a command while Mac's opt-in Advanced workspace is enabled.
- Mac matches `deviceModel` (normalized alphanumerically against `adb devices -l` `model:`) so a phone can only start or stop `scrcpy` for itself, honoring `preferredTransport` when specified and preferring USB over Wireless by default.

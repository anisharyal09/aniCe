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
- Android bounds unacknowledged in-flight video to at most `3` frames and `256 KiB` (plus at most `1` queued unsent frame), drops obsolete P-frames before sealing, and emits a fresh IDR on `REQUEST_IDR` or after discontinuity.
- Retained-socket LAN renewal pauses frame forwarding, flushes obsolete unsent frames, and resumes the active session with a fresh `codec-config` and IDR after verifying `MediaProjection` and viewer ownership.

## Optional phone audio

Audio uses the separate `"aniCe screen mirroring audio"` tag so video-only v1 peers can ignore it. It stays on the same authenticated LAN channel and shares the existing mirroring stream ID and projection. Each canonical CBOR v1 record is at most `4,000` bytes.

| Kind | Direction | Fields |
| --- | --- | --- |
| `8` audio-capability | Mac → Android | `[enabled]` |
| `9` audio-state | Android → Mac | `[streamId, available]` |
| `10` audio-packet | Android → Mac | `[streamId, generation, ptsUs, pcm]` |

- The phone offers audio only after receiving enabled audio capability, explicit local audio selection, Android playback-capture permission and approval of the same mirroring `MediaProjection`. It sends no microphone, call, or opted-out app audio. The Mac starts muted; audible playback requires a local action in the viewer. The phone is not muted.
- The phone sends `audio-state` true on a live accepted stream before any audio packets and false if audio capture becomes unavailable. It never sends audio for an unaccepted or video-only stream. Loss of audio support returns the current session to video only.
- Audio is fixed 48-kHz stereo little-endian PCM16, 960 sample frames (20 ms) per packet. `ptsUs` is the first sample's `CLOCK_MONOTONIC` time in microseconds; video `ptsUs` is on the same Android clock when audio is offered. Audio timestamps advance strictly within each codec generation. The receiver ignores packets from obsolete generations, drops late audio rather than replaying it, and flushes obsolete playback when the video generation changes or LAN renews.
- Android keeps at most three unsent audio packets in addition to the existing serialized media send. It drops obsolete unsealed PCM and alternates eligible audio and video submissions when both are waiting. New generations start audio no earlier than their first eligible keyframe. The Mac limits queued media to a short playout window and re-anchors on sustained timing changes instead of accumulating delay.
- Standalone Phone Audio remains mutually exclusive with Screen Mirroring. Mirroring with phone audio also excludes Mac-to-phone Audio Sharing to avoid a feedback loop. Video-only mirroring can coexist with Mac-to-phone Audio Sharing.

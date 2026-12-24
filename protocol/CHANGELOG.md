# Protocol changelog

Shared contract changes and compatibility implications, grouped by application version. Protocol contracts remain independently versioned. See the [root changelog](../CHANGELOG.md) for product changes.

## [Unreleased]

### Added

- Define [Guest LAN Sessions v1](lan/GUEST_LAN.md) with two-port `0x10`/`0x04` boundary separation, `anice:guest:1:` QR URI, `_anice-guest._tcp` (`v=1`) PIN discovery, six-domain guest cryptographic separation without type-13 receipts, symmetric `+300 s / 15 s-stall` TTL drain, and independent fixtures in `protocol/test-vectors/lan/guest-lan-vectors.json`.

## [v1.2.0]

Protocol updates for `1.2.0`.

### Added

- Define [Screen Mirroring v1](screen-mirroring/README.md) for bounded H.264 video, capture consent, feedback and retained-channel renewal over authenticated LAN profile 4.
- Add optional `"aniCe remote scrcpy"` v1 envelopes (including optional `available-transports` status bitmask and `preferred-transport` command field) to [Screen Mirroring](screen-mirroring/README.md) so an Android phone can query readiness and start/stop Mac's opt-in `scrcpy` window over Bluetooth or LAN when USB or Wireless ADB is ready.
- Add an optional PCM track to Screen Mirroring with a separate envelope tag for compatibility with video-only builds.

### Fixed

- Document the `2^32` 16-byte AES-256-GCM directional block ceiling and 1,024-full-record renewal reserve in the session and LAN transfer profile contracts.

## [v1.1.0]

Protocol updates for `1.1.0`.

### Fixed

- Document phone compatibility with v5 audio-output replies from older Macs during a v6 or v7 Desk Deck subscription.

## [v1.0.0]

Protocol updates for `1.0.0`.

### Added

- Define [Mac Desk Deck v6](desk-deck/README.md) with `action = 11` (`full`, `selection`, `cancel`) and `actionMask` bits `6` and `7` for direct capture and Screen Recording permission advertisement, keeping the v5 sample shape and v1–v5 compatibility.
- Define Desk Deck v7 with live selection state in sample bit `8`, keeping the v6 command format and v1–v6 sample bounds.
- Define [Audio Sharing v1](audio-sharing/README.md) for Mac-to-Android
  playback with stream-bound Start/Ready/Stop, playback health reports, and
  bounded PCM over authenticated LAN DATA.
- Define [Phone Audio v1](audio-sharing/PHONE_AUDIO.md) for Android playback
  capture, with a separate envelope, one-time consent, and one active
  direction at a time.

### Changed

- Confirm Mac Core Bluetooth advertising before acknowledging Companion Setup v1 within the two-second budget, and document the Android BLE service-UUID scan filter with pinned-address verification on approval.
- Keep a pending Phone Audio consent request bound to its original channel across Android activity recreation.
- Document verified Android speaker fallback, adaptive buffering, and
  transfer pacing without changing wire bytes.
- Document bounded background sending and Mac render queues. Retained LAN
  renewal preserves the stream and clears stale audio.

## [v0.9.0-beta.4]

Protocol updates for `0.9.0-beta.4`.

### Added

- Define capability-gated Foreground companion setup v1 over secured BLE DATA: sixty-second generic advertising, current-credential/channel/locator scoping, native single-device approval and cancellation fences; no new trust or bonding.
- Define Device Names v1 capability-gated revision/name reports over existing secured DATA, with no identity credential changes, connection leases or transmitted aliases.
- Define provisional method-3 committed P-256 numeric comparison, uniform six-digit derivation, salted identity openings after mutual confirmation and existing trust receipts; add independent shared vectors and optional discovery flag `0x0001`. Older journal readers cannot load method-3 evidence; QR/PIN wire formats remain unchanged.
- Document nearby discovery lifetime, foreground ownership, generic prompts, RSSI policy and manual fallback for the provisional SAS profile.
- Add ignorable rendezvous-v2 user-demand state 5 for bounded file-action recovery after transport-only Disconnect; v1 peers keep ordinary state 4 behavior.
- Define ignorable Connection Pause v1 DATA notices for bounded pre-teardown peer presentation, with independent shared fixtures and no remote preference mutation.
- Define backward-compatible LAN rendezvous v2 direct IPv4 locators and LAN renewal v1 authenticated drain barriers, retaining frame profiles, fresh-session cryptography and legacy expiry.

### Changed

- Verify every fixture generator configuration, including SAS, notification, Phone-to-Mac and LAN profile 4; run independent crypto-oracle regressions with patched CBOR tooling. Correct schema-invalid SAS sample identities and their derived vectors; all other fixture bytes and cryptographic parameters remain unchanged.
- Correct the contract index, optional caller-ID description and PAKE bridge's 64-byte SHA-512 session-key documentation; retain native 32-byte HKDF bootstrap.
- Require the same authenticated single-Mac companion enrollment for all pairing methods and explicit Auto connect; older peers keep manual connections.
- Bound native post-SAS locator handoff and pre-authentication profile waits, require current-subscription retirement and clarify first-launch permission behavior.
- Define LAN-specific ten-second PING/PONG budgets, generation-scoped peer-state verification and elapsed background-idle deadlines; session control bytes and BLE liveness remain unchanged.
- Distinguish attempt cancellation from a Disconnect pause, require immediate closure of unfinished pause admission and exclude pause metadata from automatic LAN demand.
- Distinguish aniCe's legacy multicast lock from native NSD multicast ownership; wire bytes and discovery budgets are unchanged.
- Clarify direct-first manual candidate selection, authenticated locator trust boundaries, companion-media LAN ownership and retained-socket renewal in protocol indexes and ADR references.
- Exclude bounded negotiated LAN maintenance from transfer transport waits while preserving fixed offer, recovery and security deadlines.

### Fixed

- Clarify separate bounded companion capability/ack waits and capacity-driven pre-seal retries without changing wire bytes or replaying submitted requests.
- Clarify same-attempt comparison presentation and stop anonymous availability during occupied pairing admission or cooldown without changing SAS wire bytes.

## [v0.9.0-beta.3]

Protocol updates accompanying v0.9.0-beta.3.

### Added

- Add bounded kind 9 Android source-app PNG records, preserving the existing notification record and unknown-kind compatibility behavior.
- Define Notification Mirroring v1 inside authenticated DATA, with bounded selected-app updates, optional incoming-call notifications, high-water snapshots, revision-bound actions, dismissal sync and shared positive/negative CBOR fixtures.
- Define Desk Deck v5 output selection, with a bounded revisioned catalog and opaque device IDs.
- Define a Desk Deck v4 action for a locally selected Do Not Disturb Shortcut while preserving v1–v3 message shapes.
- Add Desk Deck v2 catalog revision announcements so an open phone panel reloads approved apps after Mac-side edits.
- Define Mac Desk Deck v2 with backward-compatible v1 support, richer memory and Mac power samples, five-second subscription renewal and fifteen-second expiry, bounded paged app catalogs and opaque approved-app launch IDs.
- Define Device Power v1 for phone charging state and percentage on existing Mac device surfaces over secured DATA, without opening or renewing a connection lease.
- Add shared positive and negative Desk Deck and Device Power wire fixtures.
- Define Phone-to-Mac input v1 over authenticated BLE DATA, with phone-started sessions gated by Mac Event Posting, Unicode text separate from key transitions, bounded motion coalescing, fail-safe release and Mac-to-phone session-ended notices.
- Define Classic HID keyboard, restricted Back/Home consumer and mouse reports; retain a neutral ninth keyboard byte for cached composite-descriptor compatibility and eight-byte boot keyboard payloads.
- Extend Clipboard v1 with an explicit open-link begin mode and a Mac capability message; retain the existing bounded fragments, result cache and cross-transport retry.

### Changed

- Clarify transfer status channel/job binding, bounded notification revision retention and current profile-4 benchmark selection; wire layouts and cryptographic parameters are unchanged.
- Align the protocol index with LAN revision 3, Desk Deck v5 and the native BLE transfer window; wire formats and negotiated limits are unchanged.
- Extend Device Power v1 publication to Mac while retaining the existing wire shape and older-peer behavior.
- Document the optional connection-check reply and compatibility with older peers.
- Document synthetic SIM call records and revision-bound Telecom actions; the v1 wire shape is unchanged.
- Document the LAN-only delivery rule for additive source-icon records and supported incoming call detection.
- Enable incoming-call mirroring by default while preserving saved choices; Notification Access remains required.
- Limit DND state events to phone-to-Mac over existing secured DATA; keep the v1 envelope unchanged.
- Specify that Desk Deck DND action success means the selected Shortcut command finished, not that Focus state was read back.
- Add LAN revision 3/profile 4 and transfer capability 4 for 512-KiB chunks with an eight-chunk maximum window; retain legacy Android LAN profiles and standard/BLE bounds.

### Fixed

- Add negotiated Desk Deck v3 memory fields while preserving v1/v2 sample formats.
- Reject stale v2 app-catalog revisions and obsolete Desk Deck messages; allow unknown battery percentages without manufacturing values.
- Reconcile background LAN eligibility with companion media leases and configured idle timeout; clarify uncertain SMS duplicate protection when one transport retires.
- Carry the existing snapshot artwork hash over BLE as well as LAN; keep decoded artwork only for the current recording/subscription and keep image chunks LAN-only.

## [v0.3.0] — development milestone

### Added

- SMS Relay v3 defines deterministic CBOR capability negotiation, cursor-paginated conversations and history, acknowledged live message streams, multipart replies, phone-side search, active-SIM discovery and per-message subscription attribution inside authenticated DATA. Bodies are bounded to 24,576 UTF-8 bytes in up to eight fragments; records remain within 4,000 bytes and page limits are advertised per link. Composite cursors use byte-wise identifier ordering and terminal `(0, "")` pairs; incomplete provider reads and oversized timestamp groups do not advance them. Live events retry within their ten-minute pending lifetime, duplicate reply results are bounded, and `sendResult.dateMillis` carries the provider send time or phone send-queue time. Both applications must support v3 to exchange SMS.
- Clipboard v1 deterministic CBOR capabilities, receive settings, bounded text assembly, ordered item identities, terminal deduplication and one safe cross-transport retry, with independent positive/negative fixtures.
- Activated the reserved Local File Transfer `resume` (10) and `status` (11) messages for in-memory pause/resume after a channel change. Either side can initiate a resume: the sender proposes its acknowledged offset, or the receiver proposes the prefix it retains when the user explicitly continues over Bluetooth; the receiving side validates the offset and prefix hash and answers with states 0–4. A live LAN that becomes capable during a BLE stream runs the same handshake and upgrades the active stream in place. The verified partial is retained for 15 minutes and a resume at the final length replays the verified file result. CDDL, framing, bounds and fixture bytes are unchanged.
- Defined automatic LAN rendezvous v1, with demand from ordinary BLE feature traffic and explicit file selection, over authenticated BLE DATA without changing existing LAN framing or session profiles.

### Changed

- Document overlapping Android LAN discovery, serial resolution and endpoint authentication under the existing 15-second browse and 90-second connection bounds; framing and authentication contracts are unchanged.
- Add LAN-only transfer capability 3 for 262,016-byte chunks within the existing 262,144-byte authenticated DATA record; advertise a capability-2 baseline first so older peers retain support, with standard/BLE limits unchanged.
- Documented Android explicit tile focus and bounded process-local clipboard previews/Copy on both platforms as native behavior using existing clipboard messages.
- Clarified that optional device-local clipboard history is separate from process-local delivery state and shares native observation without changing wire messages.

### Fixed

- Tolerate progressing encrypted LAN frames after secured readiness with a ten-second no-progress deadline and sixty-second absolute assembly cap. Partial headers and handshake frames retain ten seconds absolute; wire bytes, record authentication and socket write deadlines are unchanged.
- Clarify file-transfer acknowledgement cadence as window-relative: a quarter-window for large LAN chunks and up to eight chunks for standard/BLE, retaining the 20-ms flush and final-chunk acknowledgement. Wire messages, capability ranges and limits are unchanged.
- Document checkpoint-backed transfer resume with existing kinds 10/11 and a four-chunk BLE implementation window; framing, capability ranges, session cryptography and fixture bytes remain unchanged.
- Coalesce ordinary BLE traffic into one LAN demand per channel and eligibility interval.

## [0.2.0] — development milestone

### Added

- **Find Device (v1)**:
  - Define Find Device v1 capability, request, and correlated result envelopes with per-generation replay floors.
  - Bounded duplicate history and request queues with OS-submission acknowledgement semantics (Android additionally waits for alarm-player startup).
  - 10 independent positive and negative test vectors covering valid submissions, missing fields, duplicate sequences, and expired generations.
- **Local File Transfer (v1)**:
  - Local File Transfer v1 protocol (`protocol/transfer/transfer.cddl`) over LAN-preferred authenticated LAN/BLE DATA records (≤ 4,000 bytes).
  - 11 deterministic CBOR messages, cumulative credit flow control (64-window / 3,072-byte chunks), and incremental SHA-256 chunk verification.
  - 52 independent test vectors (19 valid, 33 invalid) asserting byte-level CBOR compliance, flow control boundaries, and error rejection.
- **Now Playing & Media Controls (v1)**:
  - Media v1 deterministic CBOR contracts: capability, subscription, snapshot, selection, command, result, and artwork envelopes within authenticated DATA records.
  - Independently negotiated Mac system output volume v1 and selected-player volume v1.
- **Transports & Framing**:
  - Versioned LAN TCP envelope binding and independent framing fixtures.
  - Coordinated `RENEWAL_REQUEST` protocol semantics, 55-minute/record-margin thresholds, and old-session retirement before fresh EDHOC.

### Changed

- **Notification Lifecycle**: Specify fresh-request replacement for submitted Mac Find Device notifications while retaining Android ringing/submission busy responses and duplicate suppression. Wire bytes and result codes are unchanged.
- **LAN Telemetry**: Document production LAN benchmarking, bulk probe telemetry, and real-world file transfer performance characteristics across RF tiers in `protocol/lan/BENCHMARK.md`.

### Fixed

- **LAN Profile 3 Negotiation**: Amortize live native validation with explicitly selected LAN profile 3: domain-separated 256-KiB records, advertised 128-KiB file chunks, and at most 1 MiB of transfer credit; preserve standard BLE formats and live native identity/trust checks.
- **Routing & Interruption**: Define LAN-preferred file-transfer routing, channel-scoped capability, sliced-offer affinity, and generation-bound replies; interrupted batches require explicit resend and existing wire fixture bytes remain unchanged.
- **Transfer State Validation**: Clarify transfer inventory/state validation, written ACK semantics, and unavailable resume behavior; identify coordinated LAN renewal as unimplemented without changing existing fixture bytes.

## [0.1.0] — development milestone

### Added

- Bounded deterministic CBOR application controls in DATA kind 3/envelope 6, authoritative CDDL, and eight valid/26 invalid independent cbor2 fixtures.
- HELLO/ACK compatibility, one outstanding PING/PONG and monotonic liveness deadlines.
- Independent AES-GCM positive and negative record test vectors covering directional sequence bounds and lifetime limits.
- Shared session v2 GATT framing with 9-byte header (`messageId`, `totalLength`, `offset`) and logical payload discrimination.
- Trusted-device session profile v1: EDHOC method 0 / suite 5, mandatory message 4, deterministic CCS credentials, CDDL, and positive/negative handshake vectors.
- Provisional pairing v1: compact QR identity commitment, PAKE manual bootstrap, bounded GATT transport with stable attribute layout (ADR 0004), encrypted identity proof, and signed storage receipts.
- Fixed public aniCe BLE service/characteristic UUIDs and version 1 20-byte discovery payload with rotating nonce.
- Public device identity schema version 1: canonical P-256 public keys, SHA-256 fingerprints, and native DER signature interoperability.

### Changed

- Clarify deadline-driven handshake retirement and per-operation validation without changing session or control bytes.
- Update active contracts table, add trusted-device sessions and LAN binding sections, and update directory layout with LAN specifications and test vectors in README.
- Clarify manual verification boundaries and add purpose summaries to oracle regression modules and dependency configuration.
- Update BLE GATT primary service and characteristic UUIDs.

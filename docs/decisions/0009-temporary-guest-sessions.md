# 0009 — Temporary Guest Sessions (LAN-Only)

- **Status:** Accepted
- **Date:** 2026-12-25
- **Contract:** [Guest LAN Sessions v1](../../protocol/lan/GUEST_LAN.md)

## Context

Users occasionally want to share files or clipboard text with a temporary Android or Mac peer without permanently pairing, creating `PeerTrustStore` entries, persisting clipboard history, or exposing continuity, SMS, notifications, remote input, or media controls. Adding temporary peers into primary `MacSessionModel`, `MacLanSessionModel`, `SessionController`, `LanSessionController`, or `SessionPeerReservation` would risk regressing primary device invariants.

## Decision

1. **Isolated Guest LAN lane:** Mac (`GuestLanModel`) and Android (`GuestLanController`) run an independent guest lane (`1 Primary + 1 Guest` max) with a dedicated `FeatureDispatch` registering only File Transfer (`allowAutoReceive = false`, zero disk checkpoints) and manual Clipboard (`allowAutomatic = false`, `allowOpenLink = false`, RAM-only preferences/history, no pasteboard observer).
2. **Two-port listener split:** Mac opens a temporary `bootstrapPort` (`0x10` frames, `_anice-guest._tcp` TXT `v=1`) for the 120-second invitation window and withdraws it on commit; a separate `sessionPort` accepts only standard `0x04` EDHOC + LAN Profile 4 (`524,416` B) via untouched `LanTcpTransport` / `AndroidLanTransport`.
3. **Domain separation & RAM-only trust:** Guest bootstrap signs `"aniCe guest pairing v1"` / `"aniCe guest proof v1"` (binding `ttlMinutes` and `sessionPort`), omits type-13 storage receipts, and stores trust strictly in `EphemeralPeerStore`. Same-peer guards reject any peer matching an active primary or `PeerTrustStore` record.
4. **Symmetric bounded drain:** At TTL expiry (`0:00`), both peers reject new offers/sends (`reason = 3` for transfers) while allowing an active transfer up to `+5 min` max or cancelling on `15 s` of zero authenticated progress, then close and wipe `EphemeralPeerStore`. Mac sleep, app termination, Android process death, or identity reset wipes guest trust immediately.

## Consequences

- Primary BLE/LAN connections, `PeerTrustStore`, and primary feature controllers remain unchanged and unaffected by guest lifecycle events.
- Guest sessions require no biometric prompt because every guest action (pairing approval, file accept, manual clipboard send) is explicit and scoped to the active session.
- Permanently-paired secondary multi-device (`_anice-sec._tcp`) with Screen Mirroring and Audio Sharing remains cleanly deferred to Phase B.

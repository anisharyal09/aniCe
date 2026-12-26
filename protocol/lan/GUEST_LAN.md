<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
<!-- Defines temporary Mac-to-Android LAN guest bootstrap, domain-separated pairing, and bounded session lifecycle. -->
# aniCe Guest LAN Sessions v1

Temporary guest sessions connect one Mac (host/listener) and one Android (client/initiator) over an isolated local-network lane without modifying primary BLE/LAN state or writing persistent trust.

---

## 1. Scope & Privilege Boundary

- **Cardinality:** At most `1` active guest session alongside `1` active primary session.
- **Allowed Features:**
  - **File Transfer v1:** Two-way sequential batch transfer over LAN Profile 4 (`524,416`-byte max DATA plaintext). Automatic receive and persistent 15-minute disk recovery checkpoints are disabled; every incoming batch requires explicit local approval.
  - **Clipboard v1 (manual text only):** Two-way manual text delivery (`mode = 0`). Automatic clipboard observation (`mode = 1`), remote URL opening (`kind = 8`, `mode = 2`), and persistent clipboard history are disabled.
- **Disallowed Features:** All other feature tags (`Now Playing`, `SMS`, `Notification Mirroring`, `Desk Deck`, `DND Sync`, `Find Device`, `Phone-to-Mac Input`, `Audio Sharing`, `Phone Audio`, `Screen Mirroring`, `Remote scrcpy`, `Companion Setup`) are unregistered on guest channels and treated as unrecognized/discarded.

---

## 2. Two-Port Architecture

Guest bootstrap and guest sessions use separate ephemeral TCP ports:

1. **`bootstrapPort` (Invitation-Scoped):**
   - Open only during a 120-second invitation window while no guest is committed.
   - Accepts **only** TCP frame version `0x10` (`2..4096`-byte payload). Any other version fails with `unsupportedProfile`.
   - Advertised via DNS-SD `_anice-guest._tcp` with anonymous instance `aniCe-g-<UUIDv4>` and TXT `v=1` only while the invitation window is open.
   - Closed and withdrawn from DNS-SD immediately upon guest commit, cancellation, or window expiry.
2. **`sessionPort` (TTL-Scoped):**
   - Open for the committed guest TTL plus bounded drain grace.
   - Accepts **only** TCP frame version `0x04` (LAN Profile 4: EDHOC envelope kinds `1..4`, error kind `5`, encrypted records kind `6`). Any other version—including `0x10`—fails with `unsupportedProfile`.
   - Mid-TTL reconnects dial cached `(ipv4s, sessionPort)` directly without re-running bootstrap or `_anice-guest._tcp` discovery.

---

## 3. Guest QR URI (`anice:guest:1:<base64url>`)

Payload is unpadded canonical Base64URL over big-endian bytes:

| Offset | Size | Field | Constraints |
| :--- | :---: | :--- | :--- |
| `0` | `1` | `version` | Must be `0x01` |
| `1` | `2` | `ttlMinutes` | `uint16` BE; `0` = until ended, valid range `0..1440` |
| `3` | `2` | `bootstrapPort` | `uint16` BE; `1..65535` |
| `5` | `2` | `sessionPort` | `uint16` BE; `1..65535`, `!= bootstrapPort` |
| `7` | `16` | `rendezvous` | CSPRNG session identifier (single-use) |
| `23` | `32` | `secret` | CSPRNG pre-shared key (single-use) |
| `55` | `32` | `macFingerprint` | Raw SHA-256 of Mac's 65-byte uncompressed P-256 public key |
| `87` | `1` | `ipv4Count` | `0..3` |
| `88` | `4 × ipv4Count` | `ipv4s` | Raw IPv4 octets; unique unicast addresses (reject `0.0.0.0/8`, `127.0.0.0/8`, `>= 224.0.0.0`) |

Total decoded length is `88 + 4 * ipv4Count` bytes (`88`, `92`, `96`, or `100`). Decoders must verify exact canonical re-encoding.

---

## 4. Bootstrap Framing (`0x10`) & Messages

Each bootstrap TCP frame is `version:u8 (0x10) || length:u32BE (2..4096) || payload`. Frame assembly has a 10-second deadline; authentication has a 30-second deadline; cumulative payload per attempt is capped at `32,768` bytes.

Logical messages use `type:u8 || fields(...)` (`uint32` BE length-prefixed elements, max `4,096` bytes):

| Type | Name | Direction | Fields |
| :---: | :--- | :--- | :--- |
| `1` | `query` | Client → Server | *(none)* |
| `2` | `invitation` | Server → Client | `method` (1 B: `1`=QR, `2`=PIN), `rendezvous` (16 B), `serverNonce` (32 B), `ttlMinutes` (2 B BE), `sessionPort` (2 B BE) |
| `3` | `clientHello` | Client → Server | `method` (1 B), `rendezvous` (16 B), `clientNonce` (32 B), `clientPayload` |
| `4` | `serverHello` | Server → Client | `serverNonce` (32 B), `serverPayload`, `serverMac` |
| `5` | `clientFinish` | Client → Server | `clientPayload` |
| `6` | `serverFinish` | Server → Client | `confirmation` (32 B) |
| `7` | `encrypted` | Bidirectional | `counter` (8 B BE), `ciphertext \|\| tag(16 B)` |

Inner encrypted messages (within Type `7`): `10` (`identity`), `11` (`proof`), `12` (`approve`), `14` (`cancel`). **Type `13` (`receipt`) is forbidden** and must be rejected; neither peer signs `"aniCe trust stored v1"` or persists to `PeerTrustStore`.

---

## 5. Cryptographic Domain Separation

All six guest cryptographic domains are distinct from [Pairing v1](../pairing/README.md):

1. **QR Transcript:**
   $$T = \text{fields}(\text{"aniCe guest pairing v1"}, \text{method}_{1}, \text{rendezvous}_{16}, \text{ttlMinutes}_{2}, \text{sessionPort}_{2}, \text{clientNonce}_{32}, \text{serverNonce}_{32}, \text{clientPublic}_{65}, \text{serverPublic}_{65})$$
   $$H = \text{SHA256}(T)$$
2. **QR Bootstrap Key:**
   $$K = \text{HKDF-SHA256}(\text{IKM}=\text{P256\_ECDH}, \text{salt}=\text{secret}_{32}, \text{info}=\text{fields}(\text{"aniCe guest qr bootstrap v1"}, H), L=32)$$
3. **PIN OPAQUE Context (`opaque-ke 4.0.1`, `client = "android"`, `server = "macos"`, credential ID = `rendezvous`):**
   $$C = \text{fields}(\text{"aniCe guest pin bootstrap v1"}, \text{method}_{1}, \text{rendezvous}_{16}, \text{ttlMinutes}_{2}, \text{sessionPort}_{2}, \text{clientNonce}_{32}, \text{serverNonce}_{32})$$
   $$H = \text{SHA256}(C), \quad K = \text{HKDF-SHA256}(\text{IKM}=\text{sessionKey}_{\text{OPAQUE}}, \text{salt}=H, \text{info}=\text{"aniCe guest pin bootstrap v1"}, L=32)$$
4. **Key Derivation:**
   $$\text{derive}(K, \text{label}, H) = \text{HKDF-SHA256}(\text{IKM}=K, \text{salt}=H, \text{info}=\text{"aniCe guest pairing v1 "} \,\|\, \text{label}, L=32)$$
   for `"server-auth"`, `"client-auth"`, `"channel-confirm"`, `"client-to-server"`, and `"server-to-client"`.
5. **Encrypted Inner-Message AAD:**
   $$\text{AAD} = \text{fields}(\text{"aniCe guest pairing encrypted v1"}, H, \text{direction}_{1}, \text{counter}_{8})$$
   with AES-256-GCM and 12-byte nonce `0x00000000 || counter_8` (`counter` starts at `0`, increments by `1`).
6. **Signed Identity Proof (`type 11`):**
   $$\text{GuestProofBytes} = \text{fields}(\text{"aniCe guest proof v1"}, H, \text{clientIdentityJSON}, \text{serverIdentityJSON}, \text{ttlMinutes}_{2}, \text{sessionPort}_{2}, \text{role}_{1})$$
   (`role = 1` Android/client, `2` Mac/server), signed with P-256 ECDSA (`SHA256withECDSA`, ASN.1 DER).

---

## 6. Admission, Multi-Mac PIN & Same-Peer Guard

- **Invitation & Attempt Limits:** 1 invitation window (120 s), 1 active bootstrap socket, max 5 failed authentication attempts (permanently invalidates the invitation), single-use `rendezvous`/`secret`, and 0 bootstrap sockets accepted while a guest is committed.
- **Multi-Mac PIN Discovery:** Android browses `_anice-guest._tcp` (`v=1`) up to 8 candidates within 15 s and probes `query`/`invitation`. When 1 candidate offers `method = 2`, Android proceeds directly; when multiple respond, Android presents an anonymous candidate chooser without spraying OPAQUE attempts or disclosing unauthenticated names. Android displays the Mac-chosen `ttlMinutes` for approval before signing `GuestProofBytes`.
- **Same-Peer Guard:** Both peers reject if the remote identity matches any active `PeerTrustStore` record or the currently connected primary peer by `deviceId`, `fingerprint`, or `publicKey`. Android QR rejects pre-network on `macFingerprint` (consuming 0 Mac attempts); post-auth PIN rejection consumes 1 Mac attempt.

---

## 7. TTL Anchor, Liveness & Symmetric Capped Drain

- **TTL Anchor:** Both peers start their monotonic `ttlMinutes` countdown at **bootstrap commit** (when ephemeral RAM trust activates). `ttlMinutes = 0` means until explicitly ended.
- **Keepalive & Renewal:** Both peers run standard EDHOC + LAN Profile 4 with `HELLO`/`HELLO_ACK`, 10 s/10 s `PING`/`PONG`, and 55-minute / `2^20 - 1024`-record cryptographic renewal against the ephemeral RAM peer. Cryptographic renewal never extends the guest TTL.
- **Symmetric Capped Drain:** When monotonic time reaches `expiresAt`:
  1. Both sides set `draining = true` and reject all new outgoing/incoming transfer offers and clipboard sends.
  2. If a file transfer is actively transferring, finalizing, or awaiting approval, grace extends up to `min(expiresAt + 300 s, lastAuthenticatedTransferProgress + 15 s)`, where progress is strictly authenticated transfer progress (`acknowledgedBytes`, `writtenBytes`, or verified file completion), never socket write acceptance.
  3. On transfer completion, 15 s stall, +300 s cap, or immediately if idle: emit encrypted record kind `4` (`close`) inside envelope kind `6`, close transport, cancel `SessionConnection`, and wipe ephemeral RAM trust and guest feature state.

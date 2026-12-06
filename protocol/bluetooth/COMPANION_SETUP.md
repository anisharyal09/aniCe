<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Foreground companion setup v1

After any trusted pairing method and fresh BLE readiness, foreground Android may offer native companion enrollment for the **currently authenticated Mac**. The system chooser still requires user approval; the association is a locator/background lease, never trust or Bluetooth bonding. A process-local target freezes the full peer credential, current channel instance and native BLE address for at most sixty seconds. Addresses are not supplied by the wire or shown in app UI.

Mac normally stops advertising when its one BLE slot is occupied. Enrollment can request a short advertisement window on the **same peripheral manager and existing generic service**. The admitted central remains the sole application owner; the window does not reopen admission, reset counters, or replace the channel.

Deterministic CBOR inside existing secured DATA, maximum 128 bytes: `["aniCe companion setup", 1, kind, fields]`.

| kind | direction | fields |
| --- | --- | --- |
| 1 | either | `[1]` capability |
| 2 | Android → Mac | `[seconds]`, exactly `0` (end) or `60` (begin) |
| 3 | Mac → Android | `[available]`, boolean acknowledgment |

Require same-channel capability, expected direction and an already-ready pinned BLE connection. Unknown tags are unrecognized; malformed recognized messages are discarded. Android waits up to five seconds for capability/local submission, then up to five seconds for acknowledgment. A capacity event arriving during an unfinished capability send is retained; only pre-seal backpressure can retry it. The begin request can likewise wait for a capacity event within its existing five-second acknowledgment budget. Submitted/sealed requests are never replayed. No periodic scan/retry or new background service is introduced. The window expires after sixty monotonic seconds or earlier on cancellation, completion, disconnect, sleep or Quit. Duplicate begins do not extend the active deadline. Mac uses no device name or identity in advertising.

Acknowledgment is sent only after Core Bluetooth confirms the advertisement started, within a two-second bounded wait. A failed or unconfirmed start is reported as unavailable, so Android never opens a chooser that cannot match. Native advertising callbacks retain their generation gate and must not reopen session admission. Both platforms verify the deterministic capability/request/ack bytes in their regression suites.

Only explicit foreground enrollment creates a bounded Android connection lease while the native chooser temporarily backgrounds the activity. Screen lock still retires unowned access; native companion approval and pinned revalidation remain required. The single-device OS request combines an exact `BluetoothDeviceFilter` for already-bonded/connected lookups with a `BluetoothLeDeviceFilter` matching aniCe's service UUID (omitting public-only `ScanFilter.setDeviceAddress` so unbonded macOS RPAs are never dropped by hardware scan filters), while `acceptAssociation()` enforces the frozen `target.address` and disassociates any mismatch. Nearby pairing, QR/PIN pairing and explicit Auto connect share this enrollment path. Native approval always uses single-device mode; app code does not offer a broad unauthenticated association chooser. Older peers without capability retain manual connections and explain that auto-connect setup is unavailable.

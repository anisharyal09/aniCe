# Third-Party Notices

**aniCe** is licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)**; see [LICENSE](../LICENSE).

This index summarizes third-party open-source components, adapted snippets, reference vectors, and optional runtime tools used with aniCe. Detailed license texts and per-component notices remain in their respective component directories.

## Summary

| Component | Relationship | License | Notice / Upstream |
| :--- | :--- | :--- | :--- |
| **Rust pairing bridge crates** | Bundled native dependency (`opaque-ke`, `argon2`, `curve25519-dalek`, etc.) | MIT / Apache-2.0 / BSD-3-Clause | [core/rust/pairing/THIRD_PARTY_NOTICES.md](../core/rust/pairing/THIRD_PARTY_NOTICES.md) |
| **Now Playing adapter** | Adapted macOS MediaRemote helper & AppleScript support from [Vorssaint](https://github.com/vorssaint/vorssaint-utils) | GPL-3.0-or-later | [apps/macos/aniCe/Features/NowPlaying/Adapter/THIRD_PARTY_NOTICES.md](../apps/macos/aniCe/Features/NowPlaying/Adapter/THIRD_PARTY_NOTICES.md) |
| **RFC 9529 trace vectors** | Extracted numeric test-vector values (no copied implementation) | IETF Trust BSD-3-Clause | [protocol/test-vectors/session/THIRD_PARTY_NOTICES.md](../protocol/test-vectors/session/THIRD_PARTY_NOTICES.md) |
| **scrcpy & Android Platform-Tools (`adb`)** | Optional runtime tool downloaded on demand by the user (not bundled in aniCe releases) | Apache-2.0 | [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy) · [Android Platform-Tools](https://developer.android.com/tools/releases/platform-tools) |

---

## Details

<details>
<summary><strong>Now Playing adapter (Vorssaint adaptation)</strong></summary>

- **Upstream:** [vorssaint/vorssaint-utils](https://github.com/vorssaint/vorssaint-utils) (revision `b0599423cbf38dd0e28415ccd3f9874a2548668f`), Copyright (C) 2026 Vorssaint (`GPL-3.0-or-later`).
- **Scope:** Adapted macOS MediaRemote adapter loader (`now-playing.pl`), native playback/selection bridge (`NowPlayingAdapter.swift`, `NowPlayingSelection.swift`), source/command helpers (`PlaybackSource.swift`, `PlaybackCommand.swift`), and scripting-dictionary support (`PlaybackAutomation.swift`). No notch UI, queue inspection, lyrics, radial menus, or artwork is included.
- Full component notice: [apps/macos/aniCe/Features/NowPlaying/Adapter/THIRD_PARTY_NOTICES.md](../apps/macos/aniCe/Features/NowPlaying/Adapter/THIRD_PARTY_NOTICES.md).

</details>

<details>
<summary><strong>Bundled Rust pairing crates</strong></summary>

- Static Rust OPAQUE pairing bridge (`core/rust/pairing/`) bundles `opaque-ke`, `argon2`, `sha2`, `rand`, `zeroize`, `jni`, `curve25519-dalek`, `subtle`, `blake2`, `generic-array`, and `cfg-if` under GPLv3-compatible permissive licenses.
- Full table and license texts: [core/rust/pairing/THIRD_PARTY_NOTICES.md](../core/rust/pairing/THIRD_PARTY_NOTICES.md).

</details>

<details>
<summary><strong>RFC 9529 session trace references</strong></summary>

- `protocol/test-vectors/session/rfc9529-components.json` retains published RFC 9529 section 2 numeric reference values under IETF Trust BCP 78 / BSD-3-Clause terms.
- Full notice: [protocol/test-vectors/session/THIRD_PARTY_NOTICES.md](../protocol/test-vectors/session/THIRD_PARTY_NOTICES.md).

</details>

<details>
<summary><strong>Optional runtime tools: scrcpy & adb (macOS Advanced)</strong></summary>

- **Not bundled:** aniCe does not ship `scrcpy` or `adb` inside `aniCe-mac.zip`.
- **On-demand download:** When a user enables **Advanced** on macOS and chooses **Download latest scrcpy**, aniCe fetches the official `Genymobile/scrcpy` macOS release archive from GitHub Releases, verifies its `SHA256SUMS.txt` digest, and extracts it (including its upstream `LICENSE` file and matching `adb` binary) into `~/Library/Application Support/aniCe/Tools/scrcpy/`.
- Both `scrcpy` (Copyright (C) 2018 Genymobile, Copyright (C) 2018–2026 Romain Vimont) and Android Platform-Tools (`adb`, Android Open Source Project) are licensed under the **Apache License, Version 2.0**.

</details>

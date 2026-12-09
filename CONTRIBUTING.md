# Contributing to aniCe

Keep changes focused, explain their user-visible effect, and run the checks relevant to the changed code.

## Getting Started

### Setup and checks

Set up the toolchain, then run the checks relevant to the change.

Use Python 3.11 or newer for the repository helper scripts.

```bash
# 1. Set up the Python virtual environment
python3 -m venv .venv
source .venv/bin/activate
pip install -r scripts/requirements.txt

# 2. Run fast integrity and contract checks
python3 scripts/verify-suite.py --only ci-integrity
python3 scripts/verify-suite.py --only contracts
python3 scripts/verify-suite.py --only rust

# 3. Build and run on your devices
./scripts/dev.sh mac
./scripts/dev.sh android --serial DEVICE_SERIAL

# 4. List all verification lanes
python3 scripts/verify-suite.py --list-lanes
```

For platform-specific test lanes:

- **macOS:** Requires Apple Silicon (`arm64`), macOS 14.2 or newer, full Xcode and the [native Rust prerequisites](core/rust/pairing/README.md). Run `python3 scripts/verify-suite.py --only macos`.
- **Android:** Requires Android SDK and Java 21. Run `python3 scripts/verify-suite.py --only android`.

The `ci-integrity` lane also requires actionlint 1.7.12 on `PATH`; it is not installed by pip.

## Pull requests

- Describe the problem, resulting behavior and the checks performed.
- Add regression tests for changed logic and update the relevant guide or contract. UI changes should include before/after captures.
- Use cohesive commits with descriptive subjects; Conventional Commits are welcome.
- Record shared changes in the root changelog and platform/contract details in their component changelogs, ordered Added, Changed and Fixed. Keep work under Unreleased or a named unreleased-candidate section until publication; do not add a publication date before release. Development milestones are not published releases.
- Do not include private signing credentials, local audit logs or maintainer checklists.

## Verification & CI

GitHub CI runs on PRs targeting `main`, merge-queue candidates, `main` pushes and manual dispatch. Feature branches use PR checks or manual dispatch before a PR. Every run checks workflow integrity, structure, documentation links and contracts. Ordinary docs skip native lanes; platform changes run that platform; shared contracts and fixtures run Android and macOS; Rust bridge changes run all three native lanes. Packaged notices run the platforms that bundle them. Manual CI runs, changes to the CI gate and ambiguous diffs run all native lanes. A `main` push can skip unaffected lanes only when its previous tip has successful main-push CI. Release signing still requires successful main-push CI for the exact release commit.

Require `verify-required` and workflow code-owner review in the `main` ruleset. The aggregate checks that each selected lane passed and that only explicitly unselected lanes were skipped. Use the aggregate for merge queues as well. Dependency Review is a separate PR-only check: its scan runs for dependency inputs and when the diff cannot be determined. CodeQL selects languages on `main` pushes and runs a full scan weekly or on manual dispatch.

Run **Android Emulator Tests** from the GitHub Actions tab before Android releases or when changing Android permissions, navigation or other device behavior. A manual run exercises the suite on both API 29 and API 36. Dispatch **Device Lab** on `main` when the protected self-hosted runner and a test phone are available.

### What each lane verifies

| Lane | Evidence |
| --- | --- |
| `ci-integrity` | actionlint and workflow authorization/pinning tests |
| `contracts` | Structure/documentation links, every fixture generator in check-only mode, independent session crypto-oracle tests and Python harness tests |
| `rust` | `cargo fmt --check`, warning-free Clippy and all PAKE bridge tests with the lockfile |
| `android` | Fresh JVM test reports, Android lint and instrumentation-source compilation |
| `macos` | Fresh native bridge, Release build, arm64/code-signature checks and hosted tests including isolated Keychain tests |
| `connected` | Android instrumentation on one explicitly selected authorized target |
| `interchange` | Native Mac/Android identity, LAN and session harnesses on a prepared test installation |

The emulator lane uses aniCe Preview. Companion-only regressions are SDK-gated to API 31+; synthetic comparison and setup fixtures require the preview on an emulator. Native Wi-Fi and Bluetooth regressions can report capability-gated skips; the hosted emulator must still pass the synthetic LAN address-restoration test. Native interchange and real-radio/player tests require their explicit harness or setup. Physical-device runs and interchange can install or replace the normal Debug package; use a dedicated test installation and pass `--serial`. Keyboard-specific manual diagnostics are described in the [IME probe](tools/ime-probe/README.md).

Reports live under `build/reports/verification/run-*/`. A zero exit alone is insufficient: missing/truncated results, duplicate test cases, failures and unreviewed skips are rejected. Count floors guard against suite disappearance; only passing native cases count toward them. Change a floor only after reviewing actual test removal, not to make a failing run green.

In command reports, `timeout_seconds: 1800` is a 30-minute upper bound, not a required wait. Commands return as soon as they finish; some platform steps have longer limits.

Run Android build/test lanes sequentially within one checkout: JVM, connected, interchange and preview builds share Gradle outputs. Use a single `--only android --only connected --serial DEVICE_SERIAL` invocation for ordered host and runtime acceptance.

Keep regression tests that exercise distinct failure boundaries. Remove superseded probes or unused fixtures only after checking their callers, native resource membership and documented purpose. Update dependency pins for a reviewed fix or compatibility need, then verify fixture bytes and native behavior; do not refresh versions merely because newer ones exist.

Physical BLE, minimum-OS behavior, real-player controls, permission persistence and signed update/rollback acceptance are separate from host-suite success. Document omissions rather than treating them as passed.

## Code Style & Conventions

- **Rust (`core/rust/`):** Format with `cargo fmt` and check with `cargo clippy`.
- **Swift (`apps/macos/`):** Follow Swift 6 modern concurrency patterns and target Apple Silicon (`arm64`). Platform-owned models use a `Mac*` prefix (e.g., `MacTransferModel`), protocol codecs use `*Wire`, and notification bridges use `*Notifier`.
- **Kotlin (`apps/android/`):** Follow modern Android architecture and Jetpack Compose conventions (minSdk 29).
- **Python (`scripts/`):** Target Python 3.11+ using standard library wherever possible.
- **Markdown:** Keep each prose paragraph or list item on one source line and let the viewer wrap it. Preserve intentional newlines in code blocks, tables and separate list items.

## Security & Sensitive Areas

Changes to pairing, key storage, authenticated sessions, update installation or release workflows must preserve their validation and authorization boundaries.

If you believe you have found a security vulnerability, please refer to our [Security Policy](SECURITY.md) to report it privately.

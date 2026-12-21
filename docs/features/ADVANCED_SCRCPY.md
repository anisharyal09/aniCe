<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Advanced: USB & Wireless ADB (`scrcpy`) on macOS

**Advanced** is an opt-in macOS workspace for Android Debug Bridge (ADB) tools that require Android Developer Options. It starts with a graphical **scrcpy** launcher for USB and Wireless ADB mirroring without terminal commands, while leaving aniCe's built-in zero-ADB [Screen Mirroring](SCREEN_MIRRORING.md) completely unchanged.

## When to use Advanced (`scrcpy`) vs. Built-in Screen Mirroring

| Capability | Built-in Screen Mirroring | Advanced (`scrcpy`) |
| :--- | :--- | :--- |
| **Android setup** | None (uses aniCe LAN + Control Android Bluetooth HID) | Enable Developer options → USB or Wireless debugging |
| **Input precision** | Relative Bluetooth HID cursor and discrete scroll ticks | 1:1 absolute mouse-to-touch, smooth trackpad scrolling, physical keyboard |
| **Transport** | Encrypted aniCe LAN session over Wi-Fi | USB cable or Wireless ADB (`tcpip` / Android 11+ Wireless debugging) |
| **Phone screen off** | No (Android MediaProjection captures active display) | Yes (`Turn phone screen off`) |
| **Viewer window** | Native aniCe Metal window | Separate native `scrcpy` window launched and managed by aniCe |

## Opting in

- Open **Settings → Features** and enable **Advanced**, then select **Advanced → Screen Mirroring (scrcpy)** from the sidebar Workspace directory, or
- Click **Advanced…** / **Set up scrcpy…** inside **Features → Screen Mirroring** to jump directly to the **Screen Mirroring (scrcpy)** sub-page.

When disabled or closed, aniCe starts no `adb` server, runs no background polling, and adds zero idle CPU or memory overhead. While **Advanced** or **Features → Screen Mirroring** is open, device detection is event-driven via `adb track-devices` with zero periodic polling.

## Toolchain delivery (not bundled)

aniCe does **not** bundle `scrcpy` or `adb` inside `aniCe-mac.zip`. Instead:

1. **Managed in-app download:** Click **Download latest scrcpy** to fetch the latest official macOS release from [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy/releases) matching your Mac's architecture (`aarch64` or `x86_64`). aniCe verifies the archive against the release's `SHA256SUMS.txt` before extracting `scrcpy`, `scrcpy-server`, `adb`, and upstream `LICENSE` into `~/Library/Application Support/aniCe/Tools/scrcpy/` (or `aniCe Preview` for preview builds).
2. **Existing Mac install detection:** If no managed copy is installed, aniCe detects existing `scrcpy` + `adb` binaries on your Mac (for example from Homebrew or Android Studio Platform-Tools) and lets you check for updates or switch to an aniCe-managed copy at any time.
3. **Clean removal:** Under **More options**, you can reveal the managed folder in Finder, reinstall the latest release, or remove the downloaded tools completely.

## Connecting a phone (USB & Wireless)

First-time Android setup can be tedious: Android hides **Developer options** by default (**Settings → About phone → tap Build number 7 times**), and some phones require extra prompts to enable USB or Wireless debugging.

- **USB cable:** Enable **Settings → Developer options → USB debugging** on Android, plug in the phone, and tap **Allow USB debugging** on the phone screen. Click **Start mirroring** once the device shows **Ready**.
- **One-click USB to Wireless:** With a USB device connected on the same Wi-Fi network, click **Use wirelessly**. aniCe reads the phone's Wi-Fi IP, switches `adbd` to TCP port `5555`, and connects wirelessly so you can unplug the cable.
- **Cable-free Android 11+ Wireless Debugging:** Click **Pair over Wi-Fi…**. While the sheet is open, aniCe passively discovers `_adb-tls-pairing._tcp` and `_adb-tls-connect._tcp` services over mDNS so you can click to fill the address, enter the 6-digit pairing code once, and connect directly.

## Options and lifecycle

- Persisted graphical controls cover **Forward phone audio** (default on, Android 11+), **Turn phone screen off**, **Always on top**, **Stay awake while plugged in** (USB only), **Resolution** (`Auto (1600p)`, `1080p`, `1600p`, `Native`), **Max frame rate** (`60`, `90`, `120`, `Unlimited`), **Video bitrate** (`8`–`24 Mb/s`), plus **Video codec** (`H.264`, `H.265`), **Borderless window**, **Show touches on phone**, and **Physical keyboard mode (UHID)** under **More options**.
- Each launched `scrcpy` process runs with explicit `ADB` and `SCRCPY_SERVER_PATH` bindings (no shell interpolation). All active `scrcpy` windows started from aniCe stop cleanly when you click **Stop**, quit aniCe, or put your Mac to sleep.

## Starting from Android, Command Bar & notifications

- When **Advanced** is enabled on your Mac and `scrcpy` is installed, opening **Features → Screen Mirroring** on your paired Android phone queries Mac on demand over your existing encrypted Bluetooth or LAN connection (`"aniCe remote scrcpy"` v1).
- If your phone is authorized via USB or Wireless ADB on that Mac, both Mac and Android **Features → Screen Mirroring** promote **scrcpy** as **Recommended** with **Start with scrcpy** and **Stop scrcpy** controls, and show a **USB / Wireless** selector whenever both transports are ready (preferring USB by default). When **Advanced** is disabled on Mac, this section stays hidden and no `adb` process is started.
- On macOS, you can also start or stop `scrcpy` from the **Command Bar** (`scrcpy`, `scrcpy stop`, `open advanced`)—hinted subtly in **Features**—and stop active sessions directly from the live rows on Mac **Overview**, the Mac menu-bar companion, or Android **Home**.
- Active `scrcpy` sessions post notifications on both macOS and Android with a **Stop** action. Raw Android USB/Wireless debugging authorization stays managed in Android Developer options.

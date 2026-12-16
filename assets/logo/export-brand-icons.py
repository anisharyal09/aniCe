#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Render application-sized assets from the path-only aniCe SVG master."""

import json
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LOGO_ASSETS = ROOT / "assets" / "logo"
FINAL = LOGO_ASSETS / "anice-mark-final.svg"
MAC = ROOT / "apps/macos/aniCe/Assets.xcassets"
ANDROID = ROOT / "apps/android/app/src/main/res/drawable-nodpi"
ANDROID_DARK_BACKGROUND = ANDROID / "ic_launcher_background_dark.png"
REVIEW = LOGO_ASSETS / "review"


def magick(*args):
    subprocess.run(["magick", *map(str, args)], check=True)


def white_glyph(mask, size, output):
    magick("-size", f"{size}x{size}", "xc:white", mask,
           "-compose", "CopyOpacity", "-composite", output)


def menu_template_mask(source, size, output, temp):
    gray = temp / "menu-luma.png"
    alpha = temp / "menu-alpha.png"
    magick(source, "-alpha", "off", "-colorspace", "gray", "-level", "7%,90%", gray)
    magick(source, "-alpha", "extract", alpha)
    magick(gray, alpha, "-compose", "Multiply", "-composite",
           "-filter", "Lanczos", "-resize", f"{size}x{size}", output)


def write_squircle_mask(path, size=1024, inset=100, power=4.2, rim_width=0.0, glint=False):
    """Write an anti-aliased superellipse mask (or edge ring when rim_width > 0) as an 8-bit grayscale PNG."""
    half = size / 2.0
    a = (size - 2 * inset) / 2.0
    rows = []
    for y in range(size):
        dy = abs((y + 0.5) - half) / a
        dy_p = dy ** power
        row = bytearray(size + 1)
        row[0] = 0
        for x in range(size):
            dx = abs((x + 0.5) - half) / a
            r = (dx ** power + dy_p) ** (1.0 / power)
            dist_px = (r - 1.0) * a
            if rim_width > 0:
                inner = -rim_width
                if dist_px <= inner - 1.0 or dist_px >= 1.0:
                    alpha = 0
                else:
                    a_out = max(0.0, min(1.0, 0.5 - dist_px))
                    a_in = max(0.0, min(1.0, dist_px - inner + 0.5))
                    ring = min(a_out, a_in)
                    if glint:
                        v = (dy * dy) / max(1e-6, dx * dx + dy * dy)
                        peak = v ** 3.0
                        boost = 0.72 * peak if y < half else 0.44 * peak
                        ring *= min(1.0, 0.28 + boost)
                    alpha = int(round(255 * ring))
            else:
                alpha = int(round(255 * max(0.0, min(1.0, 0.5 - dist_px))))
            row[x + 1] = alpha
        rows.append(bytes(row))

    raw = b"".join(rows)

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    ihdr = struct.pack(">IIBBBBB", size, size, 8, 0, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b"")
    path.write_bytes(png)


def export():
    if not FINAL.is_file():
        raise SystemExit(f"Missing vector master: {FINAL}")
    REVIEW.mkdir(parents=True, exist_ok=True)
    ANDROID.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="anice-brand-") as temp_name:
        temp = Path(temp_name)
        master = temp / "master.png"
        alpha = temp / "alpha.png"
        magick("-background", "none", FINAL, "-resize", "1024x1024", master)
        magick(master, "-alpha", "extract", alpha)

        # Sidebar and About marks keep the source canvas and transparency.
        brand_set = MAC / "BrandMark.imageset"
        for scale in (1, 2, 3):
            pixels = 22 * scale
            name = "BrandMark" + ("" if scale == 1 else f"@{scale}x") + ".png"
            magick(master, "-resize", f"{pixels}x{pixels}", brand_set / name)

        # The menu-bar asset is a single-color template; AppKit supplies its foreground tint.
        status_set = MAC / "StatusBarMark.imageset"
        for scale, pixels in ((1, 22), (2, 43), (3, 65)):
            mask = temp / f"status-alpha-{scale}.png"
            menu_template_mask(master, pixels, mask, temp)
            name = "StatusBarMark" + ("" if scale == 1 else f"@{scale}x") + ".png"
            white_glyph(mask, pixels, status_set / name)

        # Packaged icons reuse the inset dark Dock tile without shrinking the mark.
        app_mask = temp / "mac-app-rounded-mask.png"
        write_squircle_mask(app_mask, size=1024, inset=0, power=4.2, rim_width=0.0)
        dock_mask = temp / "mac-dock-inset-mask.png"
        write_squircle_mask(dock_mask, size=1024, inset=100, power=4.2, rim_width=0.0)
        dock_dark_rim_mask = temp / "mac-dock-dark-rim-mask.png"
        write_squircle_mask(dock_dark_rim_mask, size=1024, inset=100, power=4.2, rim_width=6.0, glint=True)
        dock_light_rim_mask = temp / "mac-dock-light-rim-mask.png"
        write_squircle_mask(dock_light_rim_mask, size=1024, inset=100, power=4.2, rim_width=5.0, glint=False)
        android_mask = temp / "android-launcher-mask.png"
        magick("-size", "1024x1024", "xc:black", "-fill", "white",
               "-draw", "roundrectangle 0,0 1023,1023 160,160", "-alpha", "off", android_mask)
        mac_mark = temp / "mac-mark-standard-size.png"
        magick(master, "-resize", "76%", "-gravity", "center", "-background", "none",
               "-extent", "1024x1024", mac_mark)
        dark_dock_gradient = temp / "mac-dock-dark-gradient.png"
        magick("-size", "1024x1024", "radial-gradient:#2E3336-#171A1C",
               dark_dock_gradient)
        # Subtle translucent edge rims with top/bottom specular glint define the squircle in Dark and Light mode.
        dark_dock_rim = temp / "mac-dock-dark-edge-highlight.png"
        magick("-size", "1024x1024", "xc:#F2F5F8", dock_dark_rim_mask,
               "-compose", "CopyOpacity", "-composite",
               "-channel", "A", "-evaluate", "multiply", "0.36", "+channel",
               dark_dock_rim)
        light_dock_rim = temp / "mac-dock-light-edge-highlight.png"
        magick("-size", "1024x1024", "xc:#171A1C", dock_light_rim_mask,
               "-compose", "CopyOpacity", "-composite",
               "-channel", "A", "-evaluate", "multiply", "0.08", "+channel",
               light_dock_rim)
        for appearance in ("light", "dark"):
            app_icon = temp / f"mac-app-icon-{appearance}-rounded.png"
            if appearance == "light":
                tile = temp / "mac-app-icon-light.png"
                magick("-size", "1024x1024", "xc:#F1F0EC", mac_mark,
                       "-compose", "Over", "-composite", tile)
                magick(tile, app_mask, "-compose", "CopyOpacity", "-composite", app_icon)

            dock_background = temp / f"mac-dock-background-{appearance}.png"
            dock_icon = temp / f"mac-dock-icon-{appearance}.png"
            if appearance == "dark":
                magick(dark_dock_gradient, dock_mask,
                       "-compose", "CopyOpacity", "-composite", dock_background)
                highlighted_background = temp / "mac-dock-dark-highlighted-background.png"
                magick(dock_background, dark_dock_rim,
                       "-compose", "Over", "-composite", highlighted_background)
                dock_background = highlighted_background
                # Android applies its own mask, so crop Dock padding and fill transparent corners.
                magick(dock_background, "-crop", "824x824+100+100", "+repage",
                       "-background", "#171A1C", "-alpha", "remove", "-alpha", "off",
                       "-resize", "1024x1024", "-depth", "8", ANDROID_DARK_BACKGROUND)
            else:
                magick("-size", "1024x1024", "xc:#F1F0EC", dock_mask,
                       "-compose", "CopyOpacity", "-composite", dock_background)
                highlighted_light = temp / "mac-dock-light-highlighted-background.png"
                magick(dock_background, light_dock_rim,
                       "-compose", "Over", "-composite", highlighted_light)
                dock_background = highlighted_light
            magick(dock_background, mac_mark, "-compose", "Over", "-composite", dock_icon)
            dock_set = MAC / "DockIcon.imageset"
            name = f"DockIcon-{appearance}.png"
            if appearance == "dark":
                magick(dock_icon, "-depth", "8", dock_set / name)
                app_icon = dock_set / name
                app_icons = MAC / "AppIcon.appiconset"
                app_catalog = json.loads((app_icons / "Contents.json").read_text())
                for entry in app_catalog["images"]:
                    pixels = round(int(entry["size"].split("x")[0]) * int(entry["scale"][0]))
                    magick(app_icon, "-resize", f"{pixels}x{pixels}", app_icons / entry["filename"])
            else:
                magick(dock_icon, dock_set / name)

            # Gray surround reveals the transparent padding around each rounded tile.
            magick("-size", "1224x1224", "xc:#858B92", app_icon,
                   "-gravity", "center", "-compose", "Over", "-composite",
                   REVIEW / f"mac-app-icon-{appearance}-review.png")
            dock_review = REVIEW / f"mac-dock-icon-{appearance}-review.png"
            if appearance == "dark":
                magick("-size", "1224x1224", "xc:#858B92", dock_icon,
                       "-gravity", "center", "-compose", "Over", "-composite",
                       "-depth", "8", dock_review)
            else:
                magick("-size", "1224x1224", "xc:#858B92", dock_icon,
                       "-gravity", "center", "-compose", "Over", "-composite",
                       dock_review)

        # Android color artwork, adaptive foreground, monochrome layer and notification glyph.
        magick(master, "-resize", "256x256", ANDROID / "ic_brand_mark.png")
        foreground = ANDROID / "ic_launcher_foreground.png"
        magick(master, "-resize", "700x700", "-gravity", "center", "-background", "none",
               "-extent", "1024x1024", foreground)
        for appearance in ("light", "dark"):
            adaptive = temp / f"android-icon-{appearance}-adaptive.png"
            rounded = temp / f"android-icon-{appearance}-rounded.png"
            if appearance == "dark":
                magick(ANDROID_DARK_BACKGROUND, foreground,
                       "-compose", "Over", "-composite", adaptive)
            else:
                magick("-size", "1024x1024", "xc:#F1F0EC", foreground,
                       "-compose", "Over", "-composite", adaptive)
            # Preview with the same restrained mask; Android itself chooses the device mask.
            magick(adaptive, android_mask, "-compose", "CopyOpacity", "-composite", rounded)
            magick("-size", "1224x1224", "xc:#858B92", rounded,
                   "-gravity", "center", "-compose", "Over", "-composite",
                   REVIEW / f"android-app-icon-{appearance}-review.png")
        foreground_alpha = temp / "foreground-alpha.png"
        magick(foreground, "-alpha", "extract", foreground_alpha)
        white_glyph(foreground_alpha, 1024, ANDROID / "ic_brand_monochrome.png")
        notification_alpha = temp / "notification-alpha.png"
        magick(alpha, "-filter", "Lanczos", "-resize", "256x256", notification_alpha)
        white_glyph(notification_alpha, 256, ANDROID / "ic_notification_small.png")

        # Boundary proof on a neutral checkerboard.
        cells = []
        step = 128
        for y in range(8):
            for x in range(8):
                if (x + y) % 2:
                    x0, y0 = x * step, y * step
                    cells.append(f"rectangle {x0},{y0} {x0 + step - 1},{y0 + step - 1}")
        checker = temp / "checker.png"
        magick("-size", "1024x1024", "xc:#eef0f2", "-fill", "#cbd0d4",
               "-draw", " ".join(cells), checker)
        magick(checker, master, "-compose", "Over", "-composite",
               REVIEW / "anice-mark-transparent-review.png")

if __name__ == "__main__":
    export()

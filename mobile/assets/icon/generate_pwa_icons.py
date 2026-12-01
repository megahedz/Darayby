#!/usr/bin/env python3
"""Generate the PWA/launcher icons — exact copy of the in-app logo.

The mark is the same artwork the app draws in `HesabatakLogo` / `_LogoPainter`:
a navy → teal rounded tile, three rising white bars and a mint growth arrow.
Before this the web manifest shipped an older icon, so the icon on the home
screen after installing looked nothing like the logo inside the app.

Outputs (relative to mobile/web):
  * icons/Icon-192.png, icons/Icon-512.png                 — rounded, for "any"
  * icons/Icon-maskable-192.png, Icon-maskable-512.png     — full-bleed, safe zone
  * apple-touch-icon.png (180)                             — iOS home screen
  * favicon.png (64)

Usage:  python3 generate_pwa_icons.py   (requires: pip install pillow)
"""
import math
import os

from PIL import Image, ImageDraw

GRID = 1024.0
NAVY = (10, 37, 64)
MID = (13, 78, 90)
EMERALD = (14, 124, 107)
MINT = (127, 233, 195, 255)

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.path.normpath(os.path.join(HERE, "..", "..", "web"))


def _lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def gradient(size):
    """Corner-to-corner gradient, same stops as AppGradients / _LogoPainter."""
    small = 512
    img = Image.new("RGB", (small, small))
    px = img.load()
    for y in range(small):
        for x in range(small):
            t = (x + y) / (2 * (small - 1))
            if t < 0.5:
                px[x, y] = _lerp(NAVY, MID, t / 0.5)
            else:
                px[x, y] = _lerp(MID, EMERALD, (t - 0.5) / 0.5)
    return img.resize((size, size), Image.LANCZOS).convert("RGBA")


def draw_mark(layer, size, scale=1.0):
    """Bars + arrow on a transparent layer, drawn on the 1024 grid."""
    d = ImageDraw.Draw(layer)
    s = size / GRID

    def p(v):
        return size / 2 + (v - GRID / 2) * s * scale

    bar_w, gap, base_y = 126.0, 58.0, 752.0
    heights = [240.0, 386.0, 526.0]
    opacities = [0.59, 0.80, 0.96]
    group_left = (GRID - (3 * bar_w + 2 * gap)) / 2

    for i, h in enumerate(heights):
        left = group_left + i * (bar_w + gap)
        d.rounded_rectangle(
            [p(left), p(base_y - h), p(left + bar_w), p(base_y)],
            radius=34 * s * scale,
            fill=(255, 255, 255, int(round(255 * opacities[i]))),
        )

    x0, y0 = p(238), p(556)
    x1, y1 = p(792), p(296)
    stroke = max(1, int(round(56 * s * scale)))
    d.line([(x0, y0), (x1, y1)], fill=MINT, width=stroke)
    d.ellipse([x0 - stroke / 2, y0 - stroke / 2, x0 + stroke / 2, y0 + stroke / 2], fill=MINT)

    dx, dy = x1 - x0, y1 - y0
    n = math.hypot(dx, dy) or 1.0
    ux, uy = dx / n, dy / n
    px_, py_ = -uy, ux
    head_len, head_half = 150 * s * scale, 108 * s * scale
    d.polygon(
        [
            (x1 + ux * 6 * s, y1 + uy * 6 * s),
            (x1 - ux * head_len + px_ * head_half, y1 - uy * head_len + py_ * head_half),
            (x1 - ux * head_len - px_ * head_half, y1 - uy * head_len - py_ * head_half),
        ],
        fill=MINT,
    )
    return layer


def rounded_icon(size, supersample=3):
    """The in-app logo: rounded tile (radius 26%) with transparent corners."""
    big = size * supersample
    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, big - 1, big - 1], radius=int(big * 0.26), fill=255)
    tile = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    tile.paste(gradient(big), (0, 0), mask)
    draw_mark(tile, big, scale=1.0)
    return tile.resize((size, size), Image.LANCZOS)


def maskable_icon(size, supersample=3):
    """Full-bleed square background, artwork inside the 80% safe circle."""
    big = size * supersample
    tile = gradient(big)
    draw_mark(tile, big, scale=0.70)
    return tile.resize((size, size), Image.LANCZOS)


def main():
    icons = os.path.join(WEB, "icons")
    os.makedirs(icons, exist_ok=True)

    rounded_icon(512).save(os.path.join(icons, "Icon-512.png"), optimize=True)
    rounded_icon(192).save(os.path.join(icons, "Icon-192.png"), optimize=True)
    maskable_icon(512).save(os.path.join(icons, "Icon-maskable-512.png"), optimize=True)
    maskable_icon(192).save(os.path.join(icons, "Icon-maskable-192.png"), optimize=True)
    maskable_icon(180).convert("RGB").save(os.path.join(WEB, "apple-touch-icon.png"), optimize=True)
    rounded_icon(64).save(os.path.join(WEB, "favicon.png"), optimize=True)
    print("wrote PWA icons in", WEB)


if __name__ == "__main__":
    main()

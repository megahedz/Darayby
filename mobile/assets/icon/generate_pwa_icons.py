#!/usr/bin/env python3
"""Generate the app/PWA/launcher icons — the ضرايبي brand mark.

The mark (same artwork as `HesabatakLogo` / `_LogoPainter` in the app):
a deep-navy rounded tile, a gold check mark, a white slash and a white
percent ring.

Outputs:
  * mobile/web/icons/Icon-192.png, Icon-512.png              — rounded, "any"
  * mobile/web/icons/Icon-maskable-192.png, ...-512.png       — full-bleed
  * mobile/web/apple-touch-icon.png (180), mobile/web/favicon.png (64)
  * mobile/assets/icon/icon.png (1024) — app icon source
  * mobile/assets/icon/icon_foreground.png — adaptive foreground (safe zone)
  * mobile/assets/icon/logo.png — horizontal lockup (icon + ضرايبي + DARAYBY)
  * the built web copies (site/public, backend/app/static/web)
  * backend/app/static/logo.jpg — the same lockup on white, used by reports

Usage:  python3 generate_pwa_icons.py   (requires: pip install pillow)
"""
import hashlib
import os
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

try:  # تشكيل الحروف العربية قبل الرسم (نفس ما يفعله مولّد PDF).
    import arabic_reshaper
    from bidi.algorithm import get_display

    def ar(text):
        return get_display(arabic_reshaper.reshape(text))

    HAS_SHAFING = True
except ImportError:  # pragma: no cover - بلا الحزمتين يظهر النص غير متصل
    HAS_SHAFING = False

    def ar(text):
        return text

GRID = 1024.0
NAVY = (22, 44, 74, 255)      # #162C4A — بلاطة العلامة
GOLD = (201, 162, 39, 255)     # #C9A227 — علامة الصح
WHITE = (255, 255, 255, 255)   # الشرطة والنسبة
TEAL = (14, 124, 107)          # #0E7C6B — DARAYBY

HERE = Path(__file__).resolve().parent
MOBILE = HERE.parent.parent
WEB = MOBILE / "web"
ROOT = MOBILE.parent

# نفس المسارات في النسخ المبنية للويب.
BUILT_WEB = [
    WEB,
    ROOT / "site" / "public",
    ROOT / "backend" / "app" / "static" / "web",
]


def _p(value, size, scale):
    """Map a 1024-grid coordinate onto a scaled, centred canvas."""
    return size / 2 + (value - GRID / 2) * (size / GRID) * scale


def _width(value, size, scale):
    return max(1, int(round(value * (size / GRID) * scale)))


def draw_mark(layer, size, scale=1.0):
    """Check + slash + percent ring on a transparent layer (1024 grid)."""
    d = ImageDraw.Draw(layer)

    # علامة الصح — ذهبية بزوايا مستديرة.
    check = [(286.0, 500.0), (386.0, 604.0), (536.0, 404.0)]
    pts = [(_p(x, size, scale), _p(y, size, scale)) for x, y in check]
    check_w = _width(78, size, scale)
    d.line(pts, fill=GOLD, width=check_w, joint="curve")
    r = check_w / 2
    for cx, cy in (pts[0], pts[-1]):
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=GOLD)

    # الشرطة المائلة — بيضاء.
    slash = [(432.0, 812.0), (704.0, 300.0)]
    spts = [(_p(x, size, scale), _p(y, size, scale)) for x, y in slash]
    slash_w = _width(86, size, scale)
    d.line(spts, fill=WHITE, width=slash_w)
    r = slash_w / 2
    for cx, cy in spts:
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=WHITE)

    # حلقة النسبة المئوية — بيضاء بفتحة كحلية.
    cx, cy = _p(706, size, scale), _p(700, size, scale)
    outer = _width(150, size, scale)
    inner = _width(58, size, scale)
    d.ellipse([cx - outer, cy - outer, cx + outer, cy + outer], fill=WHITE)
    d.ellipse([cx - inner, cy - inner, cx + inner, cy + inner], fill=NAVY)
    return layer


def rounded_icon(size, supersample=4):
    """The app icon: a rounded navy tile with transparent corners."""
    big = size * supersample
    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, big - 1, big - 1], radius=int(big * 0.225), fill=255
    )
    tile = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    tile.paste(Image.new("RGBA", (big, big), NAVY), (0, 0), mask)
    draw_mark(tile, big)
    return tile.resize((size, size), Image.LANCZOS)


def maskable_icon(size, supersample=4):
    """Full-bleed navy square with the artwork inside the 80% safe circle."""
    big = size * supersample
    tile = Image.new("RGBA", (big, big), NAVY)
    draw_mark(tile, big, scale=0.72)
    return tile.resize((size, size), Image.LANCZOS)


def foreground_icon(size, supersample=3):
    """Adaptive-icon foreground: the navy tile inside the 70% safe zone.

    الخلفية البيضاء للـ adaptive icon تظهر حوالين البلاطة، فالبلاطة نفسها لازم
    تكون كاملة (مش الرسم الأبيض لوحده، وإلا الشرطة البيضاء تختفي).
    """
    inner = int(size * 0.70)
    tile = rounded_icon(inner, supersample=supersample)
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    offset = (size - inner) // 2
    canvas.paste(tile, (offset, offset), tile)
    return canvas


def lockup(width=1600, height=520, jpeg=False):
    """Horizontal logo: icon + «ضرايبي» + DARAYBY (same layout as the brand)."""
    icon_size = 800
    gap = 110
    fonts = HERE.parent / "fonts"
    arabic = ImageFont.truetype(
        str(fonts / "ibm-plex-sans-arabic-bold.ttf"), int(icon_size * 0.36)
    )
    latin = ImageFont.truetype(
        str(fonts / "ibm-plex-sans-arabic-semibold.ttf"), int(icon_size * 0.135)
    )

    probe = ImageDraw.Draw(Image.new("RGBA", (10, 10)))
    word = ar("ضرايبي")
    abox = probe.textbbox((0, 0), word, font=arabic)
    latin_text = " ".join("DARAYBY")
    lbox = probe.textbbox((0, 0), latin_text, font=latin)
    text_w = max(abox[2] - abox[0], lbox[2] - lbox[0])

    layer = Image.new("RGBA", (icon_size + gap + text_w + 40, icon_size + 40), (0, 0, 0, 0))
    icon_x = layer.width - 20 - icon_size          # RTL: الأيقونة على اليمين
    layer.paste(rounded_icon(icon_size, supersample=2), (icon_x, 20), rounded_icon(icon_size, supersample=2))

    d = ImageDraw.Draw(layer)
    right = icon_x - gap
    d.text(
        (right - (abox[2] - abox[0]) - abox[0],
         layer.height * 0.50 - (abox[3] + abox[1]) / 2 - 24),
        word, font=arabic, fill=NAVY,
    )
    d.text(
        (right - (lbox[2] - lbox[0]) - lbox[0], layer.height * 0.50 + 128),
        latin_text, font=latin, fill=TEAL,
    )

    content = layer.crop(layer.getbbox())
    fit = min((width * 0.88) / content.width, (height * 0.78) / content.height)
    content = content.resize(
        (max(1, int(content.width * fit)), max(1, int(content.height * fit))), Image.LANCZOS
    )
    img = Image.new("RGBA", (width, height), (255, 255, 255, 255))
    img.paste(
        content,
        ((width - content.width) // 2, (height - content.height) // 2),
        content,
    )
    return img.convert("RGB") if jpeg else img


def sync_service_worker_hashes(base):
    """Update the file hashes Flutter's service worker uses for its cache.

    The per-file hash is the MD5 of the file content (verified against the
    hashes committed for the previous icons) — بلا تحديثها، التطبيق المثبّت
    يفضل يعرض الأيقونة القديمة من الكاش.
    """
    sw = base / "flutter_service_worker.js"
    if not sw.is_file():
        return
    source = sw.read_text(encoding="utf-8")

    def fix(match):
        name, digest = match.group(1), match.group(2)
        target = base / name
        if not target.is_file():
            return match.group(0)
        fresh = hashlib.md5(target.read_bytes()).hexdigest()
        if fresh == digest:
            return match.group(0)
        return f'"{name}": "{fresh}"'

    updated = re.sub(r'"([^"]+)": "([0-9a-f]{32})"', fix, source)
    if updated != source:
        sw.write_text(updated, encoding="utf-8")


def main():
    for base in BUILT_WEB:
        icons = base / "icons"
        icons.mkdir(parents=True, exist_ok=True)
        rounded_icon(512).save(icons / "Icon-512.png", optimize=True)
        rounded_icon(192).save(icons / "Icon-192.png", optimize=True)
        maskable_icon(512).save(icons / "Icon-maskable-512.png", optimize=True)
        maskable_icon(192).save(icons / "Icon-maskable-192.png", optimize=True)
        maskable_icon(180).convert("RGB").save(base / "apple-touch-icon.png", optimize=True)
        rounded_icon(64).save(base / "favicon.png", optimize=True)

        # نسخة الأيقونة المدمجة داخل التطبيق (Flutter web assets).
        asset_icons = base / "assets" / "assets" / "icon"
        if asset_icons.is_dir():
            rounded_icon(1024).convert("RGB").save(asset_icons / "icon.png", optimize=True)
            foreground_icon(1024).save(asset_icons / "icon_foreground.png", optimize=True)

    for base in BUILT_WEB:
        sync_service_worker_hashes(base)

    rounded_icon(1024).save(HERE / "icon.png", optimize=True)
    foreground_icon(1024).save(HERE / "icon_foreground.png", optimize=True)
    lockup().save(HERE / "logo.png", optimize=True)

    static = ROOT / "backend" / "app" / "static" / "logo.jpg"
    lockup(1400, 420, jpeg=True).save(static, quality=92, optimize=True)
    print("wrote icons for:", ", ".join(str(b) for b in BUILT_WEB))
    print("wrote", static)


if __name__ == "__main__":
    main()

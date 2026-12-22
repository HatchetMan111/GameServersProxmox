#!/usr/bin/env python3
"""Generate the PWA icons for Silverware Game Servers.

Run from anywhere:  python3 proxmox-deployer/tools/make_icons.py
Requires Pillow. Output goes to proxmox-deployer/app/static/icons/.
"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
ICONS = ROOT / "app" / "static" / "icons"

BG_TOP = (13, 17, 23)        # --bs-body-bg
BG_BOTTOM = (22, 27, 33)     # --sidebar-bg
ACCENT = (88, 166, 255)      # --accent-color
DARK = (13, 17, 23)


def background(size: int) -> Image.Image:
    """Vertical gradient background, opaque (required for maskable/apple-touch)."""
    img = Image.new("RGB", (1, size))
    px = img.load()
    for y in range(size):
        t = y / max(size - 1, 1)
        px[0, y] = tuple(round(BG_TOP[i] + (BG_BOTTOM[i] - BG_TOP[i]) * t) for i in range(3))
    return img.resize((size, size))


def glyph(size: int, scale: float = 1.0) -> Image.Image:
    """Gamepad glyph centred in a size×size transparent canvas."""
    # Draw at 1024 and downscale for clean edges.
    s = 1024
    layer = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    # Body + handles
    d.ellipse([150, 420, 480, 780], fill=ACCENT + (255,))
    d.ellipse([544, 420, 874, 780], fill=ACCENT + (255,))
    d.rounded_rectangle([190, 300, 834, 650], radius=160, fill=ACCENT + (255,))
    # D-pad
    d.rounded_rectangle([305, 400, 385, 580], radius=30, fill=DARK + (255,))
    d.rounded_rectangle([255, 450, 435, 530], radius=30, fill=DARK + (255,))
    # Face buttons
    for cx, cy in ((665, 405), (715, 462), (665, 520), (615, 462)):
        d.ellipse([cx - 24, cy - 24, cx + 24, cy + 24], fill=DARK + (255,))
    # Optional scale around the centre (keeps the maskable glyph in the safe zone)
    if scale != 1.0:
        box = round(s * scale)
        layer = layer.resize((box, box), Image.LANCZOS)
        canvas = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        canvas.paste(layer, ((s - box) // 2, (s - box) // 2), layer)
        layer = canvas
    if size != s:
        layer = layer.resize((size, size), Image.LANCZOS)
    return layer


def make(size: int, scale: float = 1.0) -> Image.Image:
    img = background(size).convert("RGBA")
    img.alpha_composite(glyph(size, scale))
    return img.convert("RGB")


def main() -> None:
    ICONS.mkdir(parents=True, exist_ok=True)
    make(192).save(ICONS / "icon-192.png", optimize=True)
    make(512).save(ICONS / "icon-512.png", optimize=True)
    make(512, scale=0.86).save(ICONS / "icon-maskable-512.png", optimize=True)
    make(180).save(ICONS / "apple-touch-icon-180.png", optimize=True)
    make(32).save(ICONS / "favicon-32.png", optimize=True)
    # Multi-size .ico for /favicon.ico
    ico = make(256)
    ico.save(ICONS / "favicon.ico", sizes=[(16, 16), (32, 32), (48, 48)])
    print(f"wrote icons to {ICONS}")


if __name__ == "__main__":
    main()

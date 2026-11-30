"""Draws the tray icons (a white VR headset on a rounded tile) as multi-size .ico files into ../Assets.

  steamvrmode-on    green tile  = watcher switched on and running
  steamvrmode-off   grey tile   = switched off
  steamvrmode-warn  amber tile  = switched on but not running (starting, or something stopped it)

Run: python tools/make_icons.py   (needs Pillow)
"""
from pathlib import Path

from PIL import Image, ImageDraw

ASSETS = Path(__file__).resolve().parents[1] / "Assets"
SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256]
SS = 8

VARIANTS = {
    "steamvrmode-on": ((0x4A, 0xE0, 0x8A), (0x0F, 0x9A, 0x4E)),
    "steamvrmode-off": ((0xA8, 0xA8, 0xB0), (0x60, 0x60, 0x6A)),
    "steamvrmode-warn": ((0xFF, 0xC8, 0x4A), (0xE0, 0x82, 0x0A)),
}
WHITE = (0xFF, 0xFF, 0xFF, 0xFF)
LENS = (0x1A, 0x14, 0x22, 0xFF)


def draw(size, top, bottom):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    # vertical gradient tile, rounded
    grad = Image.new("RGBA", (s, s))
    gd = ImageDraw.Draw(grad)
    for y in range(s):
        t = y / (s - 1)
        gd.line([(0, y), (s, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, s - 1, s - 1], radius=round(s * 0.22), fill=255)
    img.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(img)
    # headset body
    bx0, by0, bx1, by1 = s * 0.10, s * 0.30, s * 0.90, s * 0.72
    d.rounded_rectangle([bx0, by0, bx1, by1], radius=round(s * 0.13), fill=WHITE)
    # nose cut-out
    d.ellipse([s * 0.40, s * 0.58, s * 0.60, s * 0.84], fill=(0, 0, 0, 0))
    # strap stubs
    d.rectangle([s * 0.02, s * 0.44, s * 0.12, s * 0.56], fill=WHITE)
    d.rectangle([s * 0.88, s * 0.44, s * 0.98, s * 0.56], fill=WHITE)
    # lenses (big enough to read at 16 px)
    d.rounded_rectangle([s * 0.18, s * 0.38, s * 0.45, s * 0.58], radius=round(s * 0.07), fill=LENS)
    d.rounded_rectangle([s * 0.55, s * 0.38, s * 0.82, s * 0.58], radius=round(s * 0.07), fill=LENS)
    # the nose cut-out also punched through the tile; put the tile colour back there
    hole = Image.new("L", (s, s), 0)
    ImageDraw.Draw(hole).ellipse([s * 0.40, s * 0.58, s * 0.60, s * 0.84], fill=255)
    hole = Image.composite(hole, Image.new("L", (s, s), 0), mask)
    img.paste(grad, (0, 0), hole)
    return img.resize((size, size), Image.LANCZOS)


def main():
    ASSETS.mkdir(parents=True, exist_ok=True)
    for name, (top, bottom) in VARIANTS.items():
        frames = [draw(n, top, bottom) for n in SIZES]
        frames[-1].save(ASSETS / f"{name}.ico", format="ICO", sizes=[(n, n) for n in SIZES], append_images=frames[:-1])
        print("wrote", f"{name}.ico")


if __name__ == "__main__":
    main()

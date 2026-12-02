"""Draws assets/dmg/background.png (700x400) and background@2x.png for the disk image window.

Run through `make dmg-background` (Pillow only); the PNGs are committed, so `make dmg` needs no image toolchain.
Palette follows the app (Theme.swift: bg #0d1117, accentLine #1d6fb8). Finder draws the icon captions in black over a
background picture, even in dark mode (measured on macOS 27): the dark header fades to a light field by y = 150, so no edge
runs near the icons or their captions, wherever Finder puts them.

Layout contract with scripts/make-dmg.sh: the app icon is centred at (190, 185), the Applications link at (510, 185),
icons are 92 px: the lane between them (x 250...450, y 140...230) and the two icon boxes stay empty. The path bar of
Finder eats the lower 28 px of the window, so nothing is drawn below y = 370.
"""
from PIL import Image, ImageDraw, ImageFont
import sys

W, H = 700, 400
APP, APPS, ICON = (190, 185), (510, 185), 92
LANE = (250, 140, 450, 230)
BG, FIELD, ACCENT, TEXT, FAINT = "#0d1117", "#e9eef4", "#1d6fb8", "#e6edf3", "#6b7785"
FADE = (70, 150)  # the header fades from BG to FIELD between these rows

# Everything drawn, as boxes, so the clear lane can be checked before anything is rendered.
ARROW = (300, 170, 400, 200)
TITLE = (0, 26, W, 80)
HINT = (0, 300, W, 340)


def check_clear_lane() -> None:
    boxes = {"title": TITLE, "hint": HINT}
    icon_boxes = [(c[0] - ICON // 2 - 10, c[1] - ICON // 2 - 10, c[0] + ICON // 2 + 10, c[1] + ICON // 2 + 28) for c in (APP, APPS)]
    offenders = []
    for name, (x0, y0, x1, y1) in boxes.items():
        for ib in icon_boxes + [LANE]:
            if x0 < ib[2] and x1 > ib[0] and y0 < ib[3] and y1 > ib[1]:
                offenders.append(f"{name} {boxes[name]} crosses {ib}")
        if y1 > H - 28:
            offenders.append(f"{name} {boxes[name]} reaches the path bar (y > {H - 28})")
    ax0, ay0, ax1, ay1 = ARROW
    if not (LANE[0] <= ax0 and ax1 <= LANE[2] + 0 and LANE[1] <= ay0 and ay1 <= LANE[3]):
        offenders.append(f"arrow {ARROW} leaves the lane {LANE}")
    if offenders:
        sys.exit("the artwork would collide with the icons:\n  " + "\n  ".join(offenders))


def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    for path in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        try:
            f = ImageFont.truetype(path, size)
            if bold:
                try:
                    f.set_variation_by_name("Bold")
                except Exception:
                    pass
            return f
        except Exception:
            continue
    return ImageFont.load_default()


def render(scale: int) -> Image.Image:
    s = scale
    img = Image.new("RGB", (W * s, H * s), BG)
    d = ImageDraw.Draw(img)
    # The dark header fades (smoothstep) into the light field the icons and their black captions sit on.
    top, bottom = [int(BG[i:i + 2], 16) for i in (1, 3, 5)], [int(FIELD[i:i + 2], 16) for i in (1, 3, 5)]
    for y in range(H * s):
        t = min(max((y / s - FADE[0]) / (FADE[1] - FADE[0]), 0), 1)
        t = t * t * (3 - 2 * t)
        d.line((0, y, W * s, y), fill=tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    # The wordmark.
    title, sub = "Fountain Studio", "Drag the app onto Applications"
    f1, f2 = font(30 * s, True), font(13 * s)
    d.text((W * s / 2, 52 * s), title, font=f1, fill=TEXT, anchor="mm")
    d.text((W * s / 2, 318 * s), sub, font=f2, fill=FAINT, anchor="mm")
    # The arrow (inside the lane).
    x0, y, x1 = ARROW[0] * s, 185 * s, ARROW[2] * s
    d.line((x0, y, x1 - 8 * s, y), fill=ACCENT, width=3 * s)
    d.polygon([(x1, y), (x1 - 16 * s, y - 11 * s), (x1 - 16 * s, y + 11 * s)], fill=ACCENT)
    return img


if __name__ == "__main__":
    check_clear_lane()
    out = sys.argv[1] if len(sys.argv) > 1 else "assets/dmg"
    render(1).save(f"{out}/background.png", dpi=(72, 72))
    render(2).save(f"{out}/background@2x.png", dpi=(144, 144))
    print(f"wrote {out}/background.png and background@2x.png")

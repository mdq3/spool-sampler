#!/usr/bin/env python3
"""Side-by-side sheets of each screen across the layout devices (see docs/LAYOUT_TESTING.md).

Reads build/screenshots/<folder>/<NN-screen>.png and writes build/screenshots/compare/<group>/<NN-screen>.png: one
sheet per group (phones, duo, ipads, windows) and screen. Every shot is scaled by its size in points, so a sheet shows
true relative sizes, landscape and portrait alike. Folders that don't exist are skipped.
Needs Pillow (pip install pillow).
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "screenshots"))
# group -> [(folder, label, screen scale)], smallest to largest. Points are read off each screenshot: pixels / scale.
GROUPS = {
    "phones": [
        ("se-3", "iPhone SE", 2),
        ("13-mini", "13 mini", 2.88),  # native scale: 1080 px wide for 375 pt
        ("17e", "iPhone 17e", 3),
        ("17", "iPhone 17", 3),
        ("15-pro-max", "15 Pro Max", 3),
        ("18-pro-max", "18 Pro Max", 3),
    ],
    "duo": [
        ("duo-closed", "Duo closed", 3),
        ("duo-open", "Duo open", 3),
    ],
    "ipads": [
        ("ipad-mini", "iPad mini", 2),
        ("ipad-9", "iPad 9th gen", 2),
        ("ipad-a16", "iPad (A16)", 2),
        ("ipad-pro-13", "iPad Pro 13", 2),
        ("ipad-mini-l", "iPad mini", 2),
        ("ipad-pro-13-l", "iPad Pro 13", 2),
    ],
    # Screenshots of the whole screen, the window where it was tiled: they show where the window sits.
    "windows": [
        ("win-pro-13-slideover", "Slide Over", 2),
        ("win-mini-half", "mini 1/2", 2),
        ("win-pro-13-half", "Pro 13 1/2", 2),
        ("win-pro-13-half-l", "Pro 13 1/2", 2),
        ("win-pro-13-top", "Pro 13 top 1/2", 2),
    ],
}
HEIGHT = 900  # pixels for the tallest shot on a sheet
GAP = 30


def sheet(group, devices, screen, font):
    shots = []
    for folder, label, scale in devices:
        path = os.path.join(ROOT, folder, screen)
        if os.path.exists(path):
            im = Image.open(path).convert("RGB")
            shots.append((im, f"{label} {round(im.width / scale)}x{round(im.height / scale)}", scale))
    if not shots:
        return
    tallest = max(im.height / scale for im, _, scale in shots)  # points
    k = HEIGHT / tallest  # sheet pixels per point
    sized = [(im.resize((int(im.width / scale * k), int(im.height / scale * k))), label) for im, label, scale in shots]
    # A column is as wide as its shot or its label, whichever is wider (narrow windows have long labels).
    widths = [max(im.width, int(font.getlength(label))) for im, label in sized]
    out = Image.new("RGB", (sum(widths) + GAP * (len(sized) + 1), HEIGHT + 90), (40, 38, 34))
    draw = ImageDraw.Draw(out)
    x = GAP
    for (im, label), width in zip(sized, widths):
        out.paste(im, (x, 70 + HEIGHT - im.height))
        draw.text((x, 20), label, fill=(230, 220, 200), font=font)
        x += width + GAP
    path = os.path.join(ROOT, "compare", group, screen)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    out.save(path)
    print(path)


def main():
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 26)
    except OSError:
        font = ImageFont.load_default()
    for group, devices in GROUPS.items():
        present = [d for d in devices if os.path.isdir(os.path.join(ROOT, d[0]))]
        screens = sorted({f for d in present for f in os.listdir(os.path.join(ROOT, d[0])) if f.endswith(".png")})
        for screen in screens:
            sheet(group, present, screen, font)


if __name__ == "__main__":
    main()

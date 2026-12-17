#!/usr/bin/env python3
"""Side-by-side sheets of each screen across the baseline layout devices (see docs/LAYOUT_TESTING.md).

Reads build/screenshots/<device>/<NN-screen>.png and writes build/screenshots/compare/<NN-screen>.png, each phone
scaled by its screen height in points so the sheets show true relative size. Devices without a folder are skipped.
Needs Pillow (pip install pillow).
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "build", "screenshots"))
# folder, label, screen height in points: smallest to largest
DEVICES = [
    ("se-3", "iPhone SE 375x667", 667),
    ("13-mini", "13 mini 375x812", 812),
    ("17e", "iPhone 17e 390x844", 844),
    ("17", "iPhone 17 402x874", 874),
    ("15-pro-max", "15 Pro Max 430x932", 932),
    ("18-pro-max", "18 Pro Max 440x956", 956),
]
HEIGHT = 900  # pixels for the tallest phone
GAP = 30


def main():
    present = [d for d in DEVICES if os.path.isdir(os.path.join(ROOT, d[0]))]
    screens = sorted({f for d in present for f in os.listdir(os.path.join(ROOT, d[0])) if f.endswith(".png")})
    out = os.path.join(ROOT, "compare")
    os.makedirs(out, exist_ok=True)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 26)
    except OSError:
        font = ImageFont.load_default()
    tallest = max(d[2] for d in DEVICES)
    for screen in screens:
        shots = []
        for folder, label, points in present:
            path = os.path.join(ROOT, folder, screen)
            if not os.path.exists(path):
                continue
            im = Image.open(path).convert("RGB")
            h = int(HEIGHT * points / tallest)
            shots.append((im.resize((int(im.width * h / im.height), h)), label))
        if not shots:
            continue
        sheet = Image.new("RGB", (sum(i.width for i, _ in shots) + GAP * (len(shots) + 1), HEIGHT + 90), (40, 38, 34))
        draw = ImageDraw.Draw(sheet)
        x = GAP
        for im, label in shots:
            sheet.paste(im, (x, 70 + HEIGHT - im.height))
            draw.text((x, 20), label, fill=(230, 220, 200), font=font)
            x += im.width + GAP
        sheet.save(os.path.join(out, screen))
        print(os.path.join(out, screen))


if __name__ == "__main__":
    main()

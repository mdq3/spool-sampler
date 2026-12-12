#!/usr/bin/env python3
"""Render svg/*.svg to png/ (via macOS Quick Look), build overview.png and loops.png, and install
png/AppIcon.png into the app's asset catalog.

    python3 make_icons.py && python3 make_loops.py && python3 make_sheet.py
"""
import glob
import os
import shutil
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
SIBLINGS = {
    "Scanvas": "../../../scanvas/Scanvas/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
    "Chord Machine": "../../../chord-machine/ChordMachine/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
}
APPICONSET = "../../App/Assets.xcassets/AppIcon.appiconset"
CONCEPTS = ["spool", "deck", "cassette", "slices", "stack"]
PALETTES = ["pink", "coral", "violet"]


def render_all():
    out = os.path.join(HERE, "png")
    os.makedirs(out, exist_ok=True)
    tmp = tempfile.mkdtemp()
    subprocess.run(["qlmanage", "-t", "-s", "1024", "-o", tmp, *glob.glob(os.path.join(HERE, "svg", "*.svg"))],
                   check=True, capture_output=True)
    for f in glob.glob(os.path.join(tmp, "*.svg.png")):
        Image.open(f).convert("RGB").save(os.path.join(out, os.path.basename(f).replace(".svg.png", ".png")))
    shutil.rmtree(tmp)
    icon = os.path.join(out, "AppIcon.png")
    if os.path.exists(icon):
        shutil.copy(icon, os.path.join(HERE, APPICONSET, "AppIcon.png"))


def masked(img, size):
    """Downscale and apply an iOS-style rounded-rect mask (approximation of the squircle)."""
    img = img.convert("RGB").resize((size, size), Image.LANCZOS)
    m = Image.new("L", (size * 4, size * 4), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, size * 4 - 1, size * 4 - 1), radius=int(size * 4 * 0.2237), fill=255)
    out = Image.new("RGBA", (size, size))
    out.paste(img, (0, 0), m.resize((size, size), Image.LANCZOS))
    return out


def font(sz):
    for p in ("/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/Menlo.ttc"):
        if os.path.exists(p):
            return ImageFont.truetype(p, sz)
    return ImageFont.load_default()


def sheet():
    T, G, L = 220, 36, 170  # tile, gap, left label column
    bg = (18, 18, 20)
    rows = len(CONCEPTS) + 1
    W = L + len(PALETTES) * (T + G) + G + 3 * (76 + 24) + 40
    H = G + rows * (T + G) + 30
    im = Image.new("RGB", (W, H), bg)
    d = ImageDraw.Draw(im)
    f, fs = font(22), font(16)
    # header row: siblings for reference
    y = G
    d.text((G, y + T / 2 - 12), "family", fill=(150, 150, 150), font=f)
    x = L
    for name, rel in SIBLINGS.items():
        p = os.path.normpath(os.path.join(HERE, rel))
        if os.path.exists(p):
            im.paste(masked(Image.open(p), T), (x, y), masked(Image.open(p), T))
            d.text((x, y + T + 4), name, fill=(120, 120, 120), font=fs)
        x += T + G
    y += T + G
    for c in CONCEPTS:
        d.text((G, y + T / 2 - 12), c, fill=(220, 220, 220), font=f)
        x = L
        for pal in PALETTES:
            ic = masked(Image.open(os.path.join(HERE, "png", f"{c}-{pal}.png")), T)
            im.paste(ic, (x, y), ic)
            x += T + G
        # home-screen sized previews (60pt @ ~1.25 for legibility) next to the siblings
        x += G
        for p in [os.path.normpath(os.path.join(HERE, r)) for r in SIBLINGS.values()] + \
                 [os.path.join(HERE, "png", f"{c}-pink.png")]:
            if os.path.exists(p):
                ic = masked(Image.open(p), 76)
                im.paste(ic, (x, y + (T - 76) // 2), ic)
            x += 76 + 24
        y += T + G
    for i, pal in enumerate(PALETTES):
        d.text((L + i * (T + G), H - 40), pal, fill=(150, 150, 150), font=fs)
    d.text((L + len(PALETTES) * (T + G) + G, H - 40), "at home-screen size, with siblings",
           fill=(150, 150, 150), font=fs)
    im.save(os.path.join(HERE, "overview.png"))


LOOPS = ["loop-reels", "loop-pendant", "loop-eight", "loop-track", "loop-triangle"]


def loop_sheet():
    """Front-view loop concepts next to the current app icon, large and at home-screen size."""
    T, G, S = 260, 36, 76
    names = ["AppIcon"] + LOOPS
    W = G + len(names) * (T + G)
    H = G + T + 50 + S + 2 * G
    im = Image.new("RGB", (W, H), (18, 18, 20))
    d = ImageDraw.Draw(im)
    for i, n in enumerate(names):
        p = os.path.join(HERE, "png", f"{n}.png")
        if not os.path.exists(p):
            continue
        x = G + i * (T + G)
        ic = masked(Image.open(p), T)
        im.paste(ic, (x, G), ic)
        d.text((x, G + T + 8), "current" if n == "AppIcon" else n, fill=(170, 170, 170), font=font(18))
        sm = masked(Image.open(p), S)
        im.paste(sm, (x + (T - S) // 2, G + T + 50), sm)
    im.save(os.path.join(HERE, "loops.png"))


if __name__ == "__main__":
    render_all()
    sheet()
    loop_sheet()

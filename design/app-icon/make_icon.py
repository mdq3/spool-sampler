#!/usr/bin/env python3
"""Draw the Spool app icon and install it into the app's asset catalog.

Two reels with the tape loop pulled down round a capstan below them, drawn front-on in the
sibling apps' style (Scanvas, Chord Machine): a flat, very dark background tinted toward the
accent, and the drawing in that accent with round "node" dots.

    python3 make_icon.py    # writes svg/AppIcon.svg and App/Assets.xcassets/.../AppIcon.png

Rendering uses macOS Quick Look (qlmanage) and Pillow. The header logo
(App/UI/SpoolLogo.swift) is the same reels, but its artwork comes from the fold-instruments repo.
"""
import glob
import math
import os
import shutil
import subprocess
import tempfile

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
APPICONSET = os.path.join(HERE, "../../App/Assets.xcassets/AppIcon.appiconset")

SIZE = 1024
STROKE = 20
NODE = 34
ACCENT, BG = "#FF5A4E", "#220C0A"  # coral; background ~ accent hue at very low lightness
TARGET_W, TARGET_H = 800, 760  # max artwork extent, matching the sibling icons (~78% of the canvas)

# Geometry in a y-up plane centred on the canvas: ((centre), radius)
REEL_L = ((-205, 110), 165)
REEL_R = ((205, 110), 165)
CAPSTAN = ((0, -300), 55)

K = 1.0  # geometry scale, fitted by main() so the drawing fills TARGET_W x TARGET_H


class Svg:
    def __init__(self, accent, bg):
        self.accent, self.bg = accent, bg
        self.items = []
        self.bbox = [1e9, 1e9, -1e9, -1e9]

    def _grow(self, pts, pad):
        for x, y in pts:
            b = self.bbox
            b[0], b[1] = min(b[0], x - pad), min(b[1], y - pad)
            b[2], b[3] = max(b[2], x + pad), max(b[3], y + pad)

    def poly(self, pts, fill=None, stroke=True, width=STROKE):
        self._grow(pts, width / 2 if stroke else 0)
        s = f'stroke="{self.accent}" stroke-width="{width}"' if stroke else 'stroke="none"'
        points = " ".join(f"{x:.1f},{y:.1f}" for x, y in pts)
        self.items.append(f'<polygon points="{points}" fill="{fill or "none"}" {s} '
                          'stroke-linejoin="round" stroke-linecap="round"/>')

    def solid(self, pts):
        self.poly(pts, fill=self.accent, stroke=False)

    def dot(self, p, r=NODE):
        self._grow([p], r)
        self.items.append(f'<circle cx="{p[0]:.1f}" cy="{p[1]:.1f}" r="{r}" fill="{self.accent}"/>')

    def render(self):
        # centre the drawing (optically: a touch above true centre reads as centred)
        b = self.bbox
        dx = SIZE / 2 - (b[0] + b[2]) / 2
        dy = SIZE / 2 - (b[1] + b[3]) / 2 - 8
        body = "\n    ".join(self.items)
        return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" '
                f'viewBox="0 0 {SIZE} {SIZE}">\n  <rect width="{SIZE}" height="{SIZE}" '
                f'fill="{self.bg}"/>\n  <g transform="translate({dx:.1f} {dy:.1f})">\n    '
                f'{body}\n  </g>\n</svg>\n')


def scr(p):
    return (SIZE / 2 + K * p[0], SIZE / 2 - K * p[1])


def arc(c, r, a0, a1):
    """Points on a circle from angle a0 to a1 (radians, CCW in y-up space)."""
    n = max(4, int(abs(a1 - a0) * r / 6))
    return [scr((c[0] + r * math.cos(a0 + (a1 - a0) * i / n),
                 c[1] + r * math.sin(a0 + (a1 - a0) * i / n))) for i in range(n + 1)]


def tangent(ca, ra, cb, rb):
    """Angle (on both circles) of the outer-right tangent from circle A to circle B."""
    dx, dy = cb[0] - ca[0], cb[1] - ca[1]
    return math.atan2(dy, dx) - math.acos((ra - rb) / math.hypot(dx, dy))


def belt(circles):
    """Closed tape path wrapped CCW round the outside of circles listed in CCW order."""
    k = len(circles)
    tans = [tangent(*circles[i], *circles[(i + 1) % k]) for i in range(k)]
    pts = []
    for i, (c, r) in enumerate(circles):
        a_in, a_out = tans[i - 1], tans[i]
        while a_out < a_in:
            a_out += 2 * math.pi
        pts += arc(c, r, a_in, a_out)
    return pts


def reel(svg, c, r, spokes=3, rot=math.pi / 2):
    """Front-on reel: rim, spoke windows, hub node."""
    svg.poly(arc(c, r, 0, 2 * math.pi), fill=svg.bg)
    for k in range(spokes):
        a = rot + 2 * math.pi * k / spokes
        w = math.pi / spokes * 0.62
        svg.solid(arc(c, r * 0.8, a - w, a + w) + arc(c, r * 0.4, a + w * 0.75, a - w * 0.75))
    svg.dot(scr(c), NODE * 0.8)


def draw(svg):
    svg.poly(belt([CAPSTAN, REEL_R, REEL_L]))
    for c, r in (REEL_L, REEL_R):
        reel(svg, c, r)
    svg.poly(arc(CAPSTAN[0], CAPSTAN[1], 0, 2 * math.pi), fill=svg.bg)
    svg.dot(scr(CAPSTAN[0]), NODE * 0.7)
    return svg


def main():
    global K
    for _ in range(3):  # strokes/nodes don't scale, so converge in a few passes
        b = draw(Svg("#fff", "#000")).bbox
        K *= min(TARGET_W / (b[2] - b[0]), TARGET_H / (b[3] - b[1]))
    svg_path = os.path.join(HERE, "svg", "AppIcon.svg")
    os.makedirs(os.path.dirname(svg_path), exist_ok=True)
    with open(svg_path, "w") as f:
        f.write(draw(Svg(ACCENT, BG)).render())

    tmp = tempfile.mkdtemp()
    try:
        subprocess.run(["qlmanage", "-t", "-s", str(SIZE), "-o", tmp, svg_path],
                       check=True, capture_output=True)
        png = glob.glob(os.path.join(tmp, "*.png"))[0]
        # the App Store rejects icons with an alpha channel
        Image.open(png).convert("RGB").save(os.path.join(APPICONSET, "AppIcon.png"))
    finally:
        shutil.rmtree(tmp)


if __name__ == "__main__":
    main()

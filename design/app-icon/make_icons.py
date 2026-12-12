#!/usr/bin/env python3
"""Generate Spool app-icon concepts as 1024x1024 SVGs.

Style matches the sibling apps (Scanvas, Chord Machine): a flat, very dark background tinted
toward one accent colour, and an isometric wireframe drawn in that accent with round "node"
dots on the corners.

    python3 make_icons.py            # writes svg/*.svg
"""
import math
import os

SIZE = 1024
C30 = math.cos(math.radians(30))
STROKE = 20
NODE = 34

PALETTES = {
    # name: (accent, background)  background ~ accent hue at very low lightness
    "pink": ("#FA6BAD", "#200A15"),
    "coral": ("#FF5A4E", "#220C0A"),
    "violet": ("#A98BFF", "#130E24"),
    "orange": ("#FF9433", "#1F1208"),  # the app's track-1 amber
}

# The chosen app icon: (concept, palette, mirrored left-to-right), or None when the app icon
# comes from make_loops.py instead
APP_ICON = None


FIT = 1.0  # scale multiplier set per concept by main() so every drawing fills the same footprint
TARGET_W, TARGET_H = 800, 760  # max artwork extent, matching the sibling icons (~78% of the canvas)


class Iso:
    """Isometric projection: +x goes down-right, +y goes down-left, +z goes up."""

    def __init__(self, scale, cx, cy):
        self.s, self.cx, self.cy = scale * FIT, cx, cy

    def p(self, x, y, z=0.0):
        return (self.cx + (x - y) * C30 * self.s, self.cy + (x + y) * 0.5 * self.s - z * self.s)

    def circle(self, x0, y0, z, r, a0=0.0, a1=2 * math.pi, n=96):
        """A horizontal circle (projected to an ellipse), as points from angle a0 to a1."""
        return [self.p(x0 + r * math.cos(a), y0 + r * math.sin(a), z)
                for a in (a0 + (a1 - a0) * i / n for i in range(n + 1))]


class Svg:
    def __init__(self, accent, bg, mirror=False):
        self.accent, self.bg, self.mirror = accent, bg, mirror
        self.items = []
        self.bbox = [1e9, 1e9, -1e9, -1e9]

    def _grow(self, pts, pad):
        for x, y in pts:
            b = self.bbox
            b[0], b[1] = min(b[0], x - pad), min(b[1], y - pad)
            b[2], b[3] = max(b[2], x + pad), max(b[3], y + pad)

    @staticmethod
    def _pts(pts):
        return " ".join(f"{x:.1f},{y:.1f}" for x, y in pts)

    def poly(self, pts, fill=None, stroke=True, width=STROKE, closed=True):
        self._grow(pts, width / 2 if stroke else 0)
        tag = "polygon" if closed else "polyline"
        f = fill if fill else "none"
        s = f'stroke="{self.accent}" stroke-width="{width}"' if stroke else 'stroke="none"'
        self.items.append(f'<{tag} points="{self._pts(pts)}" fill="{f}" {s} '
                          'stroke-linejoin="round" stroke-linecap="round"/>')

    def face(self, pts, width=STROKE):
        """Opaque face: fill with the background so it hides what is behind it."""
        self.poly(pts, fill=self.bg, width=width)

    def solid(self, pts):
        self.poly(pts, fill=self.accent, stroke=False)

    def line(self, a, b, width=STROKE):
        self.poly([a, b], closed=False, width=width)

    def dot(self, p, r=NODE, fill=None):
        self._grow([p], r)
        self.items.append(f'<circle cx="{p[0]:.1f}" cy="{p[1]:.1f}" r="{r}" '
                          f'fill="{fill or self.accent}"/>')

    def render(self):
        # centre the drawing (optically: a touch above true centre reads as centred)
        b = self.bbox
        dx = SIZE / 2 - (b[0] + b[2]) / 2
        dy = SIZE / 2 - (b[1] + b[3]) / 2 - 8
        # mirror about the canvas centre (applied after centring, so it stays centred)
        flip = f"translate({SIZE} 0) scale(-1 1) " if self.mirror else ""
        body = "\n    ".join(self.items)
        return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" '
                f'viewBox="0 0 {SIZE} {SIZE}">\n  <rect width="{SIZE}" height="{SIZE}" '
                f'fill="{self.bg}"/>\n  <g transform="{flip}translate({dx:.1f} {dy:.1f})">\n    '
                f'{body}\n  </g>\n</svg>\n')


def box(svg, iso, x0, y0, z0, A, B, H, nodes=True, node_r=NODE):
    """Opaque box spanning A along x, B along y (the long screen axis, up-right), H up."""
    P = lambda x, y, z: iso.p(x0 + x, y0 + y, z0 + z)
    top = [P(0, 0, H), P(A, 0, H), P(A, B, H), P(0, B, H)]
    svg.face([P(A, 0, 0), P(A, B, 0), P(A, B, H), P(A, 0, H)])  # +x side (long front face)
    svg.face([P(0, B, 0), P(A, B, 0), P(A, B, H), P(0, B, H)])  # +y side (short end)
    svg.face(top)
    corners = top + [P(A, 0, 0), P(A, B, 0), P(0, B, 0)]
    if nodes:
        for q in corners:
            svg.dot(q, node_r)
    return corners


SIL_L, SIL_R = math.radians(135), math.radians(-45)  # silhouette angles of a horizontal circle


def cylinder(svg, iso, x0, y0, z0, r, h, width=STROKE):
    """Opaque vertical cylinder. Returns its four silhouette points (tl, tr, bl, br)."""
    front_bot = iso.circle(x0, y0, z0, r, SIL_R, SIL_L)
    front_top = iso.circle(x0, y0, z0 + h, r, SIL_L, SIL_R + 2 * math.pi)  # back half... reversed
    front_top = iso.circle(x0, y0, z0 + h, r, SIL_R, SIL_L)[::-1]
    svg.face(front_bot + front_top, width=width)
    svg.poly(iso.circle(x0, y0, z0 + h, r), fill=svg.bg, width=width)
    pt = lambda a, z: iso.p(x0 + r * math.cos(a), y0 + r * math.sin(a), z)
    return pt(SIL_L, z0 + h), pt(SIL_R, z0 + h), pt(SIL_L, z0), pt(SIL_R, z0)


def reel_top(svg, iso, x0, y0, z, r, spokes=3, rot=0.3, hub=True):
    """Reel face on a horizontal plane: spoke windows plus a hub."""
    for k in range(spokes):
        a = rot + 2 * math.pi * k / spokes
        w = math.pi / spokes * 0.62
        pts = (iso.circle(x0, y0, z, r * 0.82, a - w, a + w, n=32)
               + iso.circle(x0, y0, z, r * 0.42, a + w * 0.75, a - w * 0.75, n=16))
        svg.solid(pts)
    if hub:
        svg.dot(iso.p(x0, y0, z), NODE * 0.62)


# --- concepts ----------------------------------------------------------------------------------

def spool(svg):
    """A single tape spool seen from above: flanged reel with spoke windows."""
    iso = Iso(255, 512, 470)
    R, H = 1.0, 0.55
    # tape tail on the floor plane: leaves the spool's front-right and runs down-right
    tail0 = iso.p(R * math.cos(math.radians(-20)), R * math.sin(math.radians(-20)), H * 0.35)
    tl, tr, bl, br = cylinder(svg, iso, 0, 0, 0, R, H)
    svg.poly(iso.circle(0, 0, H, R * 0.9), fill=svg.bg, width=STROKE * 0.55)
    reel_top(svg, iso, 0, 0, H, R * 0.9)
    for q in (tl, tr, bl, br):
        svg.dot(q)
    return svg


def cassette(svg):
    """Isometric cassette: slab with a tape window and two reels on top."""
    iso = Iso(250, 512, 500)
    A, B, H = 1.35, 2.15, 0.36
    x0, y0 = -A / 2, -B / 2
    corners = box(svg, iso, x0, y0, 0, A, B, H, nodes=False)
    P = lambda x, y: iso.p(x0 + x, y0 + y, H)
    svg.poly([P(0.3, 0.34), P(0.98, 0.34), P(0.98, B - 0.34), P(0.3, B - 0.34)], width=STROKE * 0.75)
    for ry in (0.7, B - 0.7):
        svg.poly(iso.circle(x0 + 0.64, y0 + ry, H, 0.23), fill=svg.bg, width=STROKE * 0.75)
        reel_top(svg, iso, x0 + 0.64, y0 + ry, H, 0.2, spokes=3, hub=False)
        svg.dot(iso.p(x0 + 0.64, y0 + ry, H), NODE * 0.5)
    # head opening on the long front (+x) face
    Pf = lambda y, z: iso.p(x0 + A, y0 + y, z)
    svg.poly([Pf(0.5, 0.0), Pf(0.68, H), Pf(B - 0.68, H), Pf(B - 0.5, 0.0)], closed=False,
             width=STROKE * 0.75)
    for q in corners:
        svg.dot(q)
    return svg


def deck(svg):
    """Reel-to-reel: two spools on a plate, tape running down past a head node."""
    iso = Iso(232, 512, 520)
    A, B, H = 1.45, 2.6, 0.5
    x0, y0 = -A / 2, -B / 2
    box(svg, iso, x0, y0, 0, A, B, H, nodes=True)
    r, h = 0.5, 0.2
    cx = x0 + 0.66
    c1, c2 = (cx, y0 + 0.7), (cx, y0 + B - 0.7)
    head = (x0 + A, 0.0)
    for c in (c1, c2):
        cylinder(svg, iso, c[0], c[1], H, r, h)
        reel_top(svg, iso, c[0], c[1], H + h, r)
    # tape: leaves each spool on its front side and meets at the head on the front edge
    t1 = (c1[0] + r * math.cos(math.radians(25)), c1[1] + r * math.sin(math.radians(25)))
    t2 = (c2[0] + r * math.cos(math.radians(-25)), c2[1] + r * math.sin(math.radians(-25)))
    zt = H + h * 0.5
    svg.poly([iso.p(*t1, zt), iso.p(*head, H), iso.p(*t2, zt)], closed=False)
    svg.dot(iso.p(*t1, zt), NODE * 0.55)
    svg.dot(iso.p(*t2, zt), NODE * 0.55)
    svg.dot(iso.p(*head, H), NODE * 1.15)
    return svg


def slices(svg):
    """Chopped tape: a slab whose top shows a waveform cut into slices by node markers."""
    iso = Iso(215, 512, 520)
    A, B, H = 1.25, 3.0, 0.42
    x0, y0 = -A / 2, -B / 2
    corners = box(svg, iso, x0, y0, 0, A, B, H, nodes=False)
    n = 24
    pitch = (B - 0.36) / n
    for i in range(n):
        t = i / (n - 1)
        env = abs(math.sin(t * math.pi * 2.0 + 0.35)) ** 0.8
        jit = 0.6 + 0.4 * abs(math.sin(i * 2.7 + 1.3))
        hw = max(0.06, env * jit) * (A / 2 - 0.15)
        y = y0 + 0.18 + pitch * i + pitch * 0.2
        bw = pitch * 0.6
        xc = x0 + A / 2
        svg.solid([iso.p(xc - hw, y, H), iso.p(xc + hw, y, H),
                   iso.p(xc + hw, y + bw, H), iso.p(xc - hw, y + bw, H)])
    # slice markers: thin lines across the top, each with a node on the front edge
    for ys in (B * 0.25, B * 0.5, B * 0.75):
        svg.line(iso.p(x0, y0 + ys, H), iso.p(x0 + A, y0 + ys, H), width=STROKE * 0.55)
        svg.dot(iso.p(x0 + A, y0 + ys, H), NODE * 0.7)
    for q in corners:
        svg.dot(q)
    return svg


def stack(svg):
    """Thin tape slabs stacked like tracks, each with its own playhead node."""
    iso = Iso(230, 512, 590)
    A, B, H, gap = 1.3, 2.5, 0.2, 0.3
    x0, y0 = -A / 2, -B / 2
    heads = [0.6, 1.75, 1.15]
    for k in range(3):
        z = k * (H + gap)
        c = box(svg, iso, x0, y0, z, A, B, H, nodes=False)
        Pf = lambda y, zz: iso.p(x0 + A, y0 + y, zz)
        svg.dot(Pf(heads[k], z + H / 2), NODE)
    for q in c[:4]:
        svg.dot(q)
    return svg


CONCEPTS = {
    "spool": spool,
    "cassette": cassette,
    "deck": deck,
    "slices": slices,
    "stack": stack,
}


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "svg")
    os.makedirs(out, exist_ok=True)
    global FIT
    for name, fn in CONCEPTS.items():
        FIT = 1.0
        for _ in range(3):  # strokes/nodes don't scale, so converge in a few passes
            b = fn(Svg("#fff", "#000")).bbox
            FIT *= min(TARGET_W / (b[2] - b[0]), TARGET_H / (b[3] - b[1]))
        for pal, (accent, bg) in PALETTES.items():
            with open(os.path.join(out, f"{name}-{pal}.svg"), "w") as f:
                f.write(fn(Svg(accent, bg)).render())
            if APP_ICON and APP_ICON[:2] == (name, pal):
                with open(os.path.join(out, "AppIcon.svg"), "w") as f:
                    f.write(fn(Svg(accent, bg, mirror=APP_ICON[2])).render())


if __name__ == "__main__":
    main()

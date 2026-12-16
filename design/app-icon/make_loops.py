#!/usr/bin/env python3
"""Front-view tape-loop icon concepts, in the same stroke + node style as make_icons.py.

    python3 make_loops.py      # writes svg/loop-*.svg (rendered by make_sheet.py)

Geometry is in a y-up plane centred on the canvas; the Svg helper takes screen points.
"""
import math
import os

from make_icons import NODE, PALETTES, SIZE, STROKE, Svg

PALETTE = "coral"
APP_ICON = "loop-reels"  # written to svg/AppIcon.svg (set make_icons.APP_ICON = None)
K = 1.0  # geometry scale, fitted per concept by main() so every drawing fills the same footprint
TARGET_W, TARGET_H = 800, 760


def scr(p):
    return (SIZE / 2 + K * p[0], SIZE / 2 - K * p[1])


def arc(c, r, a0, a1, n=None):
    """Points on a circle from angle a0 to a1 (radians, CCW in y-up space)."""
    n = n or max(4, int(abs(a1 - a0) * r / 6))
    return [scr((c[0] + r * math.cos(a0 + (a1 - a0) * i / n),
                 c[1] + r * math.sin(a0 + (a1 - a0) * i / n))) for i in range(n + 1)]


def tangent(ca, ra, cb, rb, crossed=False):
    """Outer-right tangent from circle A to circle B (travelling CCW round a belt).

    Returns (angle on A, angle on B) of the tangent points. With crossed=True the line crosses
    between the circles (the tape goes round B the other way, as in a figure eight).
    """
    dx, dy = cb[0] - ca[0], cb[1] - ca[1]
    D, th = math.hypot(dx, dy), math.atan2(dy, dx)
    if not crossed:
        a = th - math.acos((ra - rb) / D)
        return a, a
    a = th - math.acos((ra + rb) / D)
    return a, a + math.pi


def belt(circles, corners=None):
    """Closed tape path wrapped CCW round the outside of circles listed in CCW order.

    If corners is a list, the tangent points (where the tape meets each circle) are appended.
    """
    k = len(circles)
    tans = [tangent(*circles[i], *circles[(i + 1) % k]) for i in range(k)]
    if corners is not None:
        for i in range(k):
            for (c, r), a in ((circles[i], tans[i][0]), (circles[(i + 1) % k], tans[i][1])):
                if r >= 70:  # on small capstans the two nodes would collide
                    corners.append(scr((c[0] + r * math.cos(a), c[1] + r * math.sin(a))))
    pts = []
    for i in range(k):
        c, r = circles[i]
        a_in = tans[i - 1][1]
        a_out = tans[i][0]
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


def roller(svg, c, r):
    svg.poly(arc(c, r, 0, 2 * math.pi), fill=svg.bg)
    svg.dot(scr(c), NODE * 0.7)


def tape(svg, circles, nodes=True, node_r=NODE * 0.75):
    """Draw the loop round circles, with nodes where the tape leaves each one."""
    corners = []
    svg.poly(belt(circles, corners), closed=True)
    return corners if nodes else []


# --- concepts ----------------------------------------------------------------------------------

def loop_reels(svg):
    """Two reels with the tape loop pulled down round a capstan below them."""
    A, B, C = ((-205, 110), 165), ((205, 110), 165), ((0, -300), 55)
    tape(svg, [C, B, A], nodes=False)
    for c, r in (A, B):
        reel(svg, c, r)
    roller(svg, *C)
    return svg


def loop_reels_two(svg, spread=120, r=42, y=-290):
    """Two reels with the tape loop pulled down round a pair of capstans below them."""
    A, B = ((-205, 110), 165), ((205, 110), 165)
    C1, C2 = ((-spread, y), r), ((spread, y), r)
    tape(svg, [C1, C2, B, A], nodes=False)
    for c, rr in (A, B):
        reel(svg, c, rr)
    for c in (C1, C2):
        roller(svg, *c)
    return svg


def loop_track(svg):
    """Racetrack: the loop round two capstans, with a playhead node on the bottom run."""
    A, B = ((-260, 0), 150), ((260, 0), 150)
    corners = tape(svg, [A, B])
    for c, r in (A, B):
        svg.poly(arc(c, r * 0.62, 0, 2 * math.pi), fill=svg.bg)
        svg.dot(scr(c), NODE * 0.8)
    for q in corners:
        svg.dot(q, NODE * 0.75)
    svg.dot(scr((-60, -150)), NODE * 1.2)
    return svg


def loop_triangle(svg):
    """A tape loop slung round three guide rollers, with a playhead node on the bottom run."""
    A, B, C = ((-270, -170), 80), ((270, -170), 80), ((0, 260), 80)
    corners = tape(svg, [A, B, C])
    for c, r in (A, B, C):
        roller(svg, c, r)
    for q in corners:
        svg.dot(q, NODE * 0.75)
    svg.dot(scr((0, -250)), NODE * 1.2)
    return svg


def loop_pendant(svg):
    """One reel, its tape hanging in a long loop round a small capstan below."""
    A, C = ((0, 120), 230), ((0, -330), 55)
    corners = tape(svg, [C, A])
    reel(svg, *A, spokes=3)
    roller(svg, *C)
    for q in corners:
        svg.dot(q, NODE * 0.75)
    return svg


def loop_pendant_h(svg, nodes=True):
    """The pendant on its side: reel on the left, the loop stretched out to a capstan."""
    A, C = ((-120, 0), 230), ((330, 0), 55)
    corners = tape(svg, [A, C], nodes=nodes)
    reel(svg, *A, spokes=3)
    roller(svg, *C)
    for q in corners:
        svg.dot(q, NODE * 0.75)
    return svg


def loop_eight(svg):
    """A figure eight: the tape crosses between two reels, an endless loop."""
    (ca, ra), (cb, rb) = ((-215, 0), 165), ((215, 0), 165)
    D = cb[0] - ca[0]
    be = math.acos((ra + rb) / D)
    # A upper-right -> B lower-left, round the outside of B (CCW) to B upper-left,
    # -> A lower-right, round the outside of A (CW) back to A upper-right.
    pts = (arc(cb, rb, math.pi + be, 3 * math.pi - be)
           + arc(ca, ra, -be, -2 * math.pi + be))
    svg.poly(pts, closed=True)
    for c, r in ((ca, ra), (cb, rb)):
        reel(svg, c, r)
    svg.dot(scr((0, 0)), NODE * 1.1)
    return svg


CONCEPTS = {
    "loop-reels": loop_reels,
    "loop-reels-two": loop_reels_two,
    "loop-reels-two-wide": lambda svg: loop_reels_two(svg, spread=205, r=42, y=-250),
    "loop-reels-two-close": lambda svg: loop_reels_two(svg, spread=72, r=38, y=-300),
    "loop-track": loop_track,
    "loop-triangle": loop_triangle,
    "loop-pendant": loop_pendant,
    "loop-pendant-h": loop_pendant_h,
    "loop-pendant-h-plain": lambda svg: loop_pendant_h(svg, nodes=False),
    "loop-eight": loop_eight,
}


def main():
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "svg")
    os.makedirs(out, exist_ok=True)
    accent, bg = PALETTES[PALETTE]
    global K
    for name, fn in CONCEPTS.items():
        K = 1.0
        for _ in range(3):  # strokes/nodes don't scale, so converge in a few passes
            b = fn(Svg("#fff", "#000")).bbox
            K *= min(TARGET_W / (b[2] - b[0]), TARGET_H / (b[3] - b[1]))
        svg = fn(Svg(accent, bg)).render()
        with open(os.path.join(out, f"{name}.svg"), "w") as f:
            f.write(svg)
        if name == APP_ICON:
            with open(os.path.join(out, "AppIcon.svg"), "w") as f:
                f.write(svg)


if __name__ == "__main__":
    main()

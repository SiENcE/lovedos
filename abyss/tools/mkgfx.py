#!/usr/bin/env python3
"""Generates the graphics of the demo (gfx/*.png). Needs numpy and Pillow.

Everything uses one palette of color ramps: the engine shades a texture by
picking darker and brighter colors from the palette, so it needs evenly spaced
shades of every color. A palette.png with all of them is loaded first.
"""
import os
import numpy as np
from PIL import Image

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gfx")
SHADES = 16

# Dark ends are bluish and bright ends warm, like stone lit by a torch
RAMPS = {
    "grey":   ((10, 10, 16),  (120, 116, 116), (236, 228, 208)),
    "brown":  ((12, 8, 10),   (118, 80, 50),   (232, 194, 140)),
    "sand":   ((16, 12, 14),  (142, 112, 72),  (250, 226, 170)),
    "moss":   ((8, 12, 12),   (72, 96, 48),    (190, 208, 120)),
    "blue":   ((6, 8, 24),    (44, 84, 140),   (176, 224, 244)),
    "red":    ((18, 6, 10),   (150, 36, 30),   (252, 150, 110)),
    "flesh":  ((16, 10, 16),  (140, 104, 96),  (244, 214, 190)),
    "purple": ((12, 6, 22),   (100, 58, 132),  (222, 180, 240)),
    "gold":   ((20, 10, 6),   (178, 122, 28),  (255, 240, 150)),
    "slate":  ((6, 8, 14),    (72, 82, 100),   (184, 200, 214)),
}
NAMES = list(RAMPS)
# Not darkened by the engine: flames, lava and runes
GLOW = {
    "fire": [(130, 26, 9), (190, 50, 11), (229, 88, 13), (247, 136, 23),
             (253, 186, 51), (255, 226, 111), (255, 249, 201)],
    "rune": [(23, 91, 123), (39, 151, 183), (91, 213, 231), (203, 251, 255)],
}


def ramp(name):
    a, b, c = (np.array(v, float) for v in RAMPS[name])
    res = []
    for i in range(SHADES):
        t = i / (SHADES - 1) * 2
        v = a + (b - a) * t if t < 1 else b + (c - b) * (t - 1)
        res.append(tuple(int(round(x)) for x in v))
    return res


RAMP = {n: np.array(ramp(n), np.uint8) for n in NAMES}
BAYER = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]) / 16.0


def noise(size, cells, seed, octaves=1):
    """Value noise which repeats at the edges, 0 to 1"""
    rng = np.random.RandomState(seed)
    total = np.zeros((size, size))
    amp, norm = 1.0, 0.0
    for _ in range(octaves):
        g = rng.rand(cells, cells)
        p = np.arange(size) * cells / size
        i = p.astype(int)
        f = p - i
        f = f * f * (3 - 2 * f)
        j = (i + 1) % cells
        a = g[np.ix_(i, i)] * (1 - f) + g[np.ix_(i, j)] * f
        b = g[np.ix_(j, i)] * (1 - f) + g[np.ix_(j, j)] * f
        total += amp * (a * (1 - f[:, None]) + b * f[:, None])
        norm += amp
        amp *= 0.55
        cells = min(cells * 2, size)
    return total / norm


class Canvas:
    """Shade (0 to 1), ramp and opacity of each pixel"""
    def __init__(self, w=64, h=64, name="grey", shade=0.5, opaque=True):
        self.w, self.h = w, h
        self.shade = np.full((h, w), float(shade))
        self.ramp = np.full((h, w), NAMES.index(name))
        self.alpha = np.full((h, w), opaque)
        self.glow = np.zeros((h, w, 3), np.uint8)
        self.isglow = np.zeros((h, w), bool)
        self.yy, self.xx = np.mgrid[0:h, 0:w]

    def put(self, mask, name=None, shade=None, add=None):
        if name:
            self.ramp[mask] = NAMES.index(name)
            self.isglow[mask] = False
        if shade is not None:
            self.shade[mask] = (np.broadcast_to(shade, self.shade.shape))[mask]
        if add is not None:
            self.shade[mask] += (np.broadcast_to(add, self.shade.shape))[mask]
        self.alpha[mask] = True

    def light(self, mask, kind, level):
        colors = np.array(GLOW[kind], np.uint8)
        level = np.broadcast_to(level, self.shade.shape)
        idx = np.clip((level * len(colors)).astype(int), 0, len(colors) - 1)
        self.glow[mask] = colors[idx][mask]
        self.isglow[mask] = True
        self.alpha[mask] = True

    def image(self, dither=0.7):
        d = np.tile(BAYER, (self.h // 4 + 1, self.w // 4 + 1))[:self.h, :self.w]
        idx = np.clip(self.shade * (SHADES - 1) + (d - 0.5) * dither + 0.5, 0, SHADES - 1).astype(int)
        table = np.stack([RAMP[n] for n in NAMES])
        rgb = table[self.ramp, idx]
        rgb[self.isglow] = self.glow[self.isglow]
        a = np.where(self.alpha, 255, 0).astype(np.uint8)
        rgb[~self.alpha] = 0
        return np.dstack([rgb, a])


def bevel(c, mask, d_left, d_top, d_right, d_bottom, strength=0.12, width=1.5):
    """Lights the edges of a block from the top left"""
    c.shade[mask] += strength * np.clip(1 - d_top[mask] / width, 0, 1)
    c.shade[mask] += strength * 0.6 * np.clip(1 - d_left[mask] / width, 0, 1)
    c.shade[mask] -= strength * np.clip(1 - d_bottom[mask] / width, 0, 1)
    c.shade[mask] -= strength * 0.6 * np.clip(1 - d_right[mask] / width, 0, 1)


def bricks(name, rows, cols, seed, base=0.46, moss=0.0, rough=0.3, mortar=0.14):
    c = Canvas(name=name)
    n = noise(64, 8, seed, 4)
    rng = np.random.RandomState(seed)
    rh, cw = 64 // rows, 64 // cols
    warp = (noise(64, 8, seed + 5, 2) - 0.5) * 2.4
    for r in range(rows):
        off = (cw // 2) * (r % 2)
        for k in range(cols):
            y = (c.yy + warp) - r * rh
            x = (c.xx + warp.T - off - k * cw + 64) % 64
            m = (y >= 0) & (y < rh - 1) & (x >= 0) & (x < cw - 1)
            if r == 0:
                y2 = np.where(y < 0, y + 64, y)
                y2 = np.where(y2 > 64 - 1, y2 - 64, y2)
                m = (y2 >= 0) & (y2 < rh - 1) & (x < cw - 1)
                y = y2
            tone = base + rng.uniform(-0.07, 0.07)
            c.put(m, None, tone + (n - 0.5) * rough)
            bevel(c, m, x, y, cw - 1 - x, rh - 1 - y)
            c.isglow[m] = False
            c.alpha[m] = True
            c.shade[m] += 0.0001
            c.glow[m] = 1
    joint = c.glow[:, :, 0] == 0
    c.shade[joint] = mortar + (n[joint] - 0.5) * 0.12
    c.glow[:] = 0
    if moss:
        g = noise(64, 4, seed + 9, 4) + (c.yy / 64.0 - 0.5) * 0.15
        m = g > 1 - moss
        c.put(m, "moss", c.shade * 0.85 + 0.02)
    return c


def flags(name, seed, base=0.42, tiles=2):
    """Floor of large slabs"""
    c = Canvas(name=name)
    n = noise(64, 8, seed, 4)
    rng = np.random.RandomState(seed)
    s = 64 // tiles
    for r in range(tiles):
        for k in range(tiles):
            y, x = c.yy - r * s, c.xx - k * s
            m = (y >= 0) & (y < s) & (x >= 0) & (x < s)
            c.shade[m] = base + rng.uniform(-0.05, 0.05) + (n[m] - 0.5) * 0.3
            bevel(c, m, x, y, s - 1 - x, s - 1 - y, 0.1, 2)
            e = m & ((x == 0) | (y == 0))
            c.shade[e] = 0.14
    cracks = np.abs(noise(64, 5, seed + 3, 3) - 0.5) < 0.008
    c.shade[cracks] -= 0.14
    return c


def rock(name, seed, base=0.4, rough=0.75):
    c = Canvas(name=name)
    h = noise(64, 6, seed, 5)
    # Lit from the top left
    slope = (h - np.roll(np.roll(h, 1, 0), 1, 1)) * 2.4
    c.shade = base + (h - 0.5) * rough * 0.7 + slope
    ridge = np.abs(noise(64, 5, seed + 1, 3) - 0.5)
    c.shade -= np.clip(0.05 - ridge, 0, 1) * 4
    return c


def planks(name, n, seed, base=0.42, bands=False):
    c = Canvas(name=name)
    w = 64 // n
    grain = noise(64, 16, seed, 3)
    long = np.repeat(noise(64, 16, seed + 1, 2)[8:9, :], 64, 0)
    fine = np.array([[np.sin(y * 0.35 + x * 2.1 + grain[y, x] * 5) for x in range(64)] for y in range(64)])
    c.shade = base + (long - 0.5) * 0.35 + fine * 0.045 + (grain - 0.5) * 0.15
    rng = np.random.RandomState(seed)
    for k in range(n):
        x = c.xx - k * w
        m = (x >= 0) & (x < w)
        c.shade[m] += rng.uniform(-0.05, 0.05)
        c.shade[m & (x == 0)] = 0.1
        c.shade[m & (x == 1)] += 0.09
        c.shade[m & (x == w - 1)] -= 0.09
    if bands:
        for y0 in (8, 48):
            m = (c.yy >= y0) & (c.yy < y0 + 8)
            c.put(m, "slate", 0.45 + (noise(64, 12, seed + 2, 3) - 0.5) * 0.25)
            c.shade[m & (c.yy == y0)] += 0.2
            c.shade[m & (c.yy == y0 + 7)] -= 0.22
            for x0 in range(4, 64, 14):
                d = np.hypot(c.xx - x0 - 0.5, c.yy - y0 - 3.5)
                c.shade[d < 2.4] = (0.85 - d * 0.18)[d < 2.4]
    return c


def ellipse(c, x, y, rx, ry):
    return ((c.xx + 0.5 - x) / rx) ** 2 + ((c.yy + 0.5 - y) / ry) ** 2


def ball(c, x, y, rx, ry, name, base=0.35, gain=0.6):
    """A shaded ellipsoid"""
    e = ellipse(c, x, y, rx, ry)
    m = e < 1
    nz = np.sqrt(np.clip(1 - e, 0, 1))
    nx, ny = (c.xx + 0.5 - x) / rx, (c.yy + 0.5 - y) / ry
    l = np.clip(nz * 0.7 - nx * 0.45 - ny * 0.55, 0, 1)
    c.put(m, name, base * 0.6 + gain * l)
    return m


def limb(c, x0, y0, x1, y1, r0, r1, name, base=0.4, gain=0.4):
    px, py = c.xx + 0.5 - x0, c.yy + 0.5 - y0
    dx, dy = x1 - x0, y1 - y0
    t = np.clip((px * dx + py * dy) / (dx * dx + dy * dy + 1e-6), 0, 1)
    ex, ey = px - t * dx, py - t * dy
    r = r0 + (r1 - r0) * t
    d = np.hypot(ex, ey)
    m = d < r
    nz = np.sqrt(np.clip(1 - (d / r) ** 2, 0, 1))
    c.put(m, name, base * 0.6 + gain * np.clip(nz * 0.8 - ex / r * 0.4 - ey / r * 0.4, 0, 1.2))
    return m


def outline(c):
    """Darkens the border of a sprite"""
    a = np.pad(c.alpha, 1)
    inner = a[:-2, 1:-1] & a[2:, 1:-1] & a[1:-1, :-2] & a[1:-1, 2:]
    e = c.alpha & ~inner & ~c.isglow
    c.shade[e] *= 0.45


# ---------------------------------------------------------------- Textures

def wall_inscription():
    c = Canvas(opaque=False)
    m = (c.xx >= 8) & (c.xx < 56) & (c.yy >= 14) & (c.yy < 50)
    c.put(m, "slate", 0.4 + (noise(64, 8, 77, 4) - 0.5) * 0.2)
    x, y = c.xx - 8, c.yy - 14
    bevel(c, m, x, y, 47 - x, 35 - y, 0.25, 2)
    rng = np.random.RandomState(5)
    for row in range(3):
        for k in range(6):
            x0, y0 = 13 + k * 7, 19 + row * 10
            pts = [(rng.randint(0, 5), rng.randint(0, 7)) for _ in range(3)]
            pts = [(0, 0)] + pts if k % 2 else pts + [(4, 6)]
            for (ax, ay), (bx, by) in zip(pts, pts[1:]):
                n = max(abs(ax - bx), abs(ay - by), 1)
                for i in range(n + 1):
                    px = x0 + round(ax + (bx - ax) * i / n)
                    py = y0 + round(ay + (by - ay) * i / n)
                    mm = (c.xx == px) & (c.yy == py)
                    c.light(mm, "rune", 0.55 + 0.4 * rng.rand())
    return c


def wall_banner():
    c = Canvas(opaque=False)
    edge = 52 - np.abs(c.xx - 31.5) * 0.45
    m = (c.xx >= 16) & (c.xx < 48) & (c.yy >= 5) & (c.yy < edge)
    fold = np.sin(c.xx * 0.62) * 0.09
    c.put(m, "red", 0.42 + fold - c.yy * 0.002)
    trim = m & ((c.xx < 19) | (c.xx >= 45) | (c.yy >= edge - 3))
    c.put(trim, "gold", 0.55 + fold)
    rod = (c.yy >= 3) & (c.yy < 6) & (c.xx >= 13) & (c.xx < 51)
    c.put(rod, "gold", 0.8 - (c.yy - 3) * 0.2)
    # An ankh
    d = np.hypot((c.xx - 31.5) * 1.15, c.yy - 20)
    ankh = (np.abs(d - 5.5) < 1.6) | ((np.abs(c.xx - 31.5) < 2) & (c.yy > 25) & (c.yy < 43)) | \
           ((np.abs(c.yy - 29.5) < 2) & (np.abs(c.xx - 31.5) < 8))
    c.put(ankh & m, "gold", 0.72 + fold)
    return c


def door():
    c = planks("brown", 5, 31, 0.44, True)
    d = np.hypot(c.xx - 52.5, c.yy - 32)
    ring = np.abs(d - 4.5) < 1.4
    c.put(ring, "gold", 0.6 - (c.yy - 32) * 0.05)
    c.put((c.xx < 2) | (c.xx > 61), "slate", 0.3)
    return c


def portcullis():
    c = Canvas(opaque=False)
    for x0 in range(4, 64, 14):
        x = c.xx - x0
        m = (x >= 0) & (x < 5)
        c.put(m, "slate", 0.62 - np.abs(x - 1.5) * 0.14 + (noise(64, 16, 4, 2) - 0.5) * 0.2)
    for y0 in (6, 27, 48):
        y = c.yy - y0
        m = (y >= 0) & (y < 5)
        c.put(m, "slate", 0.7 - y * 0.1 + (noise(64, 16, 9, 2) - 0.5) * 0.2)
        for x0 in range(4, 64, 14):
            d = np.hypot(c.xx - x0 - 2, c.yy - y0 - 2)
            c.put(d < 2.2, "slate", 0.9 - d * 0.15)
    return c


def water(phase):
    c = Canvas(name="blue")
    a = phase * 2 * np.pi / 4
    k = 2 * np.pi / 64
    w = np.sin(c.xx * k * 2 + a + 1.3 * np.sin(c.yy * k * 3)) + \
        np.sin(c.yy * k * 3 - a + 1.1 * np.sin(c.xx * k * 2 + a)) + \
        np.sin((c.xx + c.yy) * k * 4 + a)
    c.shade = 0.42 + w * 0.07
    c.shade[np.abs(w) < 0.16] += 0.24
    return c


def lava(phase):
    c = Canvas()
    a = phase * 2 * np.pi / 4
    k = 2 * np.pi / 64
    n = noise(64, 6, 40, 4)
    w = n + 0.09 * np.sin(c.xx * k * 2 + a + n * 9) + 0.09 * np.sin(c.yy * k * 2 - a + n * 7)
    c.light(np.ones((64, 64), bool), "fire", np.clip(0.86 - np.abs(w - 0.5) * 4.6, 0.02, 0.8))
    crust = np.abs(w - 0.5) > 0.17
    c.put(crust, "red", 0.12 + n * 0.2)
    return c


def ceiling():
    c = rock("slate", 60, 0.3, 0.5)
    for y0 in (0, 32):
        m = (c.yy >= y0) & (c.yy < y0 + 7)
        c.put(m, "brown", 0.36 + (noise(64, 16, 61, 3) - 0.5) * 0.25)
        c.shade[m & (c.yy == y0)] += 0.12
        c.shade[m & (c.yy == y0 + 6)] = 0.1
    return c


def moss_floor():
    c = rock("brown", 21, 0.33, 0.6)
    g = noise(64, 6, 23, 4)
    c.put(g > 0.5, "moss", c.shade + (g - 0.5) * 0.5)
    return c


def lever(on):
    c = Canvas(opaque=False)
    m = (np.abs(c.xx - 31.5) < 8) & (np.abs(c.yy - 32) < 14)
    c.put(m, "slate", 0.38)
    x, y = c.xx - 24, c.yy - 18
    bevel(c, m, x, y, 15 - x, 27 - y, 0.3, 2)
    c.put((np.abs(c.xx - 31.5) < 2) & (np.abs(c.yy - 32) < 11), "slate", 0.08)
    y1 = 42 if on else 22
    limb(c, 31.5, 32, 31.5, y1, 1.8, 2.2, "brown", 0.5, 0.5)
    ball(c, 31.5, y1, 4, 4, "red" if not on else "moss", 0.5, 0.7)
    return c


# ---------------------------------------------------------------- Sprites

def torch(frame):
    c = Canvas(32, 64, opaque=False)
    limb(c, 16, 60, 16, 34, 1.8, 2.8, "brown", 0.5, 0.5)
    m = (np.abs(c.xx - 15.5) < 5) & (np.abs(c.yy - 34) < 3)
    c.put(m, "slate", 0.6 - (c.yy - 34) * 0.08)
    rng = np.random.RandomState(frame + 3)
    lean = [0.0, 1.6, -1.2, 0.6][frame]
    top = [6, 9, 5, 10][frame]
    h = (33 - c.yy) / (33.0 - top)
    width = 6.2 * np.sqrt(np.clip(h + 0.12, 0, 1)) * np.clip(1 - h, 0, 1) * 1.75
    x = c.xx - 15.5 - lean * h * 2 - np.sin(h * 7 + frame * 1.6) * 1.3 * h
    m = (h >= -0.02) & (h < 1) & (np.abs(x) < width)
    core = 1 - np.abs(x) / np.maximum(width, 0.1)
    c.light(m, "fire", np.clip(0.18 + core * 0.95 - h * 0.45, 0.05, 0.99))
    for _ in range(3):
        px, py = 16 + rng.randint(-6, 7), rng.randint(3, 16)
        c.light((c.xx == px) & (c.yy == py), "fire", 0.6)
    return c


def goblin(view, step):
    """view: 0 front, then clockwise around it: 2 is its right side"""
    c = Canvas(64, 64, opaque=False)
    swing = [0, 1, 0, -1][step]
    a = -view * np.pi / 4
    side, front = np.sin(a), np.cos(a)
    cx = 32
    skin, cloth = "moss", "brown"

    def arm(s):
        sx = cx + s * 9 * abs(front) + 0
        d = swing * s
        hx = sx + s * 4 * abs(front) - side * 5 * d - side * 3
        limb(c, sx, 28, hx, 40, 2.6, 2.2, skin, 0.45, 0.45)
        ball(c, hx, 41, 2.8, 2.8, skin, 0.5, 0.5)
        return hx

    def leg(s):
        lx = cx + s * 4.5 * abs(front)
        d = swing * s
        fx = lx - side * 5 * d
        lift = 2 * max(d, 0)
        limb(c, lx, 43, fx, 57 - lift, 3.4, 2.6, cloth, 0.4, 0.4)
        ball(c, fx - side * 2, 59 - lift, 4, 2.8, "slate", 0.3, 0.4)

    far = 1 if side > 0 else -1
    leg(-far); leg(far)
    if front > -0.3 and abs(side) > 0.5: arm(-far)
    ball(c, cx, 34, 8 + 2.5 * abs(front), 11.5, cloth, 0.45, 0.5)
    belt = (np.abs(c.yy - 40) < 1.6) & (ellipse(c, cx, 34, 8 + 2.5 * abs(front), 11.5) < 1)
    c.put(belt, "gold", 0.45)
    if abs(side) <= 0.5: arm(-1)
    hx = arm(far if abs(side) > 0.5 else 1)
    # A club
    limb(c, hx, 42, hx - side * 8 + 2, 24, 1.4, 3.2, "sand", 0.4, 0.5)
    head = cx - side * 3
    ball(c, head, 17, 8.5, 8, skin, 0.5, 0.6)
    for s in (-1, 1):
        ex = head + s * 9 * abs(front) + side * 2
        if abs(side) > 0.9 and s < 0: continue
        limb(c, head + s * 5 * abs(front) + side * 1, 16, ex + s * 3 * abs(front) + side * 5, 11, 2.6, 0.8, skin, 0.5, 0.5)
    if front > -0.2:
        for s in (-1, 1):
            ex = head - side * 5.5 + s * 3.4 * front
            if front < 0.3 and s > 0: continue
            m = ellipse(c, ex, 16, 1.7, 1.5) < 1
            c.light(m, "fire", 0.75)
        nx = head - side * 9
        ball(c, nx if abs(side) > 0.3 else head, 19.5, 2.4, 2, skin, 0.7, 0.6)
        m = (np.abs(c.yy - 22.5) < 0.9) & (np.abs(c.xx - (head - side * 5) + 0.5) < 3.4 * max(front, 0.45))
        c.put(m, "red", 0.12)
    outline(c)
    return c


def item(kind):
    c = Canvas(32, 32, opaque=False)
    if kind == "potion":
        ball(c, 16, 22, 8, 8, "red", 0.55, 0.75)
        limb(c, 16, 14, 16, 9, 2.6, 2.6, "slate", 0.6, 0.6)
        limb(c, 16, 8, 16, 6, 2.8, 2.8, "brown", 0.6, 0.6)
        c.put(ellipse(c, 13, 19, 1.8, 2.4) < 1, "slate", 1.0)
    elif kind == "key":
        d = np.hypot(c.xx - 9.5, c.yy - 22)
        c.put(np.abs(d - 4.4) < 1.6, "gold", 0.75 - (c.yy - 22) * 0.04)
        c.put((c.xx >= 14) & (c.xx < 28) & (np.abs(c.yy - 22) < 1.6), "gold", 0.8 - (c.yy - 21) * 0.15)
        c.put(((np.abs(c.xx - 22) < 1.2) | (np.abs(c.xx - 26) < 1.2)) & (c.yy >= 23) & (c.yy < 28), "gold", 0.6)
    elif kind == "gem":
        x, y = c.xx - 15.5, c.yy - 21
        m = (np.abs(x) + np.abs(y) * 0.9) < 9
        c.light(m, "rune", np.clip(0.55 - x * 0.04 - y * 0.05 + 0.2 * (np.abs(x) < 3), 0, 0.99))
    elif kind == "skull":
        ball(c, 16, 19, 8, 7.5, "sand", 0.6, 0.65)
        c.put((np.abs(c.xx - 15.5) < 5) & (c.yy >= 24) & (c.yy < 30), "sand", 0.62 - (c.xx % 3 == 0) * 0.35)
        for s in (-1, 1):
            c.put(ellipse(c, 16 + s * 3.4, 20, 2.3, 2.5) < 1, "sand", 0.05)
        c.put(ellipse(c, 16, 24, 1.2, 1.4) < 1, "sand", 0.1)
    elif kind == "mushroom":
        limb(c, 16, 30, 16, 20, 2.4, 2, "sand", 0.6, 0.5)
        m = ball(c, 16, 18, 9, 7, "purple", 0.6, 0.7) & (c.yy > 20)
        c.put(m, "sand", 0.35)
        limb(c, 25, 30, 25, 26, 1.4, 1.2, "sand", 0.6, 0.5)
        ball(c, 25, 25, 4, 3.4, "purple", 0.6, 0.7)
        for x, y in ((13, 15), (18, 13), (20, 17), (25, 24)):
            c.light(ellipse(c, x, y, 1.4, 1.3) < 1, "rune", 0.7)
    if kind != "gem":
        outline(c)
    return c


# ---------------------------------------------------------------- HUD

def panel():
    """The panel below the view, 320x40"""
    c = Canvas(320, 40, "slate", 0.3)
    n = np.tile(noise(64, 8, 70, 4), (1, 5))[:40]
    c.shade = 0.3 + (n - 0.5) * 0.22
    c.shade[0] = 0.7; c.shade[1] = 0.5; c.shade[2] = 0.12
    c.shade[-1] = 0.08

    def inset(x0, y0, x1, y1, name, shade, tex=0.1):
        m = (c.xx >= x0) & (c.xx < x1) & (c.yy >= y0) & (c.yy < y1)
        c.put(m, name, shade + (n - 0.5) * tex)
        f = (c.xx >= x0 - 1) & (c.xx < x1 + 1) & (c.yy >= y0 - 1) & (c.yy < y1 + 1) & ~m
        c.put(f, "gold", 0.35 + 0.25 * ((c.yy >= y1) | (c.xx >= x1)))
    inset(60, 6, 260, 36, "sand", 0.72, 0.22)     # Parchment
    inset(6, 6, 18, 36, "slate", 0.08)            # Health
    inset(23, 6, 35, 36, "slate", 0.08)           # Air
    inset(40, 6, 54, 20, "slate", 0.12)           # Item slots
    inset(40, 23, 54, 36, "slate", 0.12)
    d = np.hypot(c.xx - 289.5, (c.yy - 20.5) * 1.0)
    c.put(d < 16.5, "gold", 0.6 - (c.xx - 289 + c.yy - 20) * 0.015)
    c.put(d < 14, "slate", 0.14 + (14 - d) * 0.012)
    return c


def strip(tiles, name, cols=8):
    ims = [t.image() for t in tiles]
    h, w = ims[0].shape[:2]
    rows = (len(ims) + cols - 1) // cols
    out = np.zeros((rows * h, min(cols, len(ims)) * w, 4), np.uint8)
    for i, im in enumerate(ims):
        y, x = i // cols * h, i % cols * w
        out[y:y + h, x:x + w] = im
    save(out, name)


def save(a, name):
    Image.fromarray(a, "RGBA").save(os.path.join(OUT, name), optimize=True)


def main():
    colors = [tuple(c) for n in NAMES for c in RAMP[n]] + \
             [c for g in GLOW.values() for c in g]
    pal = np.zeros((len(colors) // 16 + 1, 16, 4), np.uint8)
    for i, c in enumerate(colors):
        pal[i // 16, i % 16] = (*c, 255)
    save(pal, "palette.png")
    glow = [c for g in GLOW.values() for c in g]
    save(np.array([[(*c, 255) for c in glow]], np.uint8), "glow.png")
    # The order is used by textures.lua
    strip([
        bricks("grey", 4, 2, 11), bricks("grey", 4, 2, 11, moss=0.42),
        bricks("sand", 8, 4, 12, 0.44), rock("brown", 13, 0.4), flags("grey", 14),
        flags("sand", 15, 0.4, 4), moss_floor(), ceiling(),
        rock("slate", 17, 0.32), planks("brown", 4, 18), door(), portcullis(),
        wall_banner(), wall_inscription(), lever(False), lever(True),
        water(0), water(1), water(2), water(3), lava(0), lava(1), lava(2), lava(3),
        bricks("purple", 4, 4, 19, 0.36), bricks("slate", 2, 1, 20, 0.44, rough=0.25),
    ], "walls.png")
    strip([torch(i) for i in range(4)], "torch.png")
    strip([goblin(v, s) for s in range(4) for v in range(8)], "goblin.png")
    strip([item(k) for k in ("potion", "key", "gem", "skull", "mushroom")], "items.png")
    save(panel().image(), "panel.png")


if __name__ == "__main__":
    main()

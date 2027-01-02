#!/usr/bin/env python3
"""Procedurally generate Mochi's mascot sprites, island tiles and app icon.

Pure standard library (no Pillow). Every sprite sheet keeps the frame count of
the sheet it replaces, so the app's frame math is unchanged.

Usage: python3 scripts/generate_art.py [--preview DIR] [--effects-only | --terminal-buddy-only | --gemini-only | --grok-only]
"""
import math
import os
import struct
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "Mochi", "Mochi", "Assets.xcassets")
FRAME = 64

# --------------------------------------------------------------------------- png


def write_png(path, w, h, px):
    """px: list of rows, each a list of (r,g,b,a) tuples."""
    raw = bytearray()
    for row in px:
        raw.append(0)
        for (r, g, b, a) in row:
            raw += bytes((r, g, b, a))

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(png)


CLEAR = (0, 0, 0, 0)


class Canvas:
    def __init__(self, w, h, fill=CLEAR):
        self.w, self.h = w, h
        self.px = [[fill for _ in range(w)] for _ in range(h)]

    def set(self, x, y, c):
        x, y = int(round(x)), int(round(y))
        if 0 <= x < self.w and 0 <= y < self.h:
            if len(c) == 3:
                c = (*c, 255)
            self.px[y][x] = c

    def get(self, x, y):
        if 0 <= x < self.w and 0 <= y < self.h:
            return self.px[y][x]
        return CLEAR

    def rect(self, x, y, w, h, c):
        for yy in range(int(y), int(y + h)):
            for xx in range(int(x), int(x + w)):
                self.set(xx, yy, c)

    def blit(self, other, ox, oy, mirror=False):
        for y in range(other.h):
            for x in range(other.w):
                c = other.px[y][other.w - 1 - x if mirror else x]
                if c[3]:
                    self.set(ox + x, oy + y, c)


# ----------------------------------------------------------------- shape helpers


def ellipse(cx, cy, rx, ry):
    return lambda x, y: ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2 <= 1.0


def union(*fs):
    return lambda x, y: any(f(x, y) for f in fs)


def paint_shape(cv, inside, bbox, pal, light_c=(0.0, 0.0), radius=(1, 1)):
    """Fill a mask with 3-tone shading, then outline it."""
    x0, y0, x1, y1 = bbox
    lcx, lcy = light_c
    rx, ry = radius
    mask = set()
    for y in range(max(0, y0), min(cv.h, y1 + 1)):
        for x in range(max(0, x0), min(cv.w, x1 + 1)):
            if inside(x + 0.5, y + 0.5):
                mask.add((x, y))
    for (x, y) in mask:
        nx = (x + 0.5 - lcx) / rx
        ny = (y + 0.5 - lcy) / ry
        # Spherical lighting: a soft highlight spot up-left, shade rim down-right.
        d_hi = math.hypot(nx + 0.38, ny + 0.45)
        d_sh = math.hypot(nx + 0.25, ny + 0.35)
        c = pal["fill"]
        if d_hi < 0.28:
            c = pal["hi"]
        elif d_sh > 1.05:
            c = pal["shade"]
        cv.set(x, y, c)
    for (x, y) in mask:
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            if (x + dx, y + dy) not in mask:
                cv.set(x + dx, y + dy, pal["line"])
    return mask


# ------------------------------------------------------------------- characters

FAMILIES = {
    # Mochi: a soft peach dumpling with a sprout.
    "claude": dict(
        line=(84, 46, 56), fill=(255, 212, 186), hi=(255, 240, 228), shade=(232, 168, 146),
        cheek=(255, 140, 150), accent=(102, 186, 92), accent2=(56, 128, 64),
    ),
    # Pip: a mint jelly droplet.
    "codex": dict(
        line=(22, 62, 72), fill=(122, 228, 202), hi=(212, 252, 240), shade=(72, 182, 166),
        cheek=(255, 160, 190), accent=(255, 255, 255), accent2=(72, 182, 166),
    ),
    # Bun: a round yellow chick.
    "devin": dict(
        line=(96, 62, 22), fill=(255, 220, 92), hi=(255, 244, 184), shade=(230, 176, 52),
        cheek=(255, 150, 120), accent=(242, 132, 42), accent2=(200, 96, 28),
    ),
}

EYE = (40, 28, 36)
WHITE = (255, 255, 255)
TEAR = (110, 190, 255)
TEAR_HI = (200, 236, 255)
SWEAT = (150, 214, 255)
SPARK = (255, 236, 120)
ZZZ = (200, 210, 255)


def draw_body(cv, fam, cx, base, sx, sy, arm=None):
    """Draw the family's body. Returns (cx, cy, rx, ry) of the face area."""
    pal = FAMILIES[fam]
    if fam == "claude":
        rx, ry = 15.5 * sx, 12.5 * sy
        cy = base - ry
        shape = ellipse(cx, cy, rx, ry)
        bbox = (int(cx - rx - 2), int(cy - ry - 2), int(cx + rx + 2), int(base + 2))
        paint_shape(cv, shape, bbox, pal, (cx - 3, cy - 4), (rx, ry))
        # sprout
        top = int(round(cy - ry)) - 1
        cv.set(cx, top, pal["accent2"])
        cv.set(cx, top - 1, pal["accent2"])
        for (dx, dy, c) in ((-1, -2, "accent"), (-2, -2, "accent"), (-3, -3, "accent"), (-2, -3, "accent"),
                            (1, -3, "accent"), (2, -3, "accent"), (3, -4, "accent"), (2, -4, "accent"),
                            (-1, -3, "accent2"), (1, -2, "accent2")):
            cv.set(cx + dx, top + dy, pal[c])
    elif fam == "codex":
        rx, ry = 13.5 * sx, 12.0 * sy
        cy = base - ry
        tip = cy - ry - 9 * sy

        def droplet(x, y):
            if ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2 <= 1:
                return True
            if tip <= y <= cy:
                t = (y - tip) / (cy - tip)
                half = rx * math.sin(t * math.pi / 2) ** 1.4
                return abs(x - cx) <= half
            return False

        bbox = (int(cx - rx - 2), int(tip - 2), int(cx + rx + 2), int(base + 2))
        paint_shape(cv, droplet, bbox, pal, (cx - 3, cy - 6), (rx, ry + 5))
        # glossy shine
        cv.set(cx - 7 * sx, cy - 6 * sy, WHITE)
        cv.set(cx - 6 * sx, cy - 8 * sy, WHITE)
        cv.set(cx - 7 * sx, cy - 7 * sy, WHITE)
    else:  # devin chick
        rx, ry = 14.0 * sx, 13.0 * sy
        cy = base - ry - 2
        # feet
        for fx in (-5, 4):
            cv.rect(cx + fx, base - 2, 3, 2, pal["accent"])
            cv.set(cx + fx - 1, base - 1, pal["accent2"])
        shape = ellipse(cx, cy, rx, ry)
        bbox = (int(cx - rx - 2), int(cy - ry - 2), int(cx + rx + 2), int(cy + ry + 2))
        paint_shape(cv, shape, bbox, pal, (cx - 3, cy - 4), (rx, ry))
        top = int(round(cy - ry))
        for (dx, dy) in ((0, -1), (0, -2), (-1, -3), (1, -2), (2, -3), (-1, -1)):
            cv.set(cx + dx, top + dy, pal["line"])
        # wing
        wx = cx + rx - 4
        for (dx, dy) in ((0, 0), (1, 0), (0, 1), (1, 1), (2, 1), (1, 2), (0, 2)):
            cv.set(wx + dx - 2, cy + 3 + dy, pal["shade"])
    # arm nub for waving
    if arm is not None:
        ang = arm  # radians, 0 = pointing right, negative = up
        ax, ay = cx + rx - 1, cy - 2
        for i in range(6):
            px_ = ax + math.cos(ang) * i
            py_ = ay + math.sin(ang) * i
            cv.set(px_, py_, pal["line"])
            cv.set(px_, py_ + 1, pal["fill"] if i < 5 else pal["line"])
            cv.set(px_ + 1, py_ + 1, pal["line"])
        hx, hy = ax + math.cos(ang) * 6, ay + math.sin(ang) * 6
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                cv.set(hx + dx, hy + dy, pal["line"] if abs(dx) + abs(dy) == 2 or (dx, dy) == (0, -1) else pal["fill"])
    return cx, cy, rx, ry


def eyes(cv, fam, cx, cy, kind, look=0, sy=1.0):
    ex = 6
    ey = int(round(cy + (0 if fam != "codex" else 1)))
    lx, rx_ = int(round(cx - ex + look)), int(round(cx + ex + look))
    pal = FAMILIES[fam]
    for x in (lx, rx_):
        if kind == "open":
            cv.rect(x - 1, ey - 2, 2, 3, EYE)
            cv.set(x - 1, ey - 2, WHITE)
        elif kind == "blink":
            cv.rect(x - 1, ey, 3, 1, EYE)
        elif kind == "closed":  # sleepy curve
            cv.set(x - 1, ey, EYE); cv.set(x, ey + 1, EYE); cv.set(x + 1, ey, EYE)
        elif kind == "happy":  # ^
            cv.set(x - 1, ey, EYE); cv.set(x, ey - 1, EYE); cv.set(x + 1, ey, EYE)
        elif kind == "sad":
            cv.rect(x - 1, ey - 1, 2, 2, EYE)
            cv.set(x - 1, ey - 1, WHITE)
        elif kind == "squeeze":
            if x == lx:
                cv.set(x - 1, ey - 1, EYE); cv.set(x, ey, EYE); cv.set(x - 1, ey + 1, EYE)
            else:
                cv.set(x + 1, ey - 1, EYE); cv.set(x, ey, EYE); cv.set(x + 1, ey + 1, EYE)
        elif kind == "focus":
            cv.rect(x - 1, ey - 1, 2, 2, EYE)
            cv.rect(x - 2, ey - 3, 3, 1, pal["line"])
    if kind == "sad":
        cv.set(lx - 2, ey - 3, pal["line"]); cv.set(lx - 1, ey - 4, pal["line"])
        cv.set(rx_ + 1, ey - 3, pal["line"]); cv.set(rx_, ey - 4, pal["line"])
    return lx, rx_, ey


def mouth(cv, fam, cx, ey, kind):
    pal = FAMILIES[fam]
    my = ey + 3
    if fam == "devin":  # beak instead of mouth
        cv.rect(cx - 1, my - 1, 3, 1, pal["accent"])
        cv.set(cx, my, pal["accent2"])
        if kind in ("open", "wail"):
            cv.rect(cx - 1, my, 3, 1, pal["accent2"])
            cv.set(cx, my + 1, pal["accent"])
        return
    if kind == "smile":
        cv.set(cx - 1, my, EYE); cv.set(cx, my + 1, EYE); cv.set(cx + 1, my, EYE)
    elif kind == "open":
        cv.rect(cx - 1, my, 3, 2, EYE)
        cv.set(cx, my + 1, (230, 100, 110))
    elif kind == "frown":
        cv.set(cx - 1, my + 1, EYE); cv.set(cx, my, EYE); cv.set(cx + 1, my + 1, EYE)
    elif kind == "wail":
        cv.rect(cx - 1, my, 3, 3, EYE)
        cv.set(cx, my + 1, (230, 100, 110))
    elif kind == "flat":
        cv.rect(cx - 1, my, 2, 1, EYE)
    elif kind == "o":
        cv.rect(cx, my, 1, 1, EYE)


def cheeks(cv, fam, lx, rx_, ey):
    c = FAMILIES[fam]["cheek"]
    cv.rect(lx - 3, ey + 2, 2, 1, c)
    cv.rect(rx_ + 2, ey + 2, 2, 1, c)


# ------------------------------------------------------- user-designed mascots

CRAB = dict(line=(92, 44, 28), fill=(225, 139, 105), hi=(240, 168, 136), shade=(194, 108, 78), eye=(18, 12, 12))
PEBBLE = dict(
    line=(27, 21, 21), dark=(80, 63, 56), mid=(123, 104, 84), fill=(150, 131, 106),
    hi=(184, 166, 135), hi2=(215, 194, 174),
    face=(231, 216, 199), face_shade=(204, 186, 166), face_rim=(110, 92, 74), cheek=(240, 178, 178),
)


def paint_mask(cv, mask, tone_of, line):
    for (x, y) in mask:
        cv.set(x, y, tone_of(x, y))
    for (x, y) in mask:
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            if (x + dx, y + dy) not in mask:
                cv.set(x + dx, y + dy, line)


def draw_crab(cv, cx, base, sx, sy, arm, ek, mk, look, i, task):
    """Claude: the orange block critter with slit eyes, side nubs and four little legs."""
    pal = CRAB
    hw = int(round(15 * sx))            # half body width
    bh = int(round(22 * sy))            # body height
    leg_h = 6
    bottom = base - leg_h
    top = bottom - bh
    mask = set()
    for y in range(top, bottom + 1):
        for x in range(cx - hw, cx + hw + 1):
            mask.add((x, y))
    # side nubs (arms); the right one lifts when waving
    ay = top + int(bh * 0.42)
    for y in range(ay, ay + 6):
        for x in range(cx - hw - 5, cx - hw):
            mask.add((x, y))
    if arm is None:
        for y in range(ay, ay + 6):
            for x in range(cx + hw + 1, cx + hw + 6):
                mask.add((x, y))
    else:
        lift = int(round((-arm - 0.6) / 0.75 * 6))  # 0..6
        for k in range(6):
            for t in range(5):
                mask.add((cx + hw + 1 + t, ay - 2 - lift - k + 5))
    # legs: two pairs; walking alternates which pair is lifted
    walk = task == "working"
    for k, lx_ in enumerate((cx - hw + 2, cx - hw + 7, cx + hw - 9, cx + hw - 4)):
        lift = 1 if walk and (k + i) % 2 == 0 else 0
        for y in range(bottom + 1, base - lift + 1):
            for x in range(lx_, lx_ + 3):
                mask.add((x, y))

    def tone(x, y):
        if y <= top + 1 and cx - hw <= x <= cx + hw:
            return pal["hi"]
        if x >= cx + hw - 2 or y >= bottom - 1:
            return pal["shade"]
        return pal["fill"]

    paint_mask(cv, mask, tone, pal["line"])

    # slit eyes
    E = pal["eye"]
    ey = top + 8
    lx, rx_ = cx - 8 + look, cx + 7 + look
    for x in (lx, rx_):
        if ek == "open":
            cv.rect(x, ey - 4, 2, 7, E)
        elif ek == "focus":
            cv.rect(x, ey - 2, 2, 5, E)
            cv.rect(x - 1, ey - 4, 4, 1, pal["line"])
        elif ek == "blink" or ek == "closed":
            cv.rect(x - 1, ey + 1, 4, 1, E)
        elif ek == "happy":
            cv.set(x - 1, ey + 1, E); cv.set(x, ey, E); cv.set(x + 1, ey, E); cv.set(x + 2, ey + 1, E)
        elif ek == "sad":
            cv.rect(x, ey - 1, 2, 4, E)
        elif ek == "squeeze":
            if x == lx:
                cv.set(x - 1, ey - 2, E); cv.set(x, ey - 1, E); cv.set(x + 1, ey, E); cv.set(x, ey + 1, E); cv.set(x - 1, ey + 2, E)
            else:
                cv.set(x + 2, ey - 2, E); cv.set(x + 1, ey - 1, E); cv.set(x, ey, E); cv.set(x + 1, ey + 1, E); cv.set(x + 2, ey + 2, E)
    if ek == "sad":
        cv.set(lx - 1, ey - 4, E); cv.set(lx, ey - 3, E)
        cv.set(rx_ + 2, ey - 4, E); cv.set(rx_ + 1, ey - 3, E)
    my = ey + 6
    if mk == "open":
        cv.rect(cx - 1, my, 3, 2, E)
    elif mk == "wail":
        cv.rect(cx - 2, my, 4, 3, E)
    elif mk == "smile":
        cv.set(cx - 2, my, E); cv.rect(cx - 1, my + 1, 3, 1, E); cv.set(cx + 2, my, E)
    elif mk == "o":
        cv.set(cx, my + 1, E)
    return cx, top + bh / 2, hw, bh / 2, lx, rx_ + 1, ey


def draw_pebble(cv, cx, base, sx, sy, arm, ek, mk, look, emotion, task):
    """Codex: a little stone golem with a cream face panel, rosy cheeks and pebble ears."""
    pal = PEBBLE
    rx, ry = 16.5 * sx, 14.0 * sy
    cy = base - 4 - ry

    def lumpy(x, y):
        dx, dy = (x - cx) / rx, (y - cy) / ry
        ang = math.atan2(dy, dx)
        r = 1 + 0.05 * math.sin(3 * ang + 1) + 0.04 * math.sin(5 * ang + 2)
        return dx * dx + dy * dy <= r * r

    parts = [lumpy,
             ellipse(cx - 8, base - 2.5, 4.5, 3),   # feet
             ellipse(cx + 8, base - 2.5, 4.5, 3)]
    # side arms; right one waves
    parts.append(ellipse(cx - rx - 1.5, cy + 4, 3.8, 5.2))
    if arm is None:
        parts.append(ellipse(cx + rx + 1.5, cy + 4, 3.8, 5.2))
    else:
        lift = (-arm - 0.6) / 0.75
        parts.append(ellipse(cx + rx + 2.5, cy - 3 - lift * 5, 3.8, 5.2))
    # pebble ears on top
    top = cy - ry
    parts += [ellipse(cx - 5, top - 1, 2.6, 3.6), ellipse(cx + 0.5, top - 2.5, 2.4, 4.4), ellipse(cx + 5.5, top, 2.2, 3)]
    shape = union(*parts)
    mask = set()
    for y in range(int(top - 8), int(base + 2)):
        for x in range(int(cx - rx - 8), int(cx + rx + 9)):
            if shape(x + 0.5, y + 0.5):
                mask.add((x, y))

    def tone(x, y):
        nx, ny = (x + 0.5 - (cx - 4)) / rx, (y + 0.5 - (cy - 5)) / ry
        d = math.hypot(nx, ny)
        speck = hash2(x, y, 99)
        if d < 0.3:
            c = pal["hi2"] if speck > 0.15 else pal["hi"]
        elif d < 0.55:
            c = pal["hi"] if speck > 0.08 else pal["fill"]
        elif d < 0.95:
            c = pal["fill"] if speck > 0.06 else pal["mid"]
        elif d < 1.3:
            c = pal["mid"] if speck > 0.08 else pal["dark"]
        else:
            c = pal["dark"]
        if y >= base - 5:  # feet sit in shadow
            c = pal["dark"]
        return c

    paint_mask(cv, mask, tone, pal["line"])

    # face panel
    fx0, fx1 = int(cx - 10), int(cx + 10)
    fy0, fy1 = int(cy - 7), int(cy + 6)
    for y in range(fy0 - 1, fy1 + 2):
        for x in range(fx0 - 1, fx1 + 2):
            corner = (x in (fx0 - 1, fx1 + 1)) and (y in (fy0 - 1, fy1 + 1))
            if not corner:
                cv.set(x, y, pal["face_rim"])
    for y in range(fy0, fy1 + 1):
        for x in range(fx0, fx1 + 1):
            if (x in (fx0, fx1)) and (y in (fy0, fy1)):
                continue
            cv.set(x, y, pal["face_shade"] if y >= fy1 - 1 or x >= fx1 - 1 else pal["face"])
    E = (60, 44, 40)
    ey = int(cy) - 1
    lx, rx_ = int(cx) - 5 + look, int(cx) + 4 + look
    for x in (lx, rx_):
        if ek in ("open",):
            cv.rect(x - 1, ey, 3, 1, E)   # calm closed-line eyes, like the design
        elif ek == "focus":
            cv.rect(x, ey - 1, 2, 2, E)
        elif ek in ("blink", "closed"):
            cv.rect(x - 1, ey + 1, 3, 1, E)
        elif ek == "happy":
            cv.set(x - 1, ey + 1, E); cv.set(x, ey, E); cv.set(x + 1, ey + 1, E)
        elif ek == "sad":
            cv.rect(x, ey, 2, 2, E)
        elif ek == "squeeze":
            if x == lx:
                cv.set(x - 1, ey - 1, E); cv.set(x, ey, E); cv.set(x - 1, ey + 1, E)
            else:
                cv.set(x + 1, ey - 1, E); cv.set(x, ey, E); cv.set(x + 1, ey + 1, E)
    if ek == "sad":
        cv.set(lx - 1, ey - 2, E); cv.set(lx, ey - 3, E)
        cv.set(rx_ + 2, ey - 2, E); cv.set(rx_ + 1, ey - 3, E)
    # cheeks
    for chx in (int(cx) - 8, int(cx) + 6):
        cv.rect(chx, ey + 2, 3, 2, pal["cheek"])
    my = ey + 3
    mx = int(cx) + look // 2
    if mk == "open":
        cv.rect(mx - 1, my, 3, 2, E)
    elif mk == "wail":
        cv.rect(mx - 1, my, 3, 3, E)
    elif mk == "smile":
        cv.set(mx - 1, my, E); cv.set(mx, my + 1, E); cv.set(mx + 1, my, E)
    elif mk == "frown":
        cv.set(mx - 1, my + 1, E); cv.set(mx, my, E); cv.set(mx + 1, my + 1, E)
    elif mk == "o":
        cv.set(mx, my + 1, E)
    return int(cx), cy, rx, ry, lx, rx_ + 1, ey


def draw_gemini_saucer(cv, cx, base, sx, sy, ek, mk):
    """A lavender flying saucer with a tiny green passenger."""
    cy = base - 13
    hull_width = round(19 * sx)
    hull = ellipse(cx, cy + 3, hull_width, 7 * sy)
    dome = ellipse(cx, cy - 5, 11, 11 * sy)
    cv.rect(cx - 5, cy + 10, 10, 2, (159, 133, 238))
    paint_shape(cv, dome, (cx - 12, cy - 18, cx + 12, cy + 7),
                {"line": (39, 31, 73), "hi": (183, 225, 255), "fill": (105, 174, 210), "shade": (55, 105, 156)})
    cv.rect(cx - 5, cy - 8, 11, 8, (162, 238, 134))
    for x in (cx - 3, cx + 3):
        cv.rect(x, cy - 6, 2, 1 if ek in ("closed", "blink") else 2, (39, 54, 64))
    if mk == "o":
        cv.set(cx, cy - 3, (39, 54, 64))
    paint_shape(cv, hull, (cx - hull_width - 1, cy - 5, cx + hull_width + 1, cy + 11),
                {"line": (51, 35, 94), "hi": (223, 192, 255), "fill": (160, 117, 231), "shade": (95, 63, 165)})
    for x in (cx - 10, cx, cx + 10):
        cv.rect(x - 1, cy + 4, 3, 2, (249, 220, 123))
    return cx, cy - 3, hull_width, 12, cx - 3, cx + 3, cy - 6


def draw_terminal_buddy(cv, cx, base, sx, sy, arm, ek, mk, i, task):
    """An original cobalt terminal bot with a squared helmet and a single antenna."""
    half_width = round(15 * sx)
    head_height = round(21 * sy)
    chin = base - 10
    top = chin - head_height
    left = cx - half_width
    width = half_width * 2 + 1
    ink = (18, 28, 66)
    shell = (72, 111, 225)
    light = (132, 171, 255)
    screen = (19, 34, 72)
    cursor = (162, 234, 255)

    cv.rect(cx - 2, top - 5, 3, 6, ink)
    cv.rect(cx - 3, top - 7, 5, 3, light)
    cv.rect(left + 3, top, width - 6, head_height, ink)
    cv.rect(left, top + 3, width, head_height - 6, ink)
    cv.rect(left + 2, top + 2, width - 4, head_height - 4, shell)
    cv.rect(left + 5, top + 2, width - 10, 2, light)
    cv.rect(left + 4, top + 6, width - 8, head_height - 10, screen)
    cv.rect(cx - 8, chin - 1, 17, 8, ink)
    cv.rect(cx - 6, chin, 13, 6, shell)
    cv.rect(cx - 2, chin + 1, 5, 2, light)

    for direction in (-1, 1):
        lift = int(task == "working" and (i + direction) % 3 == 0)
        cv.rect(cx + direction * 5 - 2, base - 4 - lift, 5, 5, shell)
        arm_y = chin + 2
        if direction == 1 and arm is not None:
            arm_y -= round(-arm * 5)
        cv.rect(cx + direction * 10 - 2, arm_y, 5, 4, light if lift else shell)

    ey = top + 9
    lx, rx = cx - 6, cx + 5
    if ek == "happy":
        for x in (lx, rx):
            cv.rect(x - 1, ey - 1, 3, 2, cursor)
            cv.rect(x - 3, ey + 1, 2, 2, cursor)
            cv.rect(x + 2, ey + 1, 2, 2, cursor)
        cv.rect(cx - 4, ey + 4, 2, 2, cursor)
        cv.rect(cx + 3, ey + 4, 2, 2, cursor)
        cv.rect(cx - 3, ey + 6, 7, 2, cursor)
    elif mk in ("frown", "wail"):
        cv.rect(lx - 3, ey + 2, 3, 2, cursor)
        cv.rect(lx, ey, 3, 2, cursor)
        cv.rect(rx - 2, ey, 3, 2, cursor)
        cv.rect(rx + 1, ey + 2, 3, 2, cursor)
        cv.rect(cx - 3, ey + 4, 7, 2, cursor)
        cv.rect(cx - 5, ey + 6, 2, 2, cursor)
        cv.rect(cx + 4, ey + 6, 2, 2, cursor)
    elif ek in ("closed", "blink", "squeeze"):
        for x in (lx, rx):
            cv.rect(x - 2, ey + 2, 5, 2, cursor)
    else:
        for step in range(3):
            cv.rect(lx - 2 + step, ey + step, 2, 2, cursor)
            cv.rect(lx - step, ey + 3 + step, 2, 2, cursor)
        cv.rect(rx - 2, ey + 4, 6, 2, cursor)
    return cx, top + head_height / 2, half_width, head_height / 2, lx, rx, ey


SUIT = dict(line=(44, 48, 66), fill=(226, 230, 240), hi=(255, 255, 255), shade=(166, 174, 196))
VISOR = dict(line=(70, 78, 104), fill=(24, 28, 48), hi=(24, 28, 48), shade=(16, 18, 34))
VISOR_FACE = (235, 246, 255)


def draw_astronaut(cv, cx, base, sx, sy, arm, ek, mk, i, task):
    """An original astronaut in a white suit, with its face in a dark visor."""
    rx, ry = round(14 * sx), 13 * sy
    cy = base - 12 - ry
    line, fill, shade = SUIT["line"], SUIT["fill"], SUIT["shade"]
    lifts = {d: int(task == "working" and (i + d) % 3 == 0) for d in (-1, 1)}

    # backpack, boots, body and its two buttons
    cv.rect(cx - 12, base - 16, 24, 11, line)
    cv.rect(cx - 11, base - 15, 22, 9, (128, 136, 160))
    for d, lift in lifts.items():
        cv.rect(cx + d * 5 - 3, base - 5 - lift, 6, 6, line)
        cv.rect(cx + d * 5 - 2, base - 4 - lift, 4, 4, shade)
    cv.rect(cx - 8, base - 15, 16, 12, line)
    cv.rect(cx - 7, base - 14, 14, 10, fill)
    cv.rect(cx + 4, base - 14, 3, 10, shade)
    cv.rect(cx - 3, base - 10, 2, 2, (95, 214, 194))
    cv.rect(cx + 1, base - 10, 2, 2, (255, 176, 92))
    for d, lift in lifts.items():
        if d == -1 or arm is None:
            cv.rect(cx + d * 10 - 3, base - 14 - lift, 6, 7, line)
            cv.rect(cx + d * 10 - 2, base - 13 - lift, 4, 5, fill)

    # helmet and visor
    box = (cx - rx - 1, int(cy - ry) - 1, cx + rx + 1, int(cy + ry) + 1)
    paint_shape(cv, ellipse(cx, cy, rx, ry), box, SUIT, (cx, cy), (rx, ry))
    paint_shape(cv, ellipse(cx, cy + 1, rx - 3.5, ry - 4), box, VISOR, (cx, cy), (rx, ry))
    cv.rect(cx + 5, int(cy - ry) + 6, 3, 1, (110, 124, 170))
    cv.set(cx + 8, int(cy - ry) + 7, (110, 124, 170))

    if arm is not None:  # raised beside the helmet, swinging out and back
        swing = (-arm - 0.6) / 0.75
        hand_x, hand_y = cx + 20 - round(3 * swing), base - 20 - round(6 * swing)
        joints = [(cx + 9 + (hand_x - cx - 9) * k / 12, base - 11 + (hand_y - base + 11) * k / 12) for k in range(13)]
        for pad, color in ((1, line), (0, fill)):
            for x, y in joints:
                cv.rect(round(x) - 1 - pad, round(y) - 1 - pad, 3 + 2 * pad, 3 + 2 * pad, color)
            cv.rect(hand_x - 2 - pad, hand_y - 2 - pad, 5 + 2 * pad, 5 + 2 * pad, color)

    c = VISOR_FACE
    ey = int(round(cy)) - 2
    lx, rx_ = cx - 4, cx + 4
    for x, d in ((lx, -1), (rx_, 1)):
        if ek == "happy":
            cv.rect(x - 1, ey, 2, 1, c)
            cv.set(x - 2, ey + 1, c)
            cv.set(x + 1, ey + 1, c)
        elif ek in ("closed", "blink", "squeeze"):
            cv.rect(x - 2, ey + 2, 4, 1, c)
        elif ek == "sad":
            cv.rect(x - 1, ey + 1, 2, 3, c)
            # brows slope down and away from the middle
            for step, rise in ((-2, 2), (-1, 1), (0, 1), (1, 0)):
                cv.set(x + step if d == 1 else x - 1 - step, ey - rise, c)
        else:
            cv.rect(x - 1, ey, 2, 4, c)
    if mk == "smile":
        cv.rect(cx - 1, ey + 6, 2, 1, c)
        cv.set(cx - 2, ey + 5, c)
        cv.set(cx + 1, ey + 5, c)
    elif mk == "open":
        cv.rect(cx - 2, ey + 5, 4, 2, c)
    elif mk in ("frown", "wail"):
        cv.rect(cx - 1, ey + 5, 2, 1, c)
        cv.set(cx - 2, ey + 6, c)
        cv.set(cx + 1, ey + 6, c)
    elif mk == "o":
        cv.rect(cx - 1, ey + 5, 2, 1, c)
    return cx, cy, rx, ry, lx, rx_, ey


ZGLYPH = ["###", "..#", ".#.", "#..", "###"]
SWEAT_GLYPH = [
    "...#...",
    "...##..",
    "..####.",
    ".#####.",
    ".######",
    "#######",
    "#######",
    ".#####.",
    "..###..",
]
QGLYPH = [".##.", "#..#", "..#.", ".#..", "....", ".#.."]


def glyph(cv, g, x, y, c, scale=1):
    for j, row in enumerate(g):
        for i, ch in enumerate(row):
            if ch == "#":
                cv.rect(x + i * scale, y + j * scale, scale, scale, c)


def sparkle(cv, x, y, size, c=SPARK):
    cv.set(x, y, WHITE)
    for d in range(1, size + 1):
        for (dx, dy) in ((d, 0), (-d, 0), (0, d), (0, -d)):
            cv.set(x + dx, y + dy, c)


# ---------------------------------------------------------------------- frames

BASE = 58
CX = 32


def frame(fam, task, emotion, i, n):
    cv = Canvas(FRAME, FRAME)
    t = i / n
    ph = 2 * math.pi * t
    sx = sy = 1.0
    hop = 0.0
    arm = None
    look = 0

    # --- body motion
    if task == "idle":
        sy = 1.0 + 0.04 * math.sin(ph)
        sx = 1.0 - 0.03 * math.sin(ph)
        if emotion == "elated":
            hop = max(0.0, math.sin(ph * 2)) * 5
            sy = 1.0 + (0.08 if hop > 2 else -0.06)
            sx = 2.0 - sy
        elif emotion == "happy":
            hop = max(0.0, math.sin(ph * 2)) * 2
        elif emotion in ("sad", "sob"):
            sy = 0.94 + 0.02 * math.sin(ph)
            sx = 1.04
    elif task == "working":
        hop = abs(math.sin(ph * (2 if n <= 8 else 4))) * 3
        sy = 1.0 - (0.06 if hop < 0.8 else -0.03)
        sx = 2.0 - sy
    elif task == "waiting":
        sy = 1.0 + 0.02 * math.sin(ph)
        look = [-2, -2, 0, 2, 2, 0][int(t * 6) % 6]
    elif task == "sleeping":
        sy = 0.92 + 0.05 * math.sin(ph)
        sx = 1.06 - 0.03 * math.sin(ph)
    elif task == "compacting":
        k = math.sin(ph)
        sy = 1.0 - 0.22 * max(0, k) + 0.08 * max(0, -k)
        sx = 1.0 + 0.18 * max(0, k) - 0.05 * max(0, -k)
    elif task == "waving":
        arm = -0.6 - 0.75 * (0.5 + 0.5 * math.sin(ph * 4))
        hop = max(0.0, math.sin(ph * 2)) * 1.5

    base = BASE - int(round(hop))
    # shadow on the ground
    shw = int(12 - hop)
    for x in range(CX - shw, CX + shw):
        cv.set(x, BASE + 1, (0, 0, 0, 60))
    # --- face expression
    blink = (task in ("idle", "waiting") and i == n - 2 and n >= 5)
    mk, ek = "flat", "open"
    if task == "sleeping":
        ek, mk = "closed", "o"
    elif task == "compacting":
        ek, mk = "squeeze", "flat"
    elif emotion == "happy":
        ek, mk = "happy", "smile"
    elif emotion == "elated":
        ek, mk = "happy", "open"
    elif emotion == "sad":
        ek, mk = "sad", "frown"
    elif emotion == "sob":
        ek, mk = "squeeze", "wail"
    elif task == "working":
        ek, mk = "focus", "flat"
    if blink and ek in ("open", "sad", "focus"):
        ek = "blink"

    if fam == "claude":
        cx, cy, rx, ry, lx, rx_, ey = draw_crab(cv, CX, base, sx, sy, arm, ek, mk, look, i, task)
    elif fam == "codex":
        cx, cy, rx, ry, lx, rx_, ey = draw_pebble(cv, CX, base, sx, sy, arm, ek, mk, look, emotion, task)
    elif fam == "gemini":
        cx, cy, rx, ry, lx, rx_, ey = draw_gemini_saucer(cv, CX, base, sx, sy, ek, mk)
    elif fam == "terminal":
        cx, cy, rx, ry, lx, rx_, ey = draw_terminal_buddy(cv, CX, base, sx, sy, arm, ek, mk, i, task)
    elif fam == "grok":
        cx, cy, rx, ry, lx, rx_, ey = draw_astronaut(cv, CX, base, sx, sy, arm, ek, mk, i, task)
    else:
        cx, cy, rx, ry = draw_body(cv, fam, CX, base, sx, sy, arm)
        cx = int(round(cx))
        lx, rx_, ey = eyes(cv, fam, cx, cy, ek, look)
        mouth(cv, fam, cx + look // 2, ey, mk)
        if emotion in ("happy", "elated") or task in ("waving", "sleeping"):
            cheeks(cv, fam, lx, rx_, ey)

    # --- effects
    if emotion == "sob":
        for side, x0 in ((-1, lx - 1), (1, rx_ + 1)):
            for k in range(6):
                yy = ey + 1 + ((k * 2 + i * 2) % 12)
                cv.set(x0 + side * (1 + k // 3), yy, TEAR if k % 2 == 0 else TEAR_HI)
    elif emotion == "sad" and task != "sleeping":
        d = (i % n) / n
        cv.set(rx_ + 2, ey + 2 + int(d * 6), TEAR)
    if task == "working":
        drop_x = min(FRAME - 8, cx + int(rx) + 5)
        drop_y = max(1, int(cy - ry) - 6 + int(t * 6) % 3)
        glyph(cv, SWEAT_GLYPH, drop_x, drop_y, SWEAT)
        cv.rect(drop_x + 2, drop_y + 4, 2, 2, TEAR_HI)
        # speed lines on the trailing side
        for k in range(3):
            if (i + k) % 2 == 0:
                cv.rect(cx - int(rx) - 6, int(cy) - 3 + k * 4, 3, 1, (255, 255, 255, 150))
    if task == "sleeping":
        for k in range(2):
            phase = (t + k * 0.5) % 1.0
            zx = cx + 9 + int(phase * 16)
            zy = max(1, int(cy - ry) - 11 - int(phase * 16))
            glyph(cv, ZGLYPH, zx, zy, (*ZZZ, int(255 * (1 - phase * 0.45))), scale=2)
    if task == "waiting":
        if int(t * 6) % 6 < 4:
            glyph(cv, QGLYPH, cx + 11, int(cy - ry) - 8, (255, 255, 255))
    if task == "compacting":
        for k, dx in enumerate((-rx - 4, rx + 3)):
            if (i + k) % 2 == 0:
                cv.rect(cx + dx, cy - 1, 2, 1, (255, 255, 255, 180))
                cv.rect(cx + dx, cy + 2, 2, 1, (255, 255, 255, 180))
    if emotion == "elated" and task != "sleeping":
        spots = [(10, 22), (52, 18), (8, 40), (55, 38), (20, 10), (45, 8)]
        for k, (sx_, sy_) in enumerate(spots):
            ph2 = (t * 3 + k * 0.37) % 1.0
            if ph2 < 0.5:
                sparkle(cv, sx_, sy_, 1 if ph2 < 0.25 else 2)
    if emotion == "happy" and task == "idle":
        ph2 = (t * 2) % 1.0
        if ph2 < 0.3:
            # little heart
            hx, hy = cx + 14, int(cy - ry) - 4 - int(ph2 * 10)
            for (dx, dy) in ((0, 0), (2, 0), (-1, 1), (0, 1), (1, 1), (2, 1), (3, 1), (0, 2), (1, 2), (2, 2), (1, 3)):
                cv.set(hx + dx, hy + dy, (255, 110, 140))
    return cv


def sheet(fam, task, emotion, n, mirror=False):
    out = Canvas(FRAME * n, FRAME)
    for i in range(n):
        out.blit(frame(fam, task, emotion, i, n), i * FRAME, 0, mirror=mirror)
    return out


# ------------------------------------------------------------------ background


def hash2(x, y, s=0):
    h = (x * 374761393 + y * 668265263 + s * 2147483647) & 0xFFFFFFFF
    h = (h ^ (h >> 13)) * 1274126177 & 0xFFFFFFFF
    return (h ^ (h >> 16)) / 0xFFFFFFFF


def grass_texture():
    lo = 128
    g = Canvas(lo, lo)
    greens = [(52, 120, 64), (62, 138, 70), (74, 154, 76), (88, 170, 84)]
    for y in range(lo):
        for x in range(lo):
            v = (math.sin(x * 0.21 + y * 0.07) + math.sin(y * 0.17 - x * 0.05) + 2) / 4
            v = v * 0.6 + hash2(x, y) * 0.4
            g.set(x, y, greens[min(3, int(v * 4))])
    for k in range(160):  # blades
        x, y = int(hash2(k, 1) * lo), int(hash2(k, 2) * lo)
        g.set(x, y, (112, 190, 96)); g.set(x, y - 1, (132, 204, 108))
    flowers = [(255, 244, 200), (255, 190, 210), (200, 210, 255)]
    for k in range(26):
        x, y = int(hash2(k, 7) * lo), int(hash2(k, 8) * lo)
        c = flowers[k % 3]
        for (dx, dy) in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            g.set(x + dx, y + dy, c)
        g.set(x, y, (255, 214, 90))
    big = Canvas(512, 512)
    for y in range(512):
        for x in range(512):
            big.px[y][x] = g.px[y // 4][x // 4]
    return big


def forest_scene(w=300, h=104):
    """Pixel-art enchanted forest: misty teal depths, twisted trunks, moss, fireflies, mossy floor."""
    cv = Canvas(w, h)
    floor_y = 54  # where the forest floor starts

    def lerp(a, b, t):
        return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

    # 1. sky / mist gradient, banded for a pixel-art look
    top, mist = (14, 40, 48), (70, 140, 138)
    for y in range(h):
        t = min(1.0, y / floor_y)
        t = round(t * 7) / 7
        col = lerp(top, mist, t)
        for x in range(w):
            cv.set(x, y, col)

    # 2. far trunks (pale, misty) and 3. mid trunks (darker teal)
    def trunks(count, seed, color, wmin, wmax, base_y):
        for k in range(count):
            x0 = int(hash2(k, seed) * w)
            tw = wmin + int(hash2(k, seed + 1) * (wmax - wmin))
            for y in range(0, base_y):
                for x in range(x0, x0 + tw):
                    shade = color if (x - x0) > tw // 3 else lerp(color, (0, 0, 0), 0.18)
                    cv.set(x % w, y, shade)
    trunks(26, 11, (92, 160, 156), 2, 5, floor_y)
    trunks(16, 23, (40, 96, 98), 3, 8, floor_y + 2)

    # far canopy bands across the top
    for x in range(w):
        depth = int(6 + 5 * math.sin(x * 0.09) + 4 * math.sin(x * 0.031 + 1.3) + hash2(x, 5) * 3)
        for y in range(depth):
            cv.set(x, y, (10, 30, 36))

    # 4. bushes along the back of the floor
    bush_cols = [(36, 92, 52), (48, 116, 60), (62, 138, 66)]
    for k in range(34):
        cx = int(hash2(k, 31) * w)
        r = 5 + int(hash2(k, 32) * 7)
        for y in range(floor_y - r, floor_y + 3):
            for x in range(cx - r * 2, cx + r * 2):
                dx, dy = (x - cx) / (r * 1.6), (y - floor_y) / r
                if dx * dx + dy * dy <= 1:
                    v = 0 if dy > -0.3 else 1 if dy > -0.7 else 2
                    if hash2(x, y, 7) > 0.85:
                        v = max(0, v - 1)
                    cv.set(x % w, y, bush_cols[v])

    # 5. mossy forest floor (deep band where the mascots stand)
    floor_cols = [(30, 72, 42), (42, 94, 46), (60, 120, 50), (86, 150, 56), (118, 182, 66)]
    for y in range(floor_y, h):
        t = (y - floor_y) / (h - floor_y)
        for x in range(w):
            # darker and mossier at the back, brighter at the front edge
            v = t * 3.4 + hash2(x, y, 41) * 0.9 + 0.25 * math.sin(x * 0.31 + hash2(y, 3) * 6)
            cv.set(x, y, floor_cols[min(4, max(0, int(v)))])
    # scattered moss clumps and pebbles
    for k in range(60):
        x = int(hash2(k, 44) * w)
        y = floor_y + 3 + int(hash2(k, 45) * (h - floor_y - 6))
        c = (138, 196, 80) if k % 3 else (96, 110, 96)
        cv.set(x, y, c)
        cv.set(x + 1, y, c)
    # grass tufts sticking up into the bushes
    for x in range(w):
        if hash2(x, 51) > 0.55:
            ht = 1 + int(hash2(x, 52) * 3)
            for y in range(floor_y - ht, floor_y):
                cv.set(x, y, (104, 172, 60) if y > floor_y - ht else (132, 196, 72))
    # little dirt edge peeking at the very bottom
    for x in range(w):
        d = 2 + int(hash2(x, 61) * 3)
        for y in range(h - d, h):
            cv.set(x, y, (58, 38, 26) if y > h - d else (84, 56, 34))

    # 6. big twisted foreground trunks with roots
    def twisted_trunk(cx, width, phase):
        bark = [(70, 44, 28), (104, 68, 40), (140, 96, 58), (170, 124, 76)]
        for y in range(0, floor_y + 8):
            sway = int(4 * math.sin(y * 0.11 + phase) + 2 * math.sin(y * 0.27 + phase * 2))
            flare = max(0, (y - (floor_y - 14))) * 0.9  # roots spread at the base
            half = width / 2 + flare
            for x in range(int(cx + sway - half), int(cx + sway + half) + 1):
                rel = (x - (cx + sway - half)) / (2 * half)
                tone = 1
                if rel < 0.18:
                    tone = 0
                elif rel > 0.6:
                    tone = 2 if rel < 0.85 else 3
                # spiral bark grooves
                if math.sin(y * 0.5 - rel * 6 + phase) > 0.75:
                    tone = max(0, tone - 1)
                cv.set(x, y, bark[tone])
            # edge outline
            cv.set(int(cx + sway - half) - 1, y, (34, 22, 16))
            cv.set(int(cx + sway + half) + 1, y, (34, 22, 16))
        # a crooked branch
        by = int(14 + phase * 3) % 20 + 10
        for i in range(18):
            bx = cx + (i if phase > 1 else -i)
            yy = by - int(i * 0.45)
            for t in range(2):
                cv.set(bx, yy + t, bark[1 if t else 2])
    twisted_trunk(18, 14, 0.4)
    twisted_trunk(150, 9, 2.1)
    twisted_trunk(276, 16, 1.2)

    # 7. hanging moss strands from the canopy
    moss = [(22, 58, 44), (34, 80, 56)]
    for k in range(70):
        x = int(hash2(k, 71) * w)
        length = 6 + int(hash2(k, 72) ** 2 * 34)
        for y in range(0, length):
            cv.set(x, y, moss[(y // 3) % 2])
            if y == length - 1 and hash2(k, 73) > 0.5:
                cv.set(x, y + 1, moss[0])

    # 8. flowers on the floor
    petals = [(240, 86, 72), (250, 206, 74), (236, 140, 200)]
    for k in range(9):
        fx = int(hash2(k, 81) * (w - 8)) + 4
        fy = floor_y + 6 + int(hash2(k, 82) * (h - floor_y - 14))
        c = petals[k % 3]
        for dx, dy in ((0, -1), (-1, 0), (1, 0), (0, 1)):
            cv.set(fx + dx, fy + dy, c)
        cv.set(fx, fy, (255, 240, 170))

    # 9. fireflies
    for k in range(40):
        x = int(hash2(k, 91) * w)
        y = 6 + int(hash2(k, 92) * (floor_y + 10))
        cv.set(x, y, (255, 230, 110))
        if hash2(k, 93) > 0.7:
            cv.set(x + 1, y, (200, 170, 70))
    return cv


def ground_tile():
    c = Canvas(16, 16)
    tones = [(150, 112, 78), (162, 122, 86), (174, 134, 94)]
    for y in range(16):
        for x in range(16):
            v = hash2(x, y, 3)
            c.set(x, y, tones[0 if v < 0.25 else 1 if v < 0.8 else 2])
    for (x, y) in ((3, 4), (11, 9), (7, 13), (13, 2)):
        c.set(x, y, (126, 92, 64)); c.set(x + 1, y, (190, 152, 110))
    return c


def crater():
    c = Canvas(32, 32)
    for y in range(32):
        for x in range(32):
            d = math.hypot((x + 0.5 - 16) / 14, (y + 0.5 - 17) / 11)
            if d <= 1.0:
                if d > 0.78:
                    col = (186, 146, 104) if y < 17 else (128, 94, 66)
                elif d > 0.6:
                    col = (112, 82, 58)
                else:
                    col = (96, 70, 50) if hash2(x, y, 9) > 0.15 else (84, 60, 44)
                c.set(x, y, col)
    for (x, y) in ((12, 15), (18, 19), (15, 20)):
        c.set(x, y, (140, 108, 80))
    return c


def water_tile(f):
    c = Canvas(16, 16)
    t = f / 8.0
    for y in range(16):
        for x in range(16):
            v = (math.sin(2 * math.pi * (x / 16 + t)) + math.sin(2 * math.pi * (y / 16 * 2 - t))
                 + math.sin(2 * math.pi * ((x + y) / 16 + 2 * t)))
            if v > 1.9:
                col = (190, 236, 255)
            elif v > 0.9:
                col = (92, 176, 232)
            elif v > -1.2:
                col = (62, 146, 214)
            else:
                col = (48, 122, 192)
            c.set(x, y, col)
    return c


def app_icon(size):
    hi = 64  # design grid
    cv = Canvas(hi, hi)
    top, bot = (255, 226, 196), (255, 170, 160)
    r = 11
    for y in range(6, 58):
        for x in range(6, 58):
            dx = max(6 + r - x, 0, x - (57 - r))
            dy = max(6 + r - y, 0, y - (57 - r))
            if dx * dx + dy * dy <= r * r:
                k = (y - 6) / 52
                cv.set(x, y, tuple(int(a + (b - a) * k) for a, b in zip(top, bot)))
    # grass strip
    for x in range(6, 58):
        for y in range(46, 58):
            if cv.get(x, y)[3]:
                cv.set(x, y, (88, 170, 84) if y > 46 else (132, 204, 108))
    m = frame("claude", "idle", "happy", 0, 6)
    cv.blit(m, 0, -12)
    out = Canvas(size, size)
    for y in range(size):
        for x in range(size):
            out.px[y][x] = cv.px[y * hi // size][x * hi // size]
    return out


# ------------------------------------------------------------------------ main


def existing_frame_counts():
    counts = {}
    for name in sorted(os.listdir(ASSETS)):
        p = os.path.join(ASSETS, name, "sprite_sheet.png")
        if name.endswith(".imageset") and os.path.exists(p):
            with open(p, "rb") as f:
                f.read(16)
                w, h = struct.unpack(">II", f.read(8))
            counts[name[:-9]] = w // h
    return counts


def main():
    preview = None
    if "--preview" in sys.argv:
        preview = sys.argv[sys.argv.index("--preview") + 1]

    def save(rel, cv):
        write_png(os.path.join(ASSETS, rel), cv.w, cv.h, cv.px)
        if preview:
            write_png(os.path.join(preview, rel.replace("/", "__")), cv.w, cv.h, cv.px)

    only = {"--terminal-buddy-only": "terminal", "--gemini-only": "gemini", "--grok-only": "grok"}
    family = next((only[arg] for arg in sys.argv if arg in only), None)
    if family:
        import json

        for name, n in existing_frame_counts().items():
            if not name.startswith("codex_"):
                continue
            _, task, emotion, *rest = name.split("_")
            image_set = f"{family}_{name.removeprefix('codex_')}.imageset"
            directory = os.path.join(ASSETS, image_set)
            os.makedirs(directory, exist_ok=True)
            with open(os.path.join(directory, "Contents.json"), "w") as manifest:
                json.dump({
                    "images": [{"filename": "sprite_sheet.png", "idiom": "universal"}],
                    "info": {"author": "xcode", "version": 1},
                }, manifest, indent=2)
                manifest.write("\n")
            save(f"{image_set}/sprite_sheet.png", sheet(family, task, emotion, n, "flipped" in rest))
        return

    effects_only = "--effects-only" in sys.argv
    for name, n in existing_frame_counts().items():
        fam, task, emotion, *rest = name.split("_")
        if effects_only and (fam not in ("claude", "codex", "terminal", "gemini", "grok") or task not in ("working", "sleeping")):
            continue
        mirror = bool(rest and rest[0] == "flipped")
        save(f"{name}.imageset/sprite_sheet.png", sheet(fam, task, emotion, n, mirror))
        print(f"{name}: {n} frames")

    if effects_only:
        return

    save("GrassIsland.imageset/grass.png", grass_texture())
    save("IslandGround.imageset/background.png", ground_tile())
    save("ForestIsland.imageset/forest.png", forest_scene())
    save("IslandCrater.imageset/background.png", crater())
    for f in range(8):
        save(f"IslandWater{f}.imageset/background.png", water_tile(f))
    for s in (16, 32, 64, 128, 256, 512, 1024):
        save(f"AppIcon.appiconset/icon_{s}x{s}.png", app_icon(s))
    print("done")


if __name__ == "__main__":
    main()

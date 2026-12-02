#!/usr/bin/env python3
"""Draw the alternate island scenes on the same 300 × 104 grid as the forest."""
import json
import math
import random
from pathlib import Path

from generate_art import ASSETS, Canvas, write_png

WIDTH, HEIGHT = 300, 104


def mix(a, b, fraction):
    return tuple(round(first + (second - first) * fraction) for first, second in zip(a, b))


def gradient(top, bottom, horizon=HEIGHT - 1):
    scene = Canvas(WIDTH, HEIGHT)
    for y in range(HEIGHT):
        scene.px[y] = [(*mix(top, bottom, min(y / horizon, 1)), 255)] * WIDTH
    return scene


def polygon(scene, points, color):
    edges = tuple(zip(points, points[1:] + points[:1]))
    for y in range(max(0, min(point[1] for point in points)), min(HEIGHT, max(point[1] for point in points))):
        intersections = sorted(
            x1 + (y + 0.5 - y1) * (x2 - x1) / (y2 - y1)
            for (x1, y1), (x2, y2) in edges
            if min(y1, y2) <= y + 0.5 < max(y1, y2)
        )
        for left, right in zip(intersections[::2], intersections[1::2]):
            start, end = math.ceil(left - 0.5), math.ceil(right - 0.5)
            scene.rect(start, y, end - start, 1, color)


def disk(scene, x, y, rx, ry, color):
    for dy in range(-ry, ry + 1):
        half = round(rx * math.sqrt(max(0, 1 - (dy / ry) ** 2)))
        scene.rect(x - half, y + dy, 2 * half + 1, 1, color)


def grain(scene, seed, count, start, colors):
    rng = random.Random(seed)
    for _ in range(count):
        x, y = rng.randrange(WIDTH), rng.randrange(start, HEIGHT)
        scene.rect(x, y, rng.choice((1, 1, 2, 3)), 1, rng.choice(colors))


def desert():
    scene = gradient((46, 36, 68), (190, 101, 78), 66)
    disk(scene, 233, 31, 20, 20, (246, 163, 103))
    for y in (34, 40, 46):
        scene.rect(213, y, 41, 1, mix((190, 101, 78), (246, 163, 103), 0.55))
    polygon(scene, [(0, 52), (18, 51), (36, 37), (67, 37), (85, 56), (143, 62),
                    (183, 54), (205, 43), (228, 43), (254, 57), (300, 61), (300, 104), (0, 104)],
            (123, 67, 78))
    polygon(scene, [(0, 69), (35, 58), (70, 56), (124, 65), (164, 72), (226, 58), (300, 60),
                    (300, 104), (0, 104)], (164, 92, 72))
    polygon(scene, [(0, 76), (49, 67), (92, 70), (165, 80), (244, 69), (300, 72),
                    (300, 104), (0, 104)], (114, 67, 62))
    polygon(scene, [(0, 91), (64, 79), (128, 83), (207, 88), (300, 79), (300, 104), (0, 104)],
            (132, 79, 62))
    grain(scene, 12, 300, 83, ((142, 88, 67), (158, 96, 71), (104, 63, 58)))
    for x, base, height in ((22, 81, 24), (46, 74, 12), (267, 78, 22), (282, 87, 13)):
        y = base - height
        scene.rect(x, y, 4, height, (44, 66, 62))
        scene.rect(x + 1, y + 1, 1, height - 1, (68, 89, 67))
        scene.rect(x - 4, y + 6, 2, 7, (44, 66, 62))
        scene.rect(x - 3, y + 12, 5, 2, (44, 66, 62))
        scene.rect(x + 4, y + 10, 5, 2, (44, 66, 62))
        scene.rect(x + 7, y + 5, 2, 6, (44, 66, 62))
    return scene


def cottage(scene, x, base, width, height, roof, wall):
    top = base - height
    scene.rect(x + width - 7, top - 12, 4, 10, (69, 51, 67))
    scene.rect(x, top, width, height, wall)
    polygon(scene, [(x - 4, top + 1), (x + width // 2, top - 15), (x + width + 4, top + 1)], roof)
    scene.rect(x - 3, top, width + 6, 2, (69, 46, 58))
    scene.rect(x + width // 2 - 3, base - 11, 7, 11, (65, 49, 58))
    for window_x in (x + 5, x + width - 11):
        scene.rect(window_x - 1, top + 5, 8, 8, (92, 59, 55))
        scene.rect(window_x, top + 6, 6, 6, (243, 173, 89))
        scene.rect(window_x + 2, top + 6, 1, 6, (125, 79, 54))
        scene.rect(window_x, top + 8, 6, 1, (125, 79, 54))


def village():
    scene = gradient((31, 36, 70), (126, 97, 118), 65)
    disk(scene, 62, 23, 11, 11, (226, 197, 163))
    disk(scene, 66, 20, 10, 10, mix((31, 36, 70), (126, 97, 118), 0.29))
    grain(scene, 52, 30, 8, ((120, 126, 165), (181, 166, 183)))
    polygon(scene, [(0, 59), (43, 40), (73, 53), (120, 42), (170, 59), (227, 47), (300, 56),
                    (300, 104), (0, 104)], (60, 63, 91))
    polygon(scene, [(0, 64), (60, 61), (100, 68), (172, 64), (243, 61), (300, 65),
                    (300, 104), (0, 104)], (49, 69, 68))
    cottage(scene, 9, 72, 38, 24, (126, 61, 77), (139, 102, 84))
    cottage(scene, 52, 69, 30, 20, (93, 65, 103), (119, 90, 84))
    cottage(scene, 213, 70, 31, 19, (119, 62, 81), (141, 102, 86))
    cottage(scene, 252, 74, 36, 24, (98, 68, 103), (130, 101, 83))
    polygon(scene, [(130, 67), (150, 67), (165, 76), (207, 85), (244, 104), (135, 104),
                    (148, 91), (139, 82), (122, 76)], (112, 88, 78))
    grain(scene, 27, 260, 76, ((72, 88, 72), (81, 92, 71), (94, 78, 71)))
    for x, y in ((96, 78), (198, 77)):
        disk(scene, x, y - 11, 7, 6, (91, 81, 69))
        scene.rect(x, y - 14, 2, 14, (61, 49, 56))
        scene.rect(x - 2, y - 15, 6, 5, (252, 195, 105))
        scene.rect(x - 3, y - 16, 8, 1, (62, 52, 57))
    return scene


def void():
    scene = gradient((11, 11, 24), (27, 24, 52), 70)
    rng = random.Random(38)
    for _ in range(200):
        x, y = rng.randrange(WIDTH), rng.randrange(HEIGHT)
        if abs(y - (59 - x * 0.105)) < rng.randrange(3, 15):
            scene.set(x, y, rng.choice(((38, 33, 69), (50, 40, 83), (55, 49, 106))))
    for _ in range(85):
        x, y = rng.randrange(WIDTH), rng.randrange(4, 89)
        scene.set(x, y, rng.choice(((78, 91, 132), (94, 80, 141), (126, 129, 173), (174, 169, 216))))
    disk(scene, 224, 35, 18, 18, (94, 78, 162))
    disk(scene, 222, 34, 17, 17, (13, 13, 30))
    for x, y in ((40, 24), (78, 44), (165, 15), (270, 54)):
        scene.rect(x - 2, y, 5, 1, (123, 119, 177))
        scene.rect(x, y - 2, 1, 5, (123, 119, 177))
        scene.set(x, y, (226, 219, 252))
    polygon(scene, [(0, 84), (52, 81), (76, 85), (113, 78), (165, 78), (196, 84),
                    (212, 82), (252, 86), (300, 82), (300, 104), (0, 104)], (47, 40, 77))
    polygon(scene, [(0, 89), (52, 86), (76, 90), (113, 82), (165, 82), (196, 89),
                    (212, 86), (252, 91), (300, 86), (300, 104), (0, 104)], (28, 25, 48))
    grain(scene, 55, 125, 91, ((46, 36, 70), (55, 42, 83), (62, 49, 91)))
    return scene


def mushroom_grotto():
    scene = gradient((17, 33, 52), (39, 66, 78), 84)
    polygon(scene, [(0, 0), (114, 0), (98, 13), (74, 10), (56, 25), (39, 20), (19, 38), (0, 34)],
            (23, 28, 53))
    polygon(scene, [(300, 0), (221, 0), (229, 12), (246, 15), (255, 33), (281, 21), (300, 31)],
            (26, 29, 57))
    polygon(scene, [(0, 77), (46, 67), (82, 72), (114, 79), (193, 78), (224, 69), (270, 71),
                    (300, 77), (300, 104), (0, 104)], (37, 47, 66))
    polygon(scene, [(0, 88), (60, 80), (119, 86), (175, 86), (226, 79), (300, 84), (300, 104), (0, 104)],
            (40, 57, 73))
    grain(scene, 36, 240, 86, ((54, 71, 85), (55, 81, 91), (69, 89, 91)))
    for x, base, cap_y, size, hue in (
        (26, 83, 49, 20, (110, 111, 224)), (56, 88, 66, 12, (74, 170, 172)),
        (89, 82, 64, 9, (113, 107, 191)), (223, 82, 63, 11, (75, 156, 163)),
        (259, 84, 46, 21, (140, 100, 215)), (282, 88, 64, 12, (78, 171, 169)),
    ):
        disk(scene, x, base - 1, size, 4, (50, 76, 92))
        scene.rect(x - 2, cap_y, 5, base - cap_y, (95, 121, 147))
        scene.rect(x - 1, cap_y, 2, base - cap_y, (143, 169, 184))
        disk(scene, x, cap_y + 2, size, max(2, size // 4), mix(hue, (41, 42, 74), 0.46))
        disk(scene, x, cap_y - 3, size - 1, size // 2, hue)
        scene.rect(x - size + 2, cap_y + 1, 2 * size - 3, 2, mix(hue, (190, 242, 227), 0.52))
        for offset in (-size // 2, 2, size // 3):
            scene.rect(x + offset, cap_y - size // 3, 2, 2, mix(hue, (218, 241, 255), 0.66))
    rng = random.Random(106)
    for _ in range(58):
        x, y = rng.randrange(WIDTH), rng.randrange(21, 86)
        scene.set(x, y, rng.choice(((87, 148, 165), (121, 179, 176), (185, 206, 183))))
    return scene


def save_scene(name, scene):
    directory = Path(ASSETS) / f"{name}.imageset"
    directory.mkdir(parents=True, exist_ok=True)
    write_png(directory / "scene.png", scene.w, scene.h, scene.px)
    (directory / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "scene.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")


if __name__ == "__main__":
    for name, draw in (
        ("DesertIsland", desert),
        ("VillageIsland", village),
        ("VoidIsland", void),
        ("MushroomGrottoIsland", mushroom_grotto),
    ):
        save_scene(name, draw())

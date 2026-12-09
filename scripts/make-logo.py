#!/usr/bin/env python3
"""Generates the placeholder package logo (Assets/Logo.png).

The manifest needs a 150x150 PNG. This script keeps the asset reproducible
instead of committing an opaque binary: a blue rounded tile with a document
page and a red "PDF" badge. Replace it with real artwork before release.

Usage: python3 scripts/make-logo.py
"""

import struct
import zlib
from pathlib import Path

SIZE = 150
BLUE = (11, 95, 206, 255)
WHITE = (255, 255, 255, 255)
PAGE_SHADOW = (214, 223, 240, 255)
FOLD = (198, 210, 232, 255)
LINE = (154, 170, 196, 255)
RED = (192, 57, 43, 255)
RED_DARK = (150, 40, 30, 255)

# 3x5 bitmap glyphs for the badge.
GLYPHS = {
    "P": ("111", "101", "111", "100", "100"),
    "D": ("110", "101", "101", "101", "110"),
    "F": ("111", "100", "110", "100", "100"),
}


def canvas():
    return [[(0, 0, 0, 0) for _ in range(SIZE)] for _ in range(SIZE)]


def blend(pixels, x, y, color):
    if not (0 <= x < SIZE and 0 <= y < SIZE):
        return
    src = color
    dst = pixels[y][x]
    alpha = src[3] / 255.0
    pixels[y][x] = (
        round(src[0] * alpha + dst[0] * (1 - alpha)),
        round(src[1] * alpha + dst[1] * (1 - alpha)),
        round(src[2] * alpha + dst[2] * (1 - alpha)),
        max(src[3], dst[3]),
    )


def rounded_rect(pixels, x0, y0, x1, y1, radius, color):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            dx = max(x0 + radius - x, x - (x1 - radius), 0)
            dy = max(y0 + radius - y, y - (y1 - radius), 0)
            if dx * dx + dy * dy <= radius * radius:
                blend(pixels, x, y, color)


def rect(pixels, x0, y0, x1, y1, color):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            blend(pixels, x, y, color)


def draw_glyph(pixels, glyph, x0, y0, scale, color):
    for row, pattern in enumerate(GLYPHS[glyph]):
        for column, bit in enumerate(pattern):
            if bit == "1":
                rect(
                    pixels,
                    x0 + column * scale,
                    y0 + row * scale,
                    x0 + column * scale + scale - 1,
                    y0 + row * scale + scale - 1,
                    color,
                )


def build():
    pixels = canvas()

    # Rounded blue tile.
    rounded_rect(pixels, 3, 3, SIZE - 4, SIZE - 4, 26, BLUE)

    # Document page with a folded top-right corner.
    page_x0, page_y0, page_x1, page_y1 = 42, 22, 108, 118
    rect(pixels, page_x0 + 2, page_y0 + 2, page_x1 + 2, page_y1 + 2, PAGE_SHADOW)
    rect(pixels, page_x0, page_y0, page_x1, page_y1, WHITE)
    fold = 22
    for offset in range(fold):
        for step in range(fold - offset):
            blend(pixels, page_x1 - fold + offset, page_y0 + step, FOLD)
    rect(pixels, page_x1 - fold, page_y0, page_x1, page_y0, FOLD)

    # Text lines.
    for index, width in enumerate((44, 38, 30)):
        top = 52 + index * 10
        rect(pixels, page_x0 + 8, top, page_x0 + 8 + width, top + 3, LINE)

    # PDF badge.
    rounded_rect(pixels, 24, 92, 126, 132, 8, RED_DARK)
    rounded_rect(pixels, 24, 90, 126, 128, 8, RED)

    # Badge lettering, centred: 3 glyphs at scale 3, 2px gaps.
    scale = 3
    glyph_width = 3 * scale
    gap = 2
    total = glyph_width * 3 + gap * 2
    x = (SIZE - total) // 2
    y = 103
    for glyph in "PDF":
        draw_glyph(pixels, glyph, x, y, scale, WHITE)
        x += glyph_width + gap

    return pixels


def write_png(pixels, path):
    raw = bytearray()
    for row in pixels:
        raw.append(0)  # filter type 0
        for pixel in row:
            raw.extend(pixel)

    def chunk(tag, payload):
        return (
            struct.pack(">I", len(payload))
            + tag
            + payload
            + struct.pack(">I", zlib.crc32(tag + payload) & 0xFFFFFFFF)
        )

    header = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)
    data = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


if __name__ == "__main__":
    root = Path(__file__).resolve().parent.parent
    target = root / "Assets" / "Logo.png"
    write_png(build(), target)
    print(f"wrote {target} ({target.stat().st_size} bytes)")

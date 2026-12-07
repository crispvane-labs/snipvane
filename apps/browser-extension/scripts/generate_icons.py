#!/usr/bin/env python3
"""Generates minimal metadata-free RGBA PNG icons (16x16, 48x48, 128x128) using Python stdlib only."""

from __future__ import annotations

import pathlib
import struct
import zlib

EXT_ROOT = pathlib.Path(__file__).resolve().parents[1]
ICONS_DIR = EXT_ROOT / "icons"
SIZES = (16, 48, 128)


def png_chunk(chunk_type: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)


def blend(dst: tuple[int, int, int, int], src: tuple[int, int, int, int]) -> tuple[int, int, int, int]:
    sa = src[3] / 255.0
    da = dst[3] / 255.0
    out_a = sa + da * (1.0 - sa)
    if out_a <= 0.0:
        return (0, 0, 0, 0)
    r = int(round((src[0] * sa + dst[0] * da * (1.0 - sa)) / out_a))
    g = int(round((src[1] * sa + dst[1] * da * (1.0 - sa)) / out_a))
    b = int(round((src[2] * sa + dst[2] * da * (1.0 - sa)) / out_a))
    return (max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)), int(round(out_a * 255)))


def render_icon(size: int) -> bytes:
    # Dark slate background (#0f172a), subtle border (#334155), cyan (#38bdf8) & emerald (#34d399).
    pad = size * 0.0625
    radius = size * 0.22
    half = size / 2.0
    box_half = (size - 2 * pad) / 2.0 - radius

    raw_rows = bytearray()
    for y in range(size):
        raw_rows.append(0)  # Filter type 0 (None)
        py = y + 0.5
        for x in range(size):
            px = x + 0.5
            # Rounded rectangle SDF
            dx = max(abs(px - half) - box_half, 0.0)
            dy = max(abs(py - half) - box_half, 0.0)
            dist = (dx * dx + dy * dy) ** 0.5 - radius
            alpha = max(0.0, min(1.0, 0.5 - dist))
            if alpha <= 0.0:
                raw_rows.extend((0, 0, 0, 0))
                continue

            # Slight gradient fill #0f172a -> #1e293b
            t = (px + py) / (2.0 * size)
            bg_r = int(round(15 + 15 * t))
            bg_g = int(round(23 + 18 * t))
            bg_b = int(round(42 + 17 * t))
            pixel = (bg_r, bg_g, bg_b, int(round(255 * alpha)))

            # Subtle inner rim
            border_band = max(0.0, 1.0 - abs(dist + max(1.0, size * 0.04)) / max(1.0, size * 0.03))
            if border_band > 0.0:
                pixel = blend(pixel, (51, 65, 85, int(round(210 * border_band))))

            nx = px / size
            ny = py / size

            # Cyan semicolon left glyph: top dot & bottom tail
            dot_d = ((nx - 0.30) ** 2 + (ny - 0.37) ** 2) ** 0.5
            if dot_d <= 0.075:
                cov = max(0.0, min(1.0, (0.075 - dot_d) * size))
                pixel = blend(pixel, (56, 189, 248, int(round(255 * cov))))

            tail_d = abs((nx - 0.29) + (ny - 0.56) * 0.35)
            if 0.50 <= ny <= 0.67 and tail_d <= 0.062:
                cov = max(0.0, min(1.0, (0.062 - tail_d) * size))
                pixel = blend(pixel, (56, 189, 248, int(round(255 * cov))))

            # Emerald expansion arrow on right: shaft + arrowhead
            if 0.43 <= nx <= 0.76 and abs(ny - 0.50) <= 0.055:
                cov = max(0.0, min(1.0, (0.055 - abs(ny - 0.50)) * size))
                pixel = blend(pixel, (52, 211, 153, int(round(255 * cov))))

            if 0.61 <= nx <= 0.78:
                head_dist = abs(abs(ny - 0.50) - (0.78 - nx) * 0.92)
                if head_dist <= 0.060:
                    cov = max(0.0, min(1.0, (0.060 - head_dist) * size))
                    pixel = blend(pixel, (52, 211, 153, int(round(255 * cov))))

            raw_rows.extend(pixel)

    signature = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    compressed = zlib.compress(bytes(raw_rows), level=9)
    return (
        signature
        + png_chunk(b"IHDR", ihdr)
        + png_chunk(b"IDAT", compressed)
        + png_chunk(b"IEND", b"")
    )


def main() -> None:
    ICONS_DIR.mkdir(parents=True, exist_ok=True)
    for size in SIZES:
        out_path = ICONS_DIR / f"icon-{size}.png"
        out_path.write_bytes(render_icon(size))
        print(f"Generated {out_path.name} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()

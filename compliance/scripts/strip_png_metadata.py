#!/usr/bin/env python3
"""Removes the text and EXIF chunks that `audit_pii_and_size.py` forbids from PNG files, leaving the image untouched.

Usage: strip_png_metadata.py FILE.png [FILE.png ...]

Only the chunks tEXt, iTXt, zTXt and eXIf are removed. Every other chunk, including the image data and the colour
information, is copied byte for byte, so the picture does not change.
"""

import pathlib
import struct
import sys

PNG_SIG = b"\x89PNG\r\n\x1a\n"
REMOVED_CHUNKS = {b"tEXt", b"iTXt", b"zTXt", b"eXIf"}


def strip(data: bytes) -> tuple[bytes, list[str]]:
    if not data.startswith(PNG_SIG):
        raise ValueError("not a PNG file")
    kept, removed, pos = [PNG_SIG], [], len(PNG_SIG)
    while pos < len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        chunk_type = data[pos + 4 : pos + 8]
        end = pos + 12 + length
        if end > len(data):
            raise ValueError("truncated chunk")
        if chunk_type in REMOVED_CHUNKS:
            removed.append(chunk_type.decode("ascii"))
        else:
            kept.append(data[pos:end])
        pos = end
    return b"".join(kept), removed


def main() -> int:
    for name in sys.argv[1:]:
        path = pathlib.Path(name)
        stripped, removed = strip(path.read_bytes())
        if removed:
            path.write_bytes(stripped)
        print(f"{path}: removed {', '.join(removed) or 'nothing'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

"""Checks Android shared libraries (.so files) for devices with 16 KB memory pages.

A library passes when:
- it has ELF LOAD segments, and each is aligned to a multiple of 16 KB (0x4000), and
- its RELRO region shares no 16 KB page with bytes of a writable or executable LOAD segment outside the region.
  After relocation, Android's linker makes the region read-only in whole pages, so such bytes become read-only too,
  and the library crashes when it writes there (bionic linker/linker_phdr.cpp, _phdr_table_set_gnu_relro_prot;
  https://developer.android.com/guide/practices/page-sizes, "Check the RELRO security flag"). JNA 5.16.0's arm64
  libjnidispatch.so is one such library.

It reads the program headers itself, so it needs no readelf.

Usage: python3 compliance/scripts/verify_android_16kb_elf.py <directory>
Checks every .so file under the directory, and exits with 1 if one fails or none is found.
verify_android_16kb_and_size.sh runs it for a directory.
"""

import pathlib
import struct
import sys

PAGE = 0x4000
PT_LOAD, PT_GNU_RELRO = 1, 0x6474E552
PF_X, PF_W = 1, 2


def program_headers(data):
    """Returns (type, flags, address, memory size, alignment) for each program header of an ELF file."""
    if len(data) < 52 or data[:4] != b"\x7fELF" or data[4] not in (1, 2) or data[5] not in (1, 2):
        raise ValueError("not an ELF file")
    is64, order = data[4] == 2, "<" if data[5] == 1 else ">"
    if is64:
        if len(data) < 64:
            raise ValueError("not an ELF file")
        (table,) = struct.unpack_from(order + "Q", data, 0x20)
        entry_size, count = struct.unpack_from(order + "HH", data, 0x36)
        layout = order + "IIQQQQQQ"
    else:
        (table,) = struct.unpack_from(order + "I", data, 0x1C)
        entry_size, count = struct.unpack_from(order + "HH", data, 0x2A)
        layout = order + "IIIIIIII"
    if count and (entry_size < struct.calcsize(layout) or table + count * entry_size > len(data)):
        raise ValueError("its program header table is truncated or malformed")
    headers = []
    for index in range(count):
        fields = struct.unpack_from(layout, data, table + index * entry_size)
        if is64:
            p_type, flags, _offset, address, _paddr, _file_size, size, align = fields
        else:
            p_type, _offset, address, _paddr, _file_size, size, flags, align = fields
        headers.append((p_type, flags, address, size, align))
    return headers


def segment_kind(flags):
    return {PF_W: "writable", PF_X: "executable"}.get(flags & (PF_W | PF_X), "writable and executable")


def problems(headers):
    """Returns the reasons why a library with these program headers is not ready for 16 KB pages."""
    if not any(header[0] == PT_LOAD for header in headers):
        return ["it has no LOAD segment"]
    found = []
    for p_type, _flags, address, _size, align in headers:
        if p_type == PT_LOAD and (align == 0 or align % PAGE):
            found.append(f"the LOAD segment at {address:#x} is aligned to {align:#x}, "
                         f"not to a multiple of 16 KB (0x4000)")
    for p_type, _flags, start, size, _align in headers:
        if p_type != PT_GNU_RELRO or size == 0:
            continue
        end = start + size
        first_page, past_last_page = start - start % PAGE, -(-end // PAGE) * PAGE
        for load_type, flags, address, load_size, _load_align in headers:
            if load_type != PT_LOAD or not flags & (PF_W | PF_X):
                continue
            for low, high in ((address, min(address + load_size, start)), (max(address, end), address + load_size)):
                low, high = max(low, first_page), min(high, past_last_page)
                if low < high:
                    found.append(f"Android makes its RELRO region {start:#x}-{end:#x} read-only in whole 16 KB "
                                 f"pages, which takes in bytes {low:#x}-{high:#x} of the {segment_kind(flags)} "
                                 f"LOAD segment at {address:#x}")
    return found


def say(text, error=False):
    print(text, file=sys.stderr if error else sys.stdout, flush=True)


def main(argv):
    if len(argv) != 2 or not pathlib.Path(argv[1]).is_dir():
        say(f"Usage: {argv[0]} <directory of .so files>", error=True)
        return 2
    root = pathlib.Path(argv[1])
    say(f"Checking 16 KB (0x4000) ELF alignment and RELRO of every .so file under {root}...")
    libraries = sorted(path for path in root.rglob("*.so") if path.is_file())
    if not libraries:
        say(f"FAILED: no .so files found under {root}", error=True)
        return 1
    failed = 0
    for path in libraries:
        try:
            found = problems(program_headers(path.read_bytes()))
        except ValueError as error:
            found = [str(error)]
        for problem in found:
            say(f"FAILED: {path}: {problem}", error=True)
        if found:
            failed += 1
        else:
            say(f"OK: {path}")
    summary = f"{len(libraries) - failed} of {len(libraries)} libraries pass the 16 KB check."
    if failed:
        say(f"FAILED: {summary}", error=True)
        return 1
    say(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

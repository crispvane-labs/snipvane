"""Tests for compliance/scripts/verify_android_16kb_and_size.sh on folders of .so files.

Each test writes small ELF files that hold only an ELF header and program headers, which is all the check reads.
Where a test names a JNA library, its LOAD and RELRO program headers copy that library's addresses, sizes, flags
and alignments. JNA 5.16.0's arm64 libjnidispatch.so is aligned to 16 KB, yet its RELRO region ends inside the
16 KB page that holds its writable data, so it crashes on devices with 16 KB memory pages (JNA issue 1647, fixed
in 5.17.0).

Run: python3 compliance/tests/test_verify_android_16kb.py
"""

import pathlib
import struct
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "scripts" / "verify_android_16kb_and_size.sh"

LOAD, RELRO = 1, 0x6474E552
R, W, X = 4, 2, 1
AARCH64, X86_64, ARM, X86 = 183, 62, 40, 3


def elf(segments, bits=64, machine=AARCH64):
    """Returns an ELF shared object that holds only a header and these program headers.

    Each segment is (type, flags, address, memory size, alignment); its file offset equals its address.
    """
    if bits == 64:
        head = b"\x7fELF" + bytes([2, 1, 1]) + bytes(9) + struct.pack(
            "<HHIQQQIHHHHHH", 3, machine, 1, 0, 64, 0, 0, 64, 56, len(segments), 64, 0, 0)
        table = b"".join(struct.pack("<IIQQQQQQ", t, f, a, a, a, m, m, al) for t, f, a, m, al in segments)
    else:
        head = b"\x7fELF" + bytes([1, 1, 1]) + bytes(9) + struct.pack(
            "<HHIIIIIHHHHHH", 3, machine, 1, 0, 52, 0, 0, 52, 32, len(segments), 40, 0, 0)
        table = b"".join(struct.pack("<IIIIIIII", t, a, a, a, m, m, f, al) for t, f, a, m, al in segments)
    return head + table


JNA_5_16_0_ARM64 = elf([(LOAD, R | X, 0x0, 0x25338, 0x4000), (LOAD, R | W, 0x29B98, 0xEE8, 0x4000),
                        (RELRO, R, 0x29B98, 0x468, 0x1)])
JNA_5_19_1_ARM64 = elf([(LOAD, R | X, 0x0, 0x25338, 0x4000), (LOAD, R | W, 0x2BB98, 0xEE8, 0x4000),
                        (RELRO, R, 0x2BB98, 0x468, 0x1)])
JNA_5_19_1_X86_64 = elf([(LOAD, R | X, 0x0, 0x1943C, 0x4000), (LOAD, R | W, 0x1FB00, 0xF48, 0x4000),
                         (RELRO, R | W, 0x1FB00, 0x500, 0x40)], machine=X86_64)
JNA_5_19_1_ARMEABI_V7A = elf([(LOAD, R | X, 0x0, 0x1A568, 0x4000), (LOAD, R | W, 0x1FD98, 0x768, 0x4000),
                              (RELRO, R | W, 0x1FD98, 0x268, 0x4)], bits=32, machine=ARM)


class Verify16KbTest(unittest.TestCase):
    def check(self, files):
        """Writes files ({path in the folder: bytes}) into a new folder and runs the script on that folder.

        Returns the exit code and the script's output, with paths shown relative to the folder.
        """
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp, "jniLibs")
            root.mkdir()
            for rel, data in files.items():
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_bytes(data)
            run = subprocess.run(["bash", str(SCRIPT), str(root)], capture_output=True, text=True, timeout=120)
        return run.returncode, (run.stdout + run.stderr).replace(f"{root}/", "").replace(str(root), "jniLibs")

    def test_passes_jna_5_19_1(self):
        code, out = self.check({"arm64-v8a/libjnidispatch.so": JNA_5_19_1_ARM64,
                                "x86_64/libjnidispatch.so": JNA_5_19_1_X86_64})
        self.assertEqual(code, 0, out)
        self.assertIn("OK: arm64-v8a/libjnidispatch.so", out)
        self.assertIn("OK: x86_64/libjnidispatch.so", out)

    def test_passes_32_bit_library(self):
        code, out = self.check({"armeabi-v7a/libjnidispatch.so": JNA_5_19_1_ARMEABI_V7A})
        self.assertEqual(code, 0, out)
        self.assertIn("OK: armeabi-v7a/libjnidispatch.so", out)

    def test_passes_64_kb_alignment(self):
        lib = elf([(LOAD, R | X, 0x0, 0x25338, 0x10000), (LOAD, R | W, 0x3BB98, 0xEE8, 0x10000),
                   (RELRO, R, 0x3BB98, 0x468, 0x1)])
        code, out = self.check({"arm64-v8a/libfoo.so": lib})
        self.assertEqual(code, 0, out)
        self.assertIn("OK: arm64-v8a/libfoo.so", out)

    def test_fails_4_kb_alignment(self):
        lib = elf([(LOAD, R | X, 0x0, 0x25338, 0x1000), (LOAD, R | W, 0x26B98, 0xEE8, 0x1000),
                   (RELRO, R, 0x26B98, 0x468, 0x1)])
        code, out = self.check({"arm64-v8a/libfoo.so": lib})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libfoo.so: the LOAD segment at 0x0 is aligned to 0x1000", out)

    def test_fails_one_segment_not_aligned_to_16_kb(self):
        lib = elf([(LOAD, R | X, 0x0, 0x25338, 0x4000), (LOAD, R | W, 0x2BB98, 0xEE8, 0x1000),
                   (RELRO, R, 0x2BB98, 0x468, 0x1)])
        code, out = self.check({"arm64-v8a/libfoo.so": lib})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libfoo.so: the LOAD segment at 0x2bb98 is aligned to 0x1000", out)

    def test_fails_unaligned_segment_at_offset_0x400000(self):
        # readelf prints this segment's file offset as 0x400000, which contains the text 0x4000.
        lib = elf([(LOAD, R | X, 0x0, 0x3FF000, 0x1000), (LOAD, R | W, 0x400000, 0x1000, 0x1000)])
        code, out = self.check({"arm64-v8a/libbig.so": lib})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libbig.so: the LOAD segment at 0x400000 is aligned to 0x1000", out)

    def test_fails_jna_5_16_0_arm64(self):
        code, out = self.check({"arm64-v8a/libjnidispatch.so": JNA_5_16_0_ARM64})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libjnidispatch.so: Android makes its RELRO region 0x29b98-0x2a000 "
                      "read-only in whole 16 KB pages, which takes in bytes 0x2a000-0x2aa80 of the writable LOAD "
                      "segment at 0x29b98", out)

    def test_fails_code_in_first_page_of_relro_region(self):
        lib = elf([(LOAD, R | X, 0x0, 0x5000, 0x4000), (LOAD, R | W, 0x5100, 0x2F00, 0x4000),
                   (RELRO, R, 0x5100, 0x2F00, 0x1)])
        code, out = self.check({"arm64-v8a/libfoo.so": lib})
        self.assertEqual(code, 1, out)
        self.assertIn("which takes in bytes 0x4000-0x5000 of the executable LOAD segment at 0x0", out)

    def test_fails_without_libraries(self):
        code, out = self.check({"README.txt": b"no libraries here\n"})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: no .so files found under", out)

    def test_reports_every_failing_library(self):
        old = elf([(LOAD, R | X, 0x0, 0x1D000, 0x1000), (LOAD, R | W, 0x1E000, 0x800, 0x1000)],
                  bits=32, machine=X86)
        code, out = self.check({"arm64-v8a/libjnidispatch.so": JNA_5_16_0_ARM64,
                                "x86/libold.so": old,
                                "x86_64/libjnidispatch.so": JNA_5_19_1_X86_64})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libjnidispatch.so: ", out)
        self.assertIn("FAILED: x86/libold.so: ", out)
        self.assertIn("OK: x86_64/libjnidispatch.so", out)
        self.assertIn("1 of 3 libraries pass", out)

    def test_fails_file_that_is_not_elf(self):
        code, out = self.check({"arm64-v8a/libfoo.so": b"not a library\n"})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libfoo.so: not an ELF file", out)

    def test_fails_truncated_program_header_table_and_checks_the_rest(self):
        # The file ends after the first of its 3 program headers.
        code, out = self.check({"arm64-v8a/libfoo.so": JNA_5_19_1_ARM64[:64 + 56],
                                "x86_64/libjnidispatch.so": JNA_5_19_1_X86_64})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libfoo.so: its program header table is truncated or malformed", out)
        self.assertIn("OK: x86_64/libjnidispatch.so", out)

    def test_fails_library_without_load_segment(self):
        code, out = self.check({"arm64-v8a/libfoo.so": elf([])})
        self.assertEqual(code, 1, out)
        self.assertIn("FAILED: arm64-v8a/libfoo.so: it has no LOAD segment", out)


if __name__ == "__main__":
    unittest.main()

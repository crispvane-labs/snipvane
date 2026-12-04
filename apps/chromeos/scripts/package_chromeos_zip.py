#!/usr/bin/env python3
"""Packages a CWS-compliant ChromeOS MV3 IME ZIP and optional unpacked bundle."""

from __future__ import annotations

import argparse
import html
import json
import pathlib
import re
import shutil
import struct
import zipfile

EXT_ROOT = pathlib.Path(__file__).resolve().parents[1]
DEFAULT_OUT = EXT_ROOT / "dist" / "text-expander-chromeos-mv3.zip"

CWS_MAX_ZIP_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB Chrome Web Store ceiling
PNG_SIG = b"\x89PNG\r\n\x1a\n"
FORBIDDEN_PNG_CHUNKS = {b"tEXt", b"iTXt", b"zTXt", b"eXIf"}

STRAY_PII_PATTERNS = [
    ("Local macOS user path", re.compile(r"/Users/[A-Za-z0-9._-]+/")),
    ("Local Linux home path", re.compile(r"/home/[A-Za-z0-9._-]+/")),
    ("Local Windows user path", re.compile(r"[A-Za-z]:\\Users\\[A-Za-z0-9._-]+\\")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    (
        "Chrome Web Store Dev Console URL",
        re.compile(r"chrome\.google\.com/webstore/" + r"devconsole/"),
    ),
    ("OAuth client secret", re.compile(r"GOCSPX-[0-9A-Za-z_-]{16,}")),
    ("Google API key", re.compile(r"AIza[0-9A-Za-z_-]{30,}")),
]
RAW_EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")


def validate_png(path: pathlib.Path, expected_dim: int) -> None:
    data = path.read_bytes()
    if not data.startswith(PNG_SIG):
        raise SystemExit(f"Invalid PNG signature in {path}")
    pos = len(PNG_SIG)
    saw_ihdr = False
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        ctype = data[pos + 4 : pos + 8]
        payload = data[pos + 8 : pos + 8 + length]
        if ctype in FORBIDDEN_PNG_CHUNKS:
            raise SystemExit(f"Metadata chunk {ctype!r} forbidden in release PNG {path}")
        if ctype == b"IHDR":
            w, h = struct.unpack(">II", payload[:8])
            if w != expected_dim or h != expected_dim:
                raise SystemExit(f"Expected {expected_dim}x{expected_dim} icon in {path}, got {w}x{h}")
            saw_ihdr = True
        pos += 12 + length
        if ctype == b"IEND":
            break
    if not saw_ihdr:
        raise SystemExit(f"Missing IHDR chunk in {path}")


def collect_runtime_files() -> list[pathlib.Path]:
    include = [
        EXT_ROOT / "manifest.json",
        EXT_ROOT / "popup.html",
        EXT_ROOT / "popup.css",
        EXT_ROOT / "options.html",
        EXT_ROOT / "options.css",
        EXT_ROOT / "icons" / "icon-16.png",
        EXT_ROOT / "icons" / "icon-48.png",
        EXT_ROOT / "icons" / "icon-128.png",
        EXT_ROOT / "docs" / "PRIVACY.md",
        EXT_ROOT / "docs" / "TRADEMARK_AND_IP_NOTICE.md",
    ]
    include.extend(sorted((EXT_ROOT / "src").glob("*.js")))
    missing = [p for p in include if not p.is_file()]
    if missing:
        raise SystemExit(f"Missing required ChromeOS extension files: {missing}")
    return include


def apply_release_attribution(
    rel_posix: str,
    raw_bytes: bytes,
    publisher_name: str | None,
    publisher_email: str | None,
) -> bytes:
    if not publisher_name or not publisher_email:
        return raw_bytes

    safe_name_html = html.escape(publisher_name)
    safe_email_html = html.escape(publisher_email)
    html_header_comment = f"<!-- Developer: {publisher_name} <{publisher_email}> -->"
    footer_link = (
        f'Developer: {safe_name_html} · <a href="mailto:{safe_email_html}">{safe_email_html}</a>'
    )

    if rel_posix == "popup.html":
        text = raw_bytes.decode("utf-8")
        text = re.sub(
            r"(<!doctype html>\r?\n)",
            rf"\1{html_header_comment}\n",
            text,
            count=1,
            flags=re.IGNORECASE,
        )
        return re.sub(
            r'<p id="publisher-footer"[^>]*>.*?</p>',
            f'<p id="publisher-footer" class="footer-note">{footer_link}</p>',
            text,
            flags=re.DOTALL,
        ).encode("utf-8")

    if rel_posix == "options.html":
        text = raw_bytes.decode("utf-8")
        text = re.sub(
            r"(<!doctype html>\r?\n)",
            rf"\1{html_header_comment}\n",
            text,
            count=1,
            flags=re.IGNORECASE,
        )
        return re.sub(
            r'<footer id="publisher-footer"[^>]*>.*?</footer>',
            f'<footer id="publisher-footer" class="opt-footer">{footer_link}</footer>',
            text,
            flags=re.DOTALL,
        ).encode("utf-8")

    if (rel_posix.startswith("src/") and rel_posix.endswith(".js")) or rel_posix.endswith(".css"):
        text = raw_bytes.decode("utf-8")
        return f"/* Developer: {publisher_name} <{publisher_email}> */\n{text}".encode("utf-8")

    if rel_posix == "docs/PRIVACY.md":
        text = raw_bytes.decode("utf-8")
        text = text.replace(
            "**Publisher:** *[Injected from store release packaging parameters]*",
            f"**Publisher:** {publisher_name}",
        )
        text = text.replace(
            "**Privacy Contact:** *[Injected from store release packaging parameters]*",
            f"**Privacy Contact:** {publisher_email}",
        )
        return text.encode("utf-8")

    if rel_posix == "docs/TRADEMARK_AND_IP_NOTICE.md":
        text = raw_bytes.decode("utf-8").rstrip("\n")
        return (
            f"{text}\n\n**Publisher & Support Contact:** {publisher_name} ({publisher_email})\n"
        ).encode("utf-8")

    return raw_bytes


def verify_packaged_text(rel_posix: str, data: bytes, allowed_email: str | None) -> None:
    text = data.decode("utf-8")
    if rel_posix.endswith(".html") and "<script" in text and ("https://" in text or "http://" in text):
        raise SystemExit(f"FAILED: remote protocol literal forbidden in HTML with script tag: {rel_posix}")
    for label, regex in STRAY_PII_PATTERNS:
        if regex.search(text):
            raise SystemExit(f"FAILED: {label} found in packaged file {rel_posix}")
    for match in RAW_EMAIL_RE.finditer(text):
        found = match.group(0)
        if not allowed_email or found != allowed_email:
            raise SystemExit(
                f"FAILED: unauthorized email `{found}` found in packaged file {rel_posix}"
            )


def write_unpacked_tree(
    unpacked_dir: pathlib.Path,
    packaged_entries: list[tuple[str, bytes]],
) -> None:
    resolved = unpacked_dir.resolve()
    ext_resolved = EXT_ROOT.resolve()
    if resolved == ext_resolved or resolved in ext_resolved.parents:
        raise SystemExit(f"Refusing unsafe unpacked directory path: {unpacked_dir}")
    if resolved.exists():
        shutil.rmtree(resolved)
    resolved.mkdir(parents=True, exist_ok=True)
    for rel_posix, data in packaged_entries:
        target = resolved / rel_posix
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)


def main() -> int:
    parser = argparse.ArgumentParser(description="Package Text Expander ChromeOS MV3 IME bundle.")
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    parser.add_argument("--unpacked-dir", type=pathlib.Path, default=None)
    parser.add_argument("--wasm-binary", type=pathlib.Path, default=None)
    parser.add_argument("--publisher-name", default=None)
    parser.add_argument("--publisher-email", default=None)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    if bool(args.publisher_name) != bool(args.publisher_email):
        raise SystemExit(
            "FAILED: pass both --publisher-name and --publisher-email together, or omit both"
        )

    manifest_path = EXT_ROOT / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("manifest_version") != 3:
        raise SystemExit("FAILED: manifest_version must be 3")
    if "author" in manifest:
        raise SystemExit("FAILED: omit deprecated author key from manifest.json")
    desc = manifest.get("description", "")
    if not isinstance(desc, str) or len(desc) > 132:
        raise SystemExit(f"FAILED: description exceeds 132 chars ({len(desc)})")
    if "input" not in manifest.get("permissions", []):
        raise SystemExit("FAILED: ChromeOS IME manifest must declare `input` permission")
    if not manifest.get("input_components"):
        raise SystemExit("FAILED: ChromeOS IME manifest must declare `input_components`")
    csp = manifest.get("content_security_policy", {}).get("extension_pages", "")
    if "'wasm-unsafe-eval'" not in csp:
        raise SystemExit("FAILED: extension_pages CSP must include `'wasm-unsafe-eval'`")

    validate_png(EXT_ROOT / "icons" / "icon-16.png", 16)
    validate_png(EXT_ROOT / "icons" / "icon-48.png", 48)
    validate_png(EXT_ROOT / "icons" / "icon-128.png", 128)

    files = collect_runtime_files()
    total_raw_bytes = 0
    packaged_entries: list[tuple[str, bytes]] = []

    for path in files:
        rel_posix = path.relative_to(EXT_ROOT).as_posix()
        data = apply_release_attribution(
            rel_posix,
            path.read_bytes(),
            args.publisher_name,
            args.publisher_email,
        )
        if path.suffix.lower() in {".json", ".html", ".css", ".js", ".md"}:
            verify_packaged_text(rel_posix, data, args.publisher_email)
        total_raw_bytes += len(data)
        packaged_entries.append((rel_posix, data))

    if args.wasm_binary is not None:
        if not args.wasm_binary.is_file():
            raise SystemExit(f"FAILED: Wasm binary not found: {args.wasm_binary}")
        wasm_bytes = args.wasm_binary.read_bytes()
        packaged_entries.append(("wasm/text_expander_wasm.wasm", wasm_bytes))
        total_raw_bytes += len(wasm_bytes)

    if args.publisher_name and args.publisher_email:
        license_text = (
            "Dual-licensed under MIT OR Apache-2.0.\n"
            f"Copyright (c) 2026 {args.publisher_name} <{args.publisher_email}>\n"
        ).encode("utf-8")
        verify_packaged_text("LICENSE", license_text, args.publisher_email)
        packaged_entries.append(("LICENSE", license_text))
        total_raw_bytes += len(license_text)

    if total_raw_bytes > CWS_MAX_ZIP_BYTES:
        raise SystemExit("FAILED: ChromeOS package exceeds 2 GiB CWS ceiling")

    if args.dry_run:
        print(
            f"Dry-run PASSED: {len(packaged_entries)} ChromeOS runtime files verified ({total_raw_bytes} raw bytes)."
        )
        return 0

    args.out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.out, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for rel_posix, data in packaged_entries:
            zf.writestr(rel_posix, data)

    if args.unpacked_dir is not None:
        write_unpacked_tree(args.unpacked_dir, packaged_entries)

    zip_bytes = args.out.stat().st_size
    if zip_bytes > CWS_MAX_ZIP_BYTES:
        raise SystemExit("FAILED: generated zip exceeds 2 GiB CWS ceiling")

    print(f"Created {args.out.name} ({zip_bytes} bytes, {len(packaged_entries)} files)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

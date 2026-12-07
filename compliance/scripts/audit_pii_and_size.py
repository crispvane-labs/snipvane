#!/usr/bin/env python3
"""Zero-PII, OAuth scope, MV3, PNG metadata, ZIP archive, Android 16 KB page-size, and GitHub file-size audit."""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import struct
import sys
import zipfile

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
MAX_FILE_BYTES = 50 * 1024 * 1024  # GitHub 50 MiB warning threshold

PNG_SIG = b"\x89PNG\r\n\x1a\n"
FORBIDDEN_PNG_CHUNKS = {b"tEXt", b"iTXt", b"zTXt", b"eXIf"}

BASE_SKIP_DIRS = {
    ".git",
    "target",
    "node_modules",
    "bindings",
    "build",
    ".build",
    ".swiftpm",
    ".gradle",
    "pkg",
    "oh_modules",
    ".hvigor",
}

TEXT_EXTENSIONS = {
    ".rs",
    ".toml",
    ".md",
    ".yml",
    ".yaml",
    ".html",
    ".css",
    ".js",
    ".mjs",
    ".ts",
    ".ets",
    ".json",
    ".json5",
    ".h",
    ".hpp",
    ".c",
    ".cpp",
    ".kt",
    ".kts",
    ".swift",
    ".sh",
    ".py",
    ".xml",
    ".pro",
    ".properties",
    ".webmanifest",
    ".svg",
    ".service",
    ".rules",
    ".txt",
}

EXTENSIONLESS_TEXT_NAMES = {
    "LICENSE",
    "LICENSE-MIT",
    "LICENSE-APACHE",
    ".gitignore",
}

# Build forbidden scope patterns dynamically so this script does not trigger itself.
FORBIDDEN_DRIVE_SCOPES = [
    "https://www.googleapis.com/auth/" + 'drive"',
    "https://www.googleapis.com/auth/" + "drive'",
    "https://www.googleapis.com/auth/" + "drive.readonly",
    "https://www.googleapis.com/auth/" + "drive.metadata",
]

PII_AND_SECRET_PATTERNS = [
    ("Local macOS user path", re.compile(r"/Users/[A-Za-z0-9._-]+/")),
    ("Local Linux home path", re.compile(r"/home/[A-Za-z0-9._-]+/")),
    ("Local Windows user path", re.compile(r"[A-Za-z]:\\Users\\[A-Za-z0-9._-]+\\")),
    ("Private key block", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("Google API key literal", re.compile(r"AIza[0-9A-Za-z_-]{30,}")),
    ("Google OAuth client secret", re.compile(r"GOCSPX-[0-9A-Za-z_-]{16,}")),
    ("GitHub token literal", re.compile(r"(?:gh[pousr]_[A-Za-z0-9_]{30,}|github_pat_[A-Za-z0-9_]{20,})")),
    ("AWS access key literal", re.compile(r"AKIA[0-9A-Z]{16}")),
    (
        "Chrome Web Store Dev Console private URL",
        re.compile(r"chrome\.google\.com/webstore/" + r"devconsole/[0-9a-f-]{8,}"),
    ),
    ("Blogger numeric dashboard URL", re.compile(r"blogger\.com/blog/posts/[0-9]{10,}")),
    (
        "YouTube Studio channel dashboard URL",
        re.compile(r"studio\.youtube\.com/channel/UC[0-9A-Za-z_-]{16,}"),
    ),
    ("Raw email address", re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")),
    (
        "International phone number literal",
        re.compile(r"\+[1-9]\d{0,2}[\s-]\d{1,4}[\s-]\d{3,4}[\s-]\d{3,4}"),
    ),
]

RUST_PAGE_SIZE_PATTERN = re.compile(r"\b4096\b")
REMOTE_SCRIPT_TAG_PATTERN = re.compile(r"<script[^>]+src=['\"]https?://", re.IGNORECASE)


def should_skip(path: pathlib.Path, skip_dirs: set[str]) -> bool:
    return any(part in skip_dirs for part in path.parts)


def is_text_candidate(name: str, suffix: str) -> bool:
    return suffix.lower() in TEXT_EXTENSIONS or name in EXTENSIONLESS_TEXT_NAMES


def audit_png_bytes(label: str, data: bytes, findings: list[str]) -> None:
    if not data.startswith(PNG_SIG):
        findings.append(f"[Invalid PNG signature] {label}")
        return
    pos = len(PNG_SIG)
    while pos + 8 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        ctype = data[pos + 4 : pos + 8]
        if ctype in FORBIDDEN_PNG_CHUNKS:
            findings.append(f"[Forbidden PNG metadata chunk {ctype.decode('ascii', errors='replace')}] {label}")
        pos += 12 + length
        if ctype == b"IEND":
            break


def audit_chrome_manifest(rel_label: str, text: str, findings: list[str]) -> None:
    try:
        manifest = json.loads(text)
    except json.JSONDecodeError as exc:
        findings.append(f"[Invalid JSON in Chrome manifest] {rel_label}: {exc}")
        return
    if manifest.get("manifest_version") != 3:
        findings.append(f"[Chrome manifest must use MV3 (manifest_version == 3)] {rel_label}")
    if "author" in manifest:
        findings.append(f"[Deprecated author key forbidden in Chrome manifest] {rel_label}")
    desc = manifest.get("description", "")
    if isinstance(desc, str) and len(desc) > 132:
        findings.append(f"[Chrome manifest description exceeds 132 chars ({len(desc)})] {rel_label}")


def scan_text_lines(rel_label: str, suffix: str, text: str, findings: list[str]) -> None:
    for lineno, line in enumerate(text.splitlines(), start=1):
        for label, regex in PII_AND_SECRET_PATTERNS:
            if regex.search(line):
                findings.append(f"[{label}] {rel_label}:{lineno}")

        for scope in FORBIDDEN_DRIVE_SCOPES:
            if scope in line:
                findings.append(f"[Restricted Drive scope `{scope}`] {rel_label}:{lineno}")

        if suffix == ".rs" and RUST_PAGE_SIZE_PATTERN.search(line):
            findings.append(f"[Hardcoded 4096 constant in Rust] {rel_label}:{lineno}")


def audit_zip_archive(path: pathlib.Path, rel: pathlib.Path, findings: list[str]) -> None:
    try:
        with zipfile.ZipFile(path, "r") as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                member_path = pathlib.PurePosixPath(info.filename)
                member_label = f"{rel}!/{info.filename}"
                raw = zf.read(info)
                if member_path.suffix.lower() == ".png":
                    audit_png_bytes(member_label, raw, findings)
                    continue
                if not is_text_candidate(member_path.name, member_path.suffix):
                    continue
                try:
                    text = raw.decode("utf-8")
                except UnicodeDecodeError:
                    continue
                if member_path.name == "manifest.json":
                    audit_chrome_manifest(member_label, text, findings)
                if member_path.suffix.lower() == ".html" and REMOTE_SCRIPT_TAG_PATTERN.search(text):
                    findings.append(f"[Remote script tag forbidden in MV3 archive] {member_label}")
                scan_text_lines(member_label, member_path.suffix.lower(), text, findings)
    except zipfile.BadZipFile as exc:
        findings.append(f"[Invalid ZIP archive] {rel}: {exc}")


def audit_repository(skip_dist: bool = False) -> list[str]:
    findings: list[str] = []
    self_path = pathlib.Path(__file__).resolve()
    skip_dirs = set(BASE_SKIP_DIRS)
    if skip_dist:
        skip_dirs.add("dist")

    for path in sorted(REPO_ROOT.rglob("*")):
        if not path.is_file() or should_skip(path, skip_dirs):
            continue

        rel = path.relative_to(REPO_ROOT)
        size = path.stat().st_size
        if size > MAX_FILE_BYTES:
            findings.append(f"[SIZE] {rel}: {size} bytes exceeds 50 MiB limit")

        if path.resolve() == self_path:
            continue

        suffix = path.suffix.lower()
        if suffix == ".png":
            audit_png_bytes(rel.as_posix(), path.read_bytes(), findings)
            continue

        if suffix == ".zip":
            audit_zip_archive(path, rel, findings)
            continue

        if not is_text_candidate(path.name, suffix):
            continue

        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue

        if path.name == "manifest.json":
            audit_chrome_manifest(rel.as_posix(), text, findings)

        if suffix == ".html" and (
            "apps/chromeos" in rel.as_posix() or "apps/browser-extension" in rel.as_posix()
        ):
            if REMOTE_SCRIPT_TAG_PATTERN.search(text):
                findings.append(f"[Remote script tag forbidden in MV3 extension] {rel}")

        scan_text_lines(rel.as_posix(), suffix, text, findings)

    return findings


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run zero-PII, OAuth scope, MV3, PNG metadata, ZIP archive, and file-size audit."
    )
    parser.add_argument(
        "--skip-dist",
        action="store_true",
        help="Skip dist/ directories (only use when intentionally auditing attributed store bundles separately).",
    )
    args = parser.parse_args()

    findings = audit_repository(skip_dist=args.skip_dist)
    if findings:
        print("Compliance audit FAILED with findings:", file=sys.stderr)
        for item in findings:
            print(f"  - {item}", file=sys.stderr)
        return 1

    print(
        "Compliance audit PASSED: 0 PII/secret/scope/MV3/PNG-metadata/ZIP/4096-page-size/size findings."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

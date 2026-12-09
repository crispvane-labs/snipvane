#!/usr/bin/env python3
"""Static compliance, XML, Gradle, 16 KB page-size config, and Kotlin structural verifier for apps/android."""

from __future__ import annotations

import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ANDROID_ROOT = pathlib.Path(__file__).resolve().parents[1]
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"

ALLOWED_PERMISSIONS = {
    "android.permission.INTERNET",
    "android.permission.ACCESS_NETWORK_STATE",
}

FORBIDDEN_PERMISSIONS = {
    "android.permission.BIND_ACCESSIBILITY_SERVICE",
    "android.permission.QUERY_ALL_PACKAGES",
    "android.permission.READ_EXTERNAL_STORAGE",
    "android.permission.WRITE_EXTERNAL_STORAGE",
    "android.permission.MANAGE_EXTERNAL_STORAGE",
}


def check_xml_and_manifest(errors: list[str]) -> None:
    xml_files = sorted(ANDROID_ROOT.rglob("*.xml"))
    if not xml_files:
        errors.append("No XML files found under apps/android")
        return

    for xf in xml_files:
        if "build" in xf.parts or ".gradle" in xf.parts:
            continue
        try:
            ET.parse(xf)
        except ET.ParseError as exc:
            errors.append(f"XML parse error in {xf.relative_to(ANDROID_ROOT)}: {exc}")

    manifest_path = ANDROID_ROOT / "app" / "src" / "main" / "AndroidManifest.xml"
    if not manifest_path.is_file():
        errors.append("Missing AndroidManifest.xml")
        return

    root = ET.parse(manifest_path).getroot()
    declared_perms = {
        el.attrib.get(f"{ANDROID_NS}name", "") for el in root.findall("uses-permission")
    }
    disallowed = declared_perms - ALLOWED_PERMISSIONS
    if disallowed:
        errors.append(f"Disallowed Android permissions declared: {sorted(disallowed)}")
    for bad in FORBIDDEN_PERMISSIONS:
        if bad in manifest_path.read_text(encoding="utf-8"):
            errors.append(f"Forbidden permission reference in manifest: {bad}")

    app_el = root.find("application")
    if app_el is None:
        errors.append("Missing <application> element in AndroidManifest.xml")
        return

    if app_el.attrib.get(f"{ANDROID_NS}allowBackup") != "false":
        errors.append("AndroidManifest.xml must explicitly set android:allowBackup=\"false\"")

    if app_el.attrib.get(f"{ANDROID_NS}usesCleartextTraffic") != "false":
        errors.append("AndroidManifest.xml must explicitly set android:usesCleartextTraffic=\"false\"")

    services = app_el.findall("service")
    ime_found = any(
        svc.attrib.get(f"{ANDROID_NS}permission") == "android.permission.BIND_INPUT_METHOD"
        for svc in services
    )
    if not ime_found:
        errors.append("Missing InputMethodService with android.permission.BIND_INPUT_METHOD")

    acc_found = any(
        svc.attrib.get(f"{ANDROID_NS}permission") == "android.permission.BIND_ACCESSIBILITY_SERVICE"
        for svc in services
    )
    if acc_found:
        errors.append("Play-safe IME build must not declare BIND_ACCESSIBILITY_SERVICE")


def check_gradle_and_build_scripts(errors: list[str]) -> None:
    app_gradle = ANDROID_ROOT / "app" / "build.gradle.kts"
    gradle_props = ANDROID_ROOT / "gradle.properties"
    build_sh = ANDROID_ROOT / "scripts" / "build_rust_android_16kb.sh"

    for required in (app_gradle, gradle_props, build_sh):
        if not required.is_file():
            errors.append(f"Missing required build config: {required.relative_to(ANDROID_ROOT)}")
            return

    gradle_txt = app_gradle.read_text(encoding="utf-8")
    required_snippets = [
        "compileSdk = 37",
        "targetSdk = 36",
        "minSdk = 26",
        '"arm64-v8a"',
        '"x86_64"',
        "useLegacyPackaging = false",
        "isMinifyEnabled = true",
        "isShrinkResources = true",
        "enableSplit = true",
    ]
    for needle in required_snippets:
        if needle not in gradle_txt:
            errors.append(f"app/build.gradle.kts missing Play compliance requirement: {needle}")

    props_txt = gradle_props.read_text(encoding="utf-8")
    if "android.enableR8.fullMode=true" not in props_txt:
        errors.append("gradle.properties missing android.enableR8.fullMode=true")

    sh_txt = build_sh.read_text(encoding="utf-8")
    for needle in ("max-page-size=16384", "aarch64-linux-android", "x86_64-linux-android"):
        if needle not in sh_txt:
            errors.append(f"build_rust_android_16kb.sh missing requirement: {needle}")


def strip_kotlin_comments_and_strings(src: str) -> str:
    out: list[str] = []
    i = 0
    n = len(src)
    in_str = False
    in_char = False
    in_line_comment = False
    in_block_comment = False

    while i < n:
        ch = src[i]
        nxt = src[i + 1] if i + 1 < n else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            i += 1
        elif in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
            else:
                i += 1
        elif in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
            elif ch == '"':
                in_str = False
                i += 1
            else:
                i += 1
        elif in_char:
            if ch == "\\" and i + 1 < n:
                i += 2
            elif ch == "'":
                in_char = False
                i += 1
            else:
                i += 1
        else:
            if ch == "/" and nxt == "/":
                in_line_comment = True
                i += 2
            elif ch == "/" and nxt == "*":
                in_block_comment = True
                i += 2
            elif ch == '"':
                in_str = True
                i += 1
            elif ch == "'":
                in_char = True
                i += 1
            else:
                out.append(ch)
                i += 1
    return "".join(out)


def check_kotlin_sources(errors: list[str]) -> None:
    kt_files = sorted(ANDROID_ROOT.rglob("*.kt"))
    if len(kt_files) < 10:
        errors.append(f"Expected >= 10 Kotlin source/test files, found {len(kt_files)}")
        return

    pairs = {"(": ")", "{": "}", "[": "]"}
    closing = {v: k for k, v in pairs.items()}
    saw_password_guard = False
    saw_clipboard_sensitive = False
    saw_drive_scope = False

    for kf in kt_files:
        text = kf.read_text(encoding="utf-8")
        if "TYPE_TEXT_VARIATION_PASSWORD" in text and "IME_FLAG_NO_PERSONALIZED_LEARNING" in text:
            saw_password_guard = True
        if "EXTRA_IS_SENSITIVE" in text:
            saw_clipboard_sensitive = True
        if "https://www.googleapis.com/auth/drive.appdata" in text:
            saw_drive_scope = True

        cleaned = strip_kotlin_comments_and_strings(text)
        stack: list[str] = []
        for ch in cleaned:
            if ch in pairs:
                stack.append(ch)
            elif ch in closing:
                if not stack or stack[-1] != closing[ch]:
                    errors.append(f"Unbalanced delimiter '{ch}' in {kf.relative_to(ANDROID_ROOT)}")
                    break
                stack.pop()
        if stack:
            errors.append(f"Unclosed delimiter(s) {stack} in {kf.relative_to(ANDROID_ROOT)}")

    if not saw_password_guard:
        errors.append("Missing Android password/incognito IME guard in Kotlin sources")
    if not saw_clipboard_sensitive:
        errors.append("Missing Android 13+ EXTRA_IS_SENSITIVE clipboard guard")
    if not saw_drive_scope:
        errors.append("Missing drive.appdata OAuth scope constant in Kotlin auth coordinator")


def main() -> int:
    errors: list[str] = []
    check_xml_and_manifest(errors)
    check_gradle_and_build_scripts(errors)
    check_kotlin_sources(errors)

    if errors:
        print("Android verification FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("Android project static & Google Play compliance verification PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

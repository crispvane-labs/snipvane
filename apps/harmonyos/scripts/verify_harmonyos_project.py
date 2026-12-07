#!/usr/bin/env python3
"""Static StageModel JSON5, zero-AOSP/GMS, C++ NAPI, and ArkTS verification for HarmonyOS NEXT."""

from __future__ import annotations

import json
import pathlib
import sys

SCRIPT_PATH = pathlib.Path(__file__).resolve()
HARMONY_APP_ROOT = SCRIPT_PATH.parents[1]
REPO_ROOT = SCRIPT_PATH.parents[3]
DRIVER_ROOT = REPO_ROOT / "drivers" / "harmonyos-ime"


def strip_ets_comments_and_strings(src: str) -> str:
    out: list[str] = []
    i = 0
    n = len(src)
    quote: str | None = None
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
        elif quote is not None:
            if ch == "\\" and i + 1 < n:
                i += 2
            elif ch == quote:
                quote = None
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
            elif ch in ("'", '"', "`"):
                quote = ch
                i += 1
            else:
                out.append(ch)
                i += 1
    return "".join(out)


def check_json5_and_manifest(errors: list[str]) -> None:
    json5_files = [
        HARMONY_APP_ROOT / "AppScope" / "app.json5",
        HARMONY_APP_ROOT / "build-profile.json5",
        HARMONY_APP_ROOT / "oh-package.json5",
        HARMONY_APP_ROOT / "entry" / "src" / "main" / "module.json5",
    ]
    parsed: dict[pathlib.Path, dict] = {}
    for jf in json5_files:
        if not jf.is_file():
            errors.append(f"Missing HarmonyOS descriptor: {jf.relative_to(REPO_ROOT)}")
            return
        try:
            parsed[jf] = json.loads(jf.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            errors.append(f"Invalid JSON5 descriptor {jf.relative_to(REPO_ROOT)}: {exc}")
            return

    module = parsed[HARMONY_APP_ROOT / "entry" / "src" / "main" / "module.json5"].get("module", {})
    perms = [p.get("name", "") for p in module.get("requestPermissions", [])]
    if perms != ["ohos.permission.INTERNET"]:
        errors.append(f"HarmonyOS module permissions must be strictly ['ohos.permission.INTERNET'], got {perms}")

    abilities = module.get("abilities", [])
    has_oauth_scheme = any(
        any(
            any(u.get("scheme") == "com.crispvane.snipvane" for u in skill.get("uris", []))
            for skill in ab.get("skills", [])
        )
        for ab in abilities
    )
    if not has_oauth_scheme:
        errors.append("Missing EntryAbility skill URI scheme 'com.crispvane.snipvane' for PKCE callback")

    ext_abilities = module.get("extensionAbilities", [])
    if not any(ext.get("type") == "inputMethod" for ext in ext_abilities):
        errors.append("Missing HarmonyOS inputMethod extensionAbility declaration")


def check_sources_and_drivers(errors: list[str]) -> None:
    build_sh = DRIVER_ROOT / "scripts" / "build_rust_ohos.sh"
    if not build_sh.is_file():
        errors.append("Missing drivers/harmonyos-ime/scripts/build_rust_ohos.sh")
        return

    sh_txt = build_sh.read_text(encoding="utf-8")
    for target in ("aarch64-unknown-linux-ohos", "x86_64-unknown-linux-ohos"):
        if target not in sh_txt:
            errors.append(f"build_rust_ohos.sh missing official Tier-2 target: {target}")

    cpp_files = sorted((DRIVER_ROOT / "cpp").glob("*"))
    cpp_combined = "\n".join(p.read_text(encoding="utf-8") for p in cpp_files if p.is_file())
    if "text_expander_c_abi.h" not in cpp_combined:
        errors.append("HarmonyOS C++ NAPI bridge must include text_expander_c_abi.h")
    if "TXP_PLATFORM_HARMONYOS" not in cpp_combined:
        errors.append("HarmonyOS C++ NAPI bridge must select TXP_PLATFORM_HARMONYOS")

    ets_files = sorted(HARMONY_APP_ROOT.rglob("*.ets")) + sorted(DRIVER_ROOT.rglob("*.ets"))
    if len(ets_files) < 6:
        errors.append(f"Expected >= 6 ArkTS (.ets) files, found {len(ets_files)}")
        return

    forbidden_aosp_gms = ("android.", "androidx.", "com.google.android")
    pairs = {"(": ")", "{": "}", "[": "]"}
    closing = {v: k for k, v in pairs.items()}
    saw_asset_kit = False
    saw_ime_kit = False
    saw_disclosure = False

    for ef in ets_files + [p for p in cpp_files if p.is_file()]:
        text = ef.read_text(encoding="utf-8")
        for bad in forbidden_aosp_gms:
            if bad in text:
                errors.append(f"Forbidden AOSP/GMS reference '{bad}' in {ef.relative_to(REPO_ROOT)}")

        if ef.suffix == ".ets":
            if "@kit.AssetStoreKit" in text:
                saw_asset_kit = True
            if "@kit.IMEKit" in text:
                saw_ime_kit = True
            if "Prominent Disclosure" in text:
                saw_disclosure = True

            cleaned = strip_ets_comments_and_strings(text)
            stack: list[str] = []
            for ch in cleaned:
                if ch in pairs:
                    stack.append(ch)
                elif ch in closing:
                    if not stack or stack[-1] != closing[ch]:
                        errors.append(f"Unbalanced delimiter '{ch}' in {ef.relative_to(REPO_ROOT)}")
                        break
                    stack.pop()
            if stack:
                errors.append(f"Unclosed delimiter(s) {stack} in {ef.relative_to(REPO_ROOT)}")

    if not saw_asset_kit:
        errors.append("Missing @kit.AssetStoreKit credential storage in ArkTS sources")
    if not saw_ime_kit:
        errors.append("Missing @kit.IMEKit InputMethodExtensionAbility in ArkTS driver")
    if not saw_disclosure:
        errors.append("Missing mandatory Prominent Disclosure before external browser OAuth")


def main() -> int:
    errors: list[str] = []
    check_json5_and_manifest(errors)
    check_sources_and_drivers(errors)

    if errors:
        print("HarmonyOS verification FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("HarmonyOS NEXT StageModel, zero-AOSP/GMS & C++ NAPI verification PASSED.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

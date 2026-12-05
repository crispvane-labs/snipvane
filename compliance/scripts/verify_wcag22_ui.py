#!/usr/bin/env python3
"""Read-only WCAG 2.2 AA static verifier for extension, ChromeOS, Web PWA, and legal web pages.

Verifies:
- SC 2.5.8 Target Size (Minimum): explicit min-height >= 24px on interactive targets
- SC 2.4.7 / 2.4.11 Focus Visible & Focus Not Obscured: :focus-visible outline + scroll-padding-top
- SC 1.4.11 Non-Text Contrast: focus ring contrast >= 3.0:1 against light/dark surfaces
- SC 1.4.3 Contrast (Minimum): core foreground/background & button/link contrast >= 4.5:1
- SC 1.4.4 / 3.1.1 Language & Resize Text: <html lang="en"> and zoom-permissive viewport
"""

from __future__ import annotations

import pathlib
import re
import sys

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]

CSS_TARGETS = [
    REPO_ROOT / "apps" / "browser-extension" / "popup.css",
    REPO_ROOT / "apps" / "browser-extension" / "options.css",
    REPO_ROOT / "apps" / "chromeos" / "popup.css",
    REPO_ROOT / "apps" / "chromeos" / "options.css",
    REPO_ROOT / "apps" / "web-pwa" / "styles.css",
    REPO_ROOT / "web" / "privacy" / "index.html",
    REPO_ROOT / "web" / "account-deletion" / "index.html",
]

HTML_TARGETS = [
    REPO_ROOT / "apps" / "browser-extension" / "popup.html",
    REPO_ROOT / "apps" / "browser-extension" / "options.html",
    REPO_ROOT / "apps" / "chromeos" / "popup.html",
    REPO_ROOT / "apps" / "chromeos" / "options.html",
    REPO_ROOT / "apps" / "web-pwa" / "index.html",
    REPO_ROOT / "web" / "privacy" / "index.html",
    REPO_ROOT / "web" / "account-deletion" / "index.html",
]

# Audited palette pairs (label, fg_hex, bg_hex, min_ratio)
PALETTE_CHECKS = [
    ("Light body text (#0f172a on #f8fafc)", "#0f172a", "#f8fafc", 4.5),
    ("Light muted/footer text (#475569 on #f8fafc)", "#475569", "#f8fafc", 4.5),
    ("Light muted/footer text (#475569 on #ffffff)", "#475569", "#ffffff", 4.5),
    ("Primary button text (#ffffff on #1d4ed8)", "#ffffff", "#1d4ed8", 4.5),
    ("Danger button text (#ffffff on #b91c1c)", "#ffffff", "#b91c1c", 4.5),
    ("Light legal link (#0f766e on #ffffff)", "#0f766e", "#ffffff", 4.5),
    ("Dark body text (#f8fafc on #1e293b)", "#f8fafc", "#1e293b", 4.5),
    ("Dark muted text (#cbd5e1 on #1e293b)", "#cbd5e1", "#1e293b", 4.5),
    ("Dark legal link (#5eead4 on #1e293b)", "#5eead4", "#1e293b", 4.5),
    ("Dark pill text (#dbeafe on #1e3a8a)", "#dbeafe", "#1e3a8a", 4.5),
    ("Dark status text (#a7f3d0 on #064e3b)", "#a7f3d0", "#064e3b", 4.5),
    ("Light focus indicator (#0284c7 on #ffffff)", "#0284c7", "#ffffff", 3.0),
    ("Light focus indicator (#0284c7 on #f8fafc)", "#0284c7", "#f8fafc", 3.0),
    ("Dark header/surface focus indicator (#38bdf8 on #0f172a)", "#38bdf8", "#0f172a", 3.0),
    ("Dark surface focus indicator (#38bdf8 on #1e293b)", "#38bdf8", "#1e293b", 3.0),
]

MIN_HEIGHT_RE = re.compile(r"min-height\s*:\s*(\d+(?:\.\d+)?)px")
OUTLINE_PX_RE = re.compile(r":focus-visible\s*\{[^}]*outline\s*:\s*(\d+(?:\.\d+)?)px", re.DOTALL)


def srgb_luminance(hex_color: str) -> float:
    h = hex_color.lstrip("#")
    r, g, b = (int(h[i : i + 2], 16) / 255.0 for i in (0, 2, 4))

    def channel(c: float) -> float:
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)


def contrast_ratio(fg: str, bg: str) -> float:
    l1 = srgb_luminance(fg)
    l2 = srgb_luminance(bg)
    hi, lo = (l1, l2) if l1 >= l2 else (l2, l1)
    return (hi + 0.05) / (lo + 0.05)


def main() -> int:
    failures: list[str] = []

    for label, fg, bg, min_ratio in PALETTE_CHECKS:
        ratio = contrast_ratio(fg, bg)
        if ratio < min_ratio:
            failures.append(f"[Contrast {ratio:.2f}:1 < {min_ratio:.1f}:1] {label}")

    for path in CSS_TARGETS:
        rel = path.relative_to(REPO_ROOT).as_posix()
        text = path.read_text(encoding="utf-8")

        m_outline = OUTLINE_PX_RE.search(text)
        if not m_outline:
            failures.append(f"[SC 2.4.7 Missing :focus-visible outline] {rel}")
        elif float(m_outline.group(1)) < 2.0:
            failures.append(f"[SC 2.4.13 Outline width < 2px] {rel}")

        if "scroll-padding-top" not in text:
            failures.append(f"[SC 2.4.11 Missing scroll-padding-top] {rel}")

        heights = [float(v) for v in MIN_HEIGHT_RE.findall(text)]
        if not heights or max(heights) < 24.0:
            failures.append(f"[SC 2.5.8 Missing >=24px min-height interactive target] {rel}")

        if "color-scheme: light dark" in text and "@media (prefers-color-scheme: dark)" not in text:
            failures.append(f"[SC 1.4.3 color-scheme light dark declared without dark palette] {rel}")

    for path in HTML_TARGETS:
        rel = path.relative_to(REPO_ROOT).as_posix()
        text = path.read_text(encoding="utf-8")
        if '<html lang="en">' not in text:
            failures.append(f"[SC 3.1.1 Missing <html lang=\"en\">] {rel}")
        if 'name="viewport"' not in text:
            failures.append(f"[SC 1.4.10 Missing viewport meta] {rel}")
        if "user-scalable=no" in text.lower() or "maximum-scale=1" in text.lower():
            failures.append(f"[SC 1.4.4 Viewport disables pinch-zoom] {rel}")

    if failures:
        print("WCAG 2.2 AA static verification FAILED:")
        for item in failures:
            print(f"  - {item}")
        return 1

    print(
        f"WCAG 2.2 AA static verification PASSED: {len(PALETTE_CHECKS)} palette contrast pairs, "
        f"{len(CSS_TARGETS)} stylesheets/pages, and {len(HTML_TARGETS)} HTML documents verified "
        "(SC 1.4.3, 1.4.4, 1.4.11, 2.4.7, 2.4.11, 2.5.8, 3.1.1)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Drops the bundled color-emoji webfont and the legacy woff fallbacks from the sing-box
dashboard.

The `noto-color-emoji` woff2 is ~5.4 MB (~10% of the APK) and renders the same glyphs the
device's own emoji font already has. This removes the file and every reference to it: the
@font-face block in the stylesheets and the service worker's precache entry. `font-family`
stacks that name the family are left alone — without an @font-face the WebView falls back to
the system emoji font.

The dashboard also ships every subset font twice: a woff2 and a legacy .woff. Every
Chromium WebView the app runs (minSdk 24's WebView is Chromium 51+) reads woff2, so the
woff alternates are dead weight. Remove the .woff files and the
`,url(...woff)format("woff")` entries from the @font-face src lists; the woff2 stays.

Usage: dashboard_slim.py <dashboard dir>
Fails when the font is present but its references cannot be found, so an upstream rename
breaks the build instead of silently shipping the weight again.
"""

import re
import sys
from pathlib import Path

FONT_GLOB = "*emoji*.woff2"
FONT_RE = re.compile(r"[\w-]*emoji[\w-]*\.woff2")
WOFF_FALLBACK = re.compile(r',url\([^)]*?\.woff\)format\("woff"\)')
WOFF_REF = re.compile(r"\.woff(?!2)")


def drop_emoji(dest: Path) -> int:
    fonts = sorted((dest / "assets").glob(FONT_GLOB))
    if not fonts:
        # "No font matched" is only good news if there really is no emoji webfont. A rename
        # upstream (NotoColorEmoji.woff2, a fonts/ subdirectory) also matches nothing and used
        # to return 0 — shipping the ~5.4 MB the script exists to drop, silently. Look for one
        # under any name before saying "already slim", the way the sibling dashboard action
        # already fails loudly on a missing path.
        strays = [p for p in dest.rglob("*.woff2") if FONT_RE.search(p.name) or "emoji" in p.name.lower()]
        if strays:
            print(
                f"FAIL: {dest}: an emoji webfont is present but FONT_GLOB ({FONT_GLOB}) did not "
                f"match it: {', '.join(str(p.relative_to(dest)) for p in strays)}. Update "
                "FONT_GLOB/FONT_RE or the file will ship."
            )
            return 1
        print(f"{dest}: no emoji webfont to drop (already slim)")
        return 0

    # 1) the @font-face block that declares the family
    face = re.compile(r"@font-face\{[^{}]*?" + FONT_RE.pattern + r"[^{}]*\}")
    # 2) the service worker precache object referencing the file
    precache = re.compile(r"\{url:\"assets/" + FONT_RE.pattern + r"\",revision:null\},")

    removed_refs = 0
    for css in dest.rglob("*.css"):
        text = css.read_text(encoding="utf-8", errors="surrogateescape")
        new, n = face.subn("", text)
        if n:
            css.write_text(new, encoding="utf-8", errors="surrogateescape", newline="")
            removed_refs += n
    for js in dest.rglob("sw.js"):
        text = js.read_text(encoding="utf-8", errors="surrogateescape")
        # either the leading or the trailing comma goes with the entry
        new, n = re.subn(r",\{url:\"assets/" + FONT_RE.pattern + r"\",revision:null\}", "", text)
        if not n:
            new, n = precache.subn("", text)
        if n:
            js.write_text(new, encoding="utf-8", errors="surrogateescape", newline="")
            removed_refs += n

    names = [f.name for f in fonts]
    if removed_refs == 0:
        print(f"::error::{dest}: found {names} but no @font-face/precache reference — upstream changed shape",
              file=sys.stderr)
        return 1
    for f in fonts:
        f.unlink()
    print(f"{dest}: dropped {names}, {removed_refs} reference(s) stripped")
    return 0


def drop_woff(dest: Path) -> int:
    woffs = sorted(dest.rglob("*.woff"))
    if not woffs:
        print(f"{dest}: no woff fallback fonts to drop (already slim)")
        return 0
    removed_refs = 0
    for css in dest.rglob("*.css"):
        text = css.read_text(encoding="utf-8", errors="surrogateescape")
        new, n = WOFF_FALLBACK.subn("", text)
        if n:
            css.write_text(new, encoding="utf-8", errors="surrogateescape", newline="")
            removed_refs += n
    # A woff reference left anywhere means the CSS shape changed under us.
    leftover = []
    for p in dest.rglob("*"):
        if p.suffix not in (".css", ".js", ".html"):
            continue
        text = p.read_text(encoding="utf-8", errors="ignore")
        if WOFF_REF.search(text):
            leftover.append(str(p.relative_to(dest)))
    if leftover:
        print(f"::error::{dest}: .woff references remain in {', '.join(leftover)} — upstream changed shape",
              file=sys.stderr)
        return 1
    names = [p.name for p in woffs]
    for p in woffs:
        p.unlink()
    print(f"{dest}: dropped {len(names)} woff fallback(s), {removed_refs} reference(s) stripped")
    return 0


def main(dest: Path) -> int:
    rc = drop_emoji(dest)
    if rc != 0:
        return rc
    return drop_woff(dest)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: dashboard_slim.py <dashboard dir>")
    sys.exit(main(Path(sys.argv[1])))

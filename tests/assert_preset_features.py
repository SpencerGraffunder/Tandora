#!/usr/bin/env python3
"""Assert that an export_presets.cfg preset does (or does not) carry the `dev`
custom feature tag, which is what makes a build talk to the staging server.

Usage:
    python3 tests/assert_preset_features.py "<preset name>" dev
    python3 tests/assert_preset_features.py "<preset name>" plain

Exit 0 when the preset's custom_features matches, 1 otherwise (including a
missing preset). Exits 2 on a missing/unreadable file.

Why this instead of grepping the exported .pck for the server URL: a pack holds
compiled, compressed GDScript, so the URL is not present as searchable bytes
and the grep fails on a *correct* build. Godot 4.7 also has no runtime
`--features` flag, so the preset is the only place the tag can come from —
check it where it is written. CI additionally boots the exported Linux binary
and asserts the address it selected at runtime (.github/workflows/*.yml).
"""
import os
import re
import sys

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CFG = os.path.join(REPO_ROOT, "export_presets.cfg")


def features_of(preset_name: str) -> "str | None":
    """custom_features value of a preset, or "" if unset / preset absent."""
    try:
        with open(CFG, encoding="utf-8") as handle:
            text = handle.read()
    except OSError as err:
        print(f"::error::cannot read {CFG}: {err}")
        sys.exit(2)

    # [preset.N] blocks hold name= and custom_features=; [preset.N.options]
    # blocks follow and are deliberately ignored. configparser is not usable
    # here: presets embed multi-line Windows scripts that break its parser.
    for body in re.findall(r"\[preset\.\d+\]\n(.*?)(?=\n\[|\Z)", text, re.S):
        name = re.search(r'^name="(.*)"$', body, re.M)
        if name and name.group(1) == preset_name:
            tag = re.search(r'^custom_features="(.*)"$', body, re.M)
            return tag.group(1) if tag else ""
    return None


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    preset, expect = sys.argv[1], sys.argv[2]
    if expect not in ("dev", "plain"):
        print(f"::error::expected 'dev' or 'plain', got {expect!r}")
        return 2

    found = features_of(preset)
    if found is None:
        print(f"::error::preset {preset!r} not found in export_presets.cfg")
        return 1
    want = "dev" if expect == "dev" else ""
    if found != want:
        print(
            f"::error::preset {preset!r} has custom_features={found!r}, expected {want!r} "
            f"({'must' if want else 'must not'} carry the staging feature tag)"
        )
        return 1
    print(f"OK: preset {preset!r} custom_features={found!r}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

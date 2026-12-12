#!/usr/bin/env python3
"""Toggle one display's StableBar hover mode and OmniWM top gap."""

import argparse
import fcntl
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid


def with_top_gap(source, display, gap):
    # Match the flat override rows written by OmniWM Settings.
    overrides = re.search(r"^([ \t]*)monitorGapOverrides = \{[ \t]*\n(.*?)^\1\},", source, re.M | re.S)
    if not overrides:
        raise ValueError("Create a per-display gap override in OmniWM Settings first.")
    rows = re.finditer(r"^([ \t]+)\{[ \t]*\n.*?^\1\},", overrides[2], re.M | re.S)
    identity = re.compile(r'^\s*monitorDisplayUUID\s*=\s*"' + re.escape(display) + r'",\s*$', re.M | re.I)
    matches = [row for row in rows if identity.search(row[0])]
    if len(matches) != 1:
        raise ValueError("Expected one gap override for the selected display UUID.")
    row = matches[0]
    replacement, count = re.subn(
        r"^(\s*outerGapTop\s*=\s*)\d+(?:\.\d+)?(,)", rf"\g<1>{gap}.0\2", row[0], flags=re.M
    )
    if count != 1:
        raise ValueError("Save an explicit numeric top gap for that display in OmniWM Settings.")
    start = overrides.start(2)
    return source[:start + row.start()] + replacement + source[start + row.end():]


def toggle(args, settings):
    command = [args.stablebar] + (["--config", args.config] if args.config else [])
    response = json.loads(subprocess.check_output([*command, "--query"]))
    if response.get("error"):
        raise ValueError(f"StableBar configuration error: {response['error']}")
    bar = response["configuration"]["bar"]
    selection = bar.get("revealOnHover") or []
    displays = selection.get("displays") if isinstance(selection, dict) else selection
    if not isinstance(displays, list) or (displays and not isinstance(selection, dict)):
        raise ValueError("Choose a named display in Reveal on hover before using the shortcut.")
    displays = [str(uuid.UUID(display)).upper() for display in displays]
    pin = args.display in displays
    next_displays = [display for display in displays if display != args.display] if pin else [*displays, args.display]

    def save_selection(values):
        edit = [{"action": "bar", "properties": {"revealOnHover": {"displays": values}}}]
        subprocess.run([*command, "--batch", json.dumps(edit), "--persist"], check=True, stdout=subprocess.DEVNULL)

    original = settings.read_bytes()
    updated = with_top_gap(original.decode(), args.display, args.pinned_gap if pin else 0)
    with tempfile.NamedTemporaryFile(dir=settings.parent, suffix=".tmp", delete=False) as temporary:
        staged = Path(temporary.name)
        temporary.write(updated.encode())
    try:
        shutil.copymode(settings, staged)
        save_selection(next_displays)
        try:
            if settings.read_bytes() != original:
                raise ValueError("OmniWM settings changed during the toggle. Run it again.")
            staged.replace(settings)
        except Exception:
            save_selection(displays)
            raise
    finally:
        staged.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("display", type=lambda value: str(uuid.UUID(value)).upper(), help="display UUID")
    parser.add_argument("pinned_gap", type=int, help="top gap in points while StableBar is always visible")
    parser.add_argument("--stablebar", default="/Applications/StableBar.app/Contents/MacOS/StableBar")
    parser.add_argument("--config", help="configuration of the running StableBar, if using a custom path")
    parser.add_argument("--settings", type=Path, default=Path.home() / ".config/omniwm/settings.luau")
    args = parser.parse_args()
    if args.pinned_gap < 0:
        parser.error("the pinned gap must be nonnegative")

    try:
        settings = args.settings.expanduser().resolve(strict=True)
        with settings.with_name(".stablebar-hover.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            toggle(args, settings)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()

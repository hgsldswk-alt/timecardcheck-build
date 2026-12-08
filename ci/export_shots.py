"""Restore XCTest attachment names from xcresult and check the shot set."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

GALLERY = ("01-home", "02-week", "03-reconcile", "04-proof", "05-rounding")
REQUIRED = {"paid-01-paywall", *(f"store-{lang}-{shot}" for lang in ("en", "zh-Hans", "zh-Hant") for shot in GALLERY)}
NAME = re.compile(r"(?:store-(?:en|zh-Hans|zh-Hant)-\d{2}-[a-z]+|paid-01-paywall)(?![a-z])")


def restore(export_dir, output):
    manifest = json.loads((export_dir / "manifest.json").read_text(encoding="utf-8"))
    for test in manifest:
        for item in test.get("attachments", []):
            readable = item.get("suggestedHumanReadableName", "")
            found = NAME.search(readable)
            if not found:
                continue
            filename = item["exportedFileName"]
            source = export_dir / Path(filename).name
            if source.suffix.lower() == ".png":
                shutil.copy2(source, output / (found.group() + ".png"))


def main(result, folder):
    output = Path(folder)
    output.mkdir(parents=True, exist_ok=True)
    for name in REQUIRED:
        (output / (name + ".png")).unlink(missing_ok=True)
    from tempfile import TemporaryDirectory
    with TemporaryDirectory(dir=output) as scratch:
        exported = Path(scratch)
        subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                        "--output-path", str(exported)], check=True)
        restore(exported, output)
    missing = sorted(name for name in REQUIRED if not (output / (name + ".png")).is_file())
    if missing:
        sys.exit("Missing UI screenshots: " + ", ".join(missing))
    print(f"Exported {len(REQUIRED)} UI screenshots to {output}")


if __name__ == "__main__":
    main(*sys.argv[1:3])

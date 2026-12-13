#!/usr/bin/env python3
"""Check that the standalone package and Xcode lock the same dependencies."""

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACKAGE_LOCK = Path("Packages/OpenTodoKit/Package.resolved")
XCODE_LOCK = Path("OpenTodo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")


def read_pins(path: Path) -> dict:
    pins = json.loads((ROOT / path).read_text(encoding="utf-8"))["pins"]
    by_identity = {pin["identity"]: pin for pin in pins}
    if not pins or len(by_identity) != len(pins):
        raise ValueError(f"{path} has no pins or has duplicate identities")
    return by_identity


def main() -> int:
    try:
        package, xcode = read_pins(PACKAGE_LOCK), read_pins(XCODE_LOCK)
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Cannot read both package locks: {error}", file=sys.stderr)
        return 1
    mismatches = sorted(name for name in package.keys() | xcode.keys() if package.get(name) != xcode.get(name))
    if mismatches:
        print(f"SwiftPM and Xcode package pins differ: {', '.join(mismatches)}", file=sys.stderr)
        return 1
    print(f"SwiftPM and Xcode agree on {len(package)} package pins.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

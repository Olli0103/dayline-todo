#!/usr/bin/env python3
"""Fails on an App Intent text that contains "Apple", before App Store Connect refuses the build.

App Store Connect checks the App Intents metadata of every upload and refuses a title,
description, parameter or phrase that contains "Apple" in any language (ITMS-90626, "Invalid
Siri Support"). It refused the iOS upload of TestFlight build 20261218.350 for the Watch's New
Task control ("Opens Dayline on your Apple Watch to dictate a task."), after the full CI had
passed. This check runs in lint, on Linux, so such a text fails in the pull request instead.

A source file counts as App Intents code when it declares a type that conforms to one of the
App Intents protocols (``INTENT_PROTOCOLS``). Every string literal in it, outside comments,
is checked, together with its translations in every string catalog (`*.xcstrings`) where it
is a key. Literals that look like identifiers (no space, with a dot, such as a bundle ID) are
left out. `scripts/release/verify_archive.py` makes the same check on the built archive, from
the metadata Xcode extracted, before an upload.

Usage: python3 scripts/ci/intent_texts.py   (from anywhere; exit 1 on a finding)
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE_ROOTS = ("App", "Watch", "Extensions", "Packages/OpenTodoKit/Sources")
INTENT_PROTOCOLS = (
    "AppIntent", "WidgetConfigurationIntent", "ControlConfigurationIntent", "AppEntity", "AppEnum",
    "AppShortcutsProvider", "EntityQuery", "EntityStringQuery", "EntityPropertyQuery", "SetValueIntent",
    "OpenIntent", "LiveActivityIntent", "ForegroundContinuableIntent", "AudioPlaybackIntent",
)
DECLARATION = re.compile(
    r"\b(?:struct|enum|class|actor|extension)\s+[\w.]+(?:<[^>{]*>)?\s*:\s*[^{]*\b(?:"
    + "|".join(INTENT_PROTOCOLS) + r")\b")
FORBIDDEN = re.compile(r"apple", re.IGNORECASE)
IDENTIFIER = re.compile(r"[\w-]+(\.[\w-]+)+")


def string_literals(source: str) -> list[tuple[int, str]]:
    """The string literals in Swift source outside comments, as (line, text). Multi-line
    literals count as one; an interpolation `\\(…)` is kept as written."""
    literals: list[tuple[int, str]] = []
    i, line, n = 0, 1, len(source)
    while i < n:
        if source.startswith("//", i):
            end = source.find("\n", i)
            i = n if end < 0 else end
        elif source.startswith("/*", i):
            end = source.find("*/", i + 2)
            end = n if end < 0 else end + 2
            line += source.count("\n", i, end)
            i = end
        elif source.startswith('"""', i):
            end = source.find('"""', i + 3)
            end = n if end < 0 else end
            literals.append((line, source[i + 3:end].strip("\n")))
            line += source.count("\n", i, end)
            i = end + 3
        elif source[i] == '"':
            start, j, depth = line, i + 1, 0
            while j < n:
                if source[j] == "\\" and j + 1 < n:
                    depth += source[j + 1] == "("
                    j += 2
                    continue
                if depth and source[j] == ")":
                    depth -= 1
                elif source[j] == "(" and depth:
                    depth += 1
                elif source[j] == '"' and not depth:
                    break
                elif source[j] == "\n":
                    break
                j += 1
            literals.append((start, source[i + 1:j]))
            i = j + 1
        else:
            line += source[i] == "\n"
            i += 1
    return literals


def catalog_values(node: object) -> list[str]:
    """Every translated value under a string catalog entry, plural and device variations too."""
    if isinstance(node, dict):
        unit = node.get("stringUnit")
        found = [unit["value"]] if isinstance(unit, dict) and isinstance(unit.get("value"), str) else []
        for key, value in node.items():
            if key != "stringUnit":
                found.extend(catalog_values(value))
        return found
    if isinstance(node, list):
        return [text for item in node for text in catalog_values(item)]
    return []


def load_catalogs(paths: list[Path]) -> dict[str, list[str]]:
    translations: dict[str, list[str]] = {}
    for path in paths:
        strings = json.loads(path.read_text(encoding="utf-8")).get("strings", {})
        for key, entry in strings.items():
            translations.setdefault(key, []).extend(catalog_values(entry))
    return translations


def findings(sources: dict[str, str], translations: dict[str, list[str]]) -> list[str]:
    """`<file>:<line>: <text>` for each literal in App Intents code that, or whose
    translation, contains "Apple"."""
    found = []
    for name, source in sorted(sources.items()):
        if not DECLARATION.search(source):
            continue
        for line, literal in string_literals(source):
            if " " not in literal and IDENTIFIER.fullmatch(literal):
                continue
            for text in dict.fromkeys([literal, *translations.get(literal, [])]):
                if FORBIDDEN.search(text):
                    found.append(f"{name}:{line}: {text!r}")
    return found


def tracked(pattern: str) -> list[Path]:
    names = subprocess.check_output(
        ["git", "-c", f"safe.directory={ROOT}", "ls-files", "-z", "--", pattern], cwd=ROOT)
    return [ROOT / name for name in names.decode().split("\0") if name]


def main() -> int:
    sources = {
        name: path.read_text(encoding="utf-8")
        for path in tracked("*.swift")
        if (name := path.relative_to(ROOT).as_posix()).startswith(tuple(f"{root}/" for root in SOURCE_ROOTS))
    }
    problems = findings(sources, load_catalogs(tracked("*.xcstrings")))
    if not problems:
        print("App Intent texts: none contains \"Apple\".")
        return 0
    print(f"App Intent texts that contain \"Apple\" ({len(problems)}); App Store Connect refuses them (ITMS-90626):")
    for problem in problems:
        print(problem)
    print("Name the device without the word, for example \"your watch\", or leave it out.")
    return 1


if __name__ == "__main__":
    sys.exit(main())

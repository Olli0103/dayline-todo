"""Classify both sides of Git changes as raw, repository-relative paths."""

import re

# The separate Roadmap page check covers the generator and its tests.
STATIC_FILES = {
    b"README.md", b".github/FUNDING.yml", b"wrangler.jsonc",
    b"scripts/release/roadmap.py", b"scripts/release/test_roadmap.py",
}
TESTER_TEXT = re.compile(rb"TestFlight/(?:WhatToTest|known-limits)\.[a-zA-Z0-9-]+\.txt")


def classify(paths: list[bytes]) -> tuple[bool, bool]:
    """Return whether to build the app and whether to check release text."""
    build = not paths  # An empty diff must not bypass the protected checks.
    release_text = False
    for path in paths:
        if path in (b"website/changelog.html", b"website/changelog.xml") or TESTER_TEXT.fullmatch(path):
            release_text = True
        elif path not in STATIC_FILES and not path.startswith((b"website/", b"docs/")):
            build = True
    return build, release_text

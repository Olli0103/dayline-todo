import unittest

from change_scope import classify


class ChangeScopeTests(unittest.TestCase):
    def test_changelog_and_localized_notes(self):
        files = [b"website/changelog.html", b"website/changelog.xml", b"TestFlight/WhatToTest.en-US.txt"]
        self.assertEqual(classify(files), (False, True))
        self.assertEqual(classify([b"TestFlight/known-limits.de-DE.txt"]), (False, True))

    def test_website_generator_and_hosting(self):
        site = [b"website/index.html", b"wrangler.jsonc", b"scripts/release/roadmap.py",
                b"scripts/release/test_roadmap.py"]
        self.assertEqual(classify(site), (False, False))
        self.assertEqual(classify(site + [b"website/changelog.html"]), (False, True))
        for path in (b"scripts/release/archive.sh", b"scripts/release/roadmap.py.old",
                     b".github/workflows/ci.yml", b"App/View.swift"):
            self.assertEqual(classify(site + [path]), (True, False))

    def test_nested_help_and_assets(self):
        self.assertEqual(classify([b"docs/help/de/index.md", b"docs/help/images/start.png"]), (False, False))

    def test_mixed_changes_and_moves_still_build(self):
        # --no-renames includes the deleted source path when code moves into docs.
        self.assertEqual(classify([b"App/View.swift", b"docs/View.swift"]), (True, False))
        self.assertEqual(classify([b"TestFlight/WhatToTest.en-US.txt", b"App/View.swift"]), (True, True))

    def test_unknown_paths_and_empty_diff_still_build(self):
        for paths in ([], [b"TestFlight/tool.swift"], [b"TestFlight/WhatToTest.en.txt.swift"], [b"docs-old/a"]):
            self.assertEqual(classify(paths), (True, False))


if __name__ == "__main__":
    unittest.main()

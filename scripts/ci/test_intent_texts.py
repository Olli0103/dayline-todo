#!/usr/bin/env python3
"""Tests for intent_texts.py: App Intent texts with "Apple" fail lint (ITMS-90626)."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import intent_texts  # noqa: E402

INTENT = '''import AppIntents

// "Apple" in a comment is fine.
struct NewTaskIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "Watch")
    static let description = IntentDescription(LocalizedStringResource("%s", table: "Watch"))
    static let id = "com.apple.sample"
}
'''


class IntentTextsTests(unittest.TestCase):
    def test_english_text_with_apple_fails(self) -> None:
        sources = {"Watch/NewTask.swift": INTENT % "Opens Dayline on your Apple Watch."}
        self.assertEqual(
            intent_texts.findings(sources, {}), ["Watch/NewTask.swift:6: 'Opens Dayline on your Apple Watch.'"])

    def test_translation_with_apple_fails(self) -> None:
        sources = {"Watch/NewTask.swift": INTENT % "Opens Dayline."}
        translations = {"Opens Dayline.": ["Opens Dayline.", "Öffnet Dayline auf der APPLE Watch."]}
        self.assertEqual(
            intent_texts.findings(sources, translations),
            ["Watch/NewTask.swift:6: 'Öffnet Dayline auf der APPLE Watch.'"])

    def test_clean_texts_comments_and_identifiers_pass(self) -> None:
        sources = {"Watch/NewTask.swift": INTENT % "Opens Dayline to dictate a task."}
        self.assertEqual(intent_texts.findings(sources, {}), [])

    def test_files_without_intent_types_are_not_checked(self) -> None:
        settings = 'import AppIntents\nlet label = Text("Today on Apple Watch")\n'
        self.assertEqual(intent_texts.findings({"App/Settings.swift": settings}, {}), [])

    def test_entity_and_shortcut_texts_are_checked(self) -> None:
        source = 'struct Shortcuts: AppShortcutsProvider {\n  let phrase = "Add a task on Apple Watch"\n}\n'
        self.assertEqual(
            intent_texts.findings({"App/Shortcuts.swift": source}, {}),
            ["App/Shortcuts.swift:2: 'Add a task on Apple Watch'"])

    def test_literals_skip_comments_and_keep_interpolations(self) -> None:
        source = 'let a = "one" // "two"\n/* "three"\n */ let b = "four \\(x + "five") six"\nlet c = """\nseven\n"""\n'
        self.assertEqual(
            intent_texts.string_literals(source),
            [(1, "one"), (3, 'four \\(x + "five") six'), (4, "seven")])

    def test_catalog_values_include_variations(self) -> None:
        entry = {"localizations": {"de": {"variations": {"plural": {
            "one": {"stringUnit": {"value": "eine Apple-Aufgabe"}},
            "other": {"stringUnit": {"value": "%lld Aufgaben"}}}}}}}
        self.assertEqual(sorted(intent_texts.catalog_values(entry)), ["%lld Aufgaben", "eine Apple-Aufgabe"])

    @unittest.skipUnless((intent_texts.ROOT / "App").is_dir(),
                         "needs the app's sources; the CI-only job checks out scripts only")
    def test_repository_has_no_such_text(self) -> None:
        self.assertEqual(intent_texts.main(), 0)


if __name__ == "__main__":
    unittest.main()

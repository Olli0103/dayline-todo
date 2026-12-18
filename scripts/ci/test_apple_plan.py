import re
import unittest
from pathlib import Path

from apple_plan import REQUIRED_FLOWS, UI_SUITES, focused_suites, selectors, verify


class ApplePlanTests(unittest.TestCase):
    def test_selects_both_sides_of_a_move_and_ignores_docs(self):
        paths = [b"App/iOS/Search/Results.swift", b"App/Shared/Settings/Results.swift",
                 b"Tests/OpenTodoUITests/SearchTests.swift", b"docs/guide.md"]
        self.assertEqual(focused_suites(paths), "SearchTests SettingsTests")

    def test_feature_and_corresponding_test_select_one_suite(self):
        self.assertEqual(focused_suites([
            b"Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/SearchModel.swift",
            b"Packages/OpenTodoKit/Tests/OpenTodoFeaturesTests/Lists/SearchModelTests.swift",
        ]), "SearchTests")

    def test_full_for_unknown_shared_sensitive_or_broad_changes(self):
        self.assertEqual(focused_suites([]), "")
        known = [b"App/Shared/Settings/SettingsPageContent.swift"]
        for path in (b"App/Shared/SignIn/Auth.swift", b"App/Shared/Sync/Retry.swift",
                     b"Packages/OpenTodoKit/Sources/OpenTodoPersistence/Store.swift",
                     b"App/iOS/PhoneRootView.swift", b"Tests/OpenTodoUITests/UIWait.swift",
                     b".github/workflows/ci.yml", b"Watch/WatchApp.swift", b"project.yml",
                     b"App/Shared/Settings/Settings.xcstrings", b"Tests/__Snapshots__/Today.png",
                     b"Tests/OpenTodoUITests/UnknownTests.swift", b"new/\xff"):
            with self.subTest(path=path):
                self.assertEqual(focused_suites(known + [path]), "")
        self.assertEqual(focused_suites(known + [b"App/iOS/Search/A.swift", b"App/iOS/Upcoming/B.swift",
                                                b"App/Shared/Completed/C.swift"]), "")

    def test_selected_targets_and_smoke_tests_exist_on_the_right_platform(self):
        # Catch renamed selectors in Linux CI before a simulator silently runs zero tests.
        for platform, os_name in (("iPhone", "iOS"), ("Mac", "macOS")):
            sources = {}
            for file in Path("Tests/OpenTodoUITests").glob("*.swift"):
                for block in file.read_text().split("#if os(" + os_name + ")")[1:]:
                    block = block.split("#endif")[0]
                    for name in re.findall(r"class (\w+): XCTestCase", block):
                        sources[name] = block
            for suite in UI_SUITES:
                selected = selectors(platform, [suite])
                self.assertIn("OpenTodoTests", selected)
                self.assertGreater(len(selected), 1)
                for selector in selected[1:]:
                    target, name, *method = selector.split("/")
                    self.assertEqual(target, "OpenTodoUITests")
                    self.assertIn(name, sources)
                    if method:
                        self.assertIn("func " + method[0] + "(", sources[name])
        with self.assertRaises(ValueError):
            selectors("Mac", ["UnknownTests"])

    def test_each_bundle_flow_must_actually_pass(self):
        for suite, methods in REQUIRED_FLOWS.items():
            cases = [dict(nodeType="Test Case", name=name+"()", result="Passed") for name in methods]
            report = {"testNodes": [dict(name="OpenTodoUITests.xctest", children=[
                dict(name=suite, children=cases)])]}
            selector = "OpenTodoUITests/" + suite
            self.assertEqual(verify(report, [selector]), len(methods))
            cases[-1]["result"] = "Skipped"
            with self.assertRaisesRegex(ValueError, methods[-1]):
                verify(report, [selector])
            if len(methods) > 1:
                self.assertEqual(verify(report, [selector + "/" + methods[0]]), len(methods)-1)

    def test_fail_closed_on_empty_skipped_or_unrelated_results(self):
        wanted = ["OpenTodoUITests/LaunchTests/testLaunchShowsToday"]
        case = dict(nodeType="Test Case", name="testLaunchShowsToday()", result="Passed")
        report = {"testNodes": [dict(name="OpenTodoUITests", children=[
            dict(name="LaunchTests", children=[case])])]}
        self.assertEqual(verify(report, wanted), 1)
        with self.assertRaises(ValueError):
            verify(report, wanted + ["OpenTodoTests"])
        with self.assertRaises(ValueError):
            verify({"testNodes": []}, wanted)
        case["result"] = "Skipped"
        with self.assertRaises(ValueError):
            verify(report, wanted)


if __name__ == "__main__":
    unittest.main()

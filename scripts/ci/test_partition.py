import re
import unittest
from pathlib import Path
from partition import DRAG, load_groups, partition
from apple_plan import REQUIRED_FLOWS, selectors, verify


class PartitionTests(unittest.TestCase):
    def test_exact_coverage(self):
        groups = load_groups()
        self.assertEqual(set(groups), {"navigation", "editing", "remaining", "wide"})
        sources = set()
        for file in Path("Tests/OpenTodoUITests").glob("*.swift"):
            for block in file.read_text().split("#if os(iOS)")[1:]:
                sources.update(re.findall(r"class (\w+): XCTestCase", block.split("#endif")[0]))
        self.assertTrue(set().union(*groups.values()) <= sources)
        for suite in sources | {"FutureTests"}:
            locations = []
            for group in groups:
                filters, required = partition(group)
                target = "OpenTodoUITests/" + suite
                if ("-only-testing:" + target in filters or
                        (group == "remaining" and "-skip-testing:" + target not in filters)):
                    locations.append(group)
                    if suite in groups[group] and suite != "PerformanceTests":
                        self.assertIn(target, required)
            self.assertEqual(len(locations), 1, suite)
            if suite == "FutureTests":
                self.assertEqual(locations, ["remaining"])
        self.assertIn("OpenTodoTests", partition("remaining")[1])

    def test_project_overview_and_help_run_in_full_and_focused_plans(self):
        for suite, area, group in (
            ("ProjectOverviewUITests", "ProjectsTests", "editing"),
            ("HelpUITests", "SettingsTests", "navigation"),
        ):
            self.assertIn("OpenTodoUITests/" + suite, partition(group)[1])
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", [area]))
            self.assertIn("OpenTodoUITests/Mac" + suite, selectors("Mac", [area]))

    def test_project_capture_is_required_in_full_and_focused_runs(self):
        phone = "OpenTodoUITests/ProjectSectionCaptureUITests"
        self.assertIn(phone, partition("editing")[1])
        for suite in ("LabsAccessUITests", "LabSidebarUITests", "NotificationBellUITests"):
            self.assertIn("OpenTodoUITests/" + suite, partition("remaining")[1])
        for suite in ("ProjectsTests", "QuickAddTests"):
            self.assertIn(phone, selectors("iPhone", [suite]))
            self.assertIn("OpenTodoUITests/MacProjectSectionCaptureUITests", selectors("Mac", [suite]))

    def test_focus_and_permissions_are_required(self):
        self.assertIn("OpenTodoUITests/CompletedTests", partition("navigation")[1])
        for area in ("CompletedTests", "TaskTreesTests", "ProjectsTests"):
            self.assertIn("OpenTodoUITests/MacFocusTests", selectors("Mac", [area]))
        self.assertIn("OpenTodoUITests/PhoneShellUITests", partition("editing")[1])
        for suite in ("CompletedTests", "MacFocusTests", "PhoneShellUITests"):
            source = Path("Tests/OpenTodoUITests", suite + ".swift").read_text()
            for method in REQUIRED_FLOWS[suite]:
                self.assertIn("func " + method + "(", source)

    def test_drag_runs_once_and_requires_the_exact_method(self):
        self.assertEqual(partition("drag"), (["-only-testing:" + DRAG], [DRAG]))
        self.assertIn("-skip-testing:" + DRAG, partition("navigation")[0])
        self.assertIn("-skip-testing:OpenTodoUITests/ManualOrderTests", partition("remaining")[0])
        case = dict(nodeType="Test Case", name="testOther()", result="Passed")
        report = {"testNodes": [dict(name="OpenTodoUITests", children=[
            dict(name="ManualOrderTests", children=[case])])]}
        with self.assertRaises(ValueError):
            verify(report, partition("drag")[1])
        case["name"] = DRAG.split("/")[-1] + "()"
        self.assertEqual(verify(report, partition("drag")[1]), 1)

    def test_wide_requires_each_flow_on_each_destination(self):
        suites, cases = [], []
        for suite, file in (("WideSidebarUITests", "WideSidebarUITests"),
                            ("WideAccessibilityAuditTests", "AccessibilityVisualAuditTests")):
            methods = REQUIRED_FLOWS[suite]
            source = Path("Tests/OpenTodoUITests", file + ".swift").read_text().split("class " + suite)[1]
            self.assertEqual(set(methods), set(re.findall(r"func (test\w+)\(", source)))
            children = [dict(nodeType="Test Case", name=name + "()", result="Passed") for name in methods]
            suites.append(dict(name=suite, children=children))
            cases += children
        report = {"testNodes": [dict(name="OpenTodoUITests", children=suites)]}
        self.assertEqual(verify(report, partition("wide")[1]), len(cases))
        for case in cases:
            case["result"] = "Skipped"
            with self.assertRaises(ValueError):
                verify(report, partition("wide")[1])
            case["result"] = "Passed"


if __name__ == "__main__":
    unittest.main()

import re
import unittest
from pathlib import Path
from partition import load_groups, partition
from apple_plan import verify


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

    def test_wide_requires_a_real_pass(self):
        case = dict(nodeType="Test Case", name="testSidebar()", result="Skipped")
        report = {"testNodes": [dict(name="OpenTodoUITests", children=[
            dict(name="WideSidebarUITests", children=[case])])]}
        with self.assertRaises(ValueError):
            verify(report, partition("wide")[1])
        case["result"] = "Passed"
        self.assertEqual(verify(report, partition("wide")[1]), 1)


if __name__ == "__main__":
    unittest.main()

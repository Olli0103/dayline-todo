"""Generate Xcode filters and independently check the expected coverage of each shard."""
import json
from pathlib import Path


def load_groups():
    groups = json.loads(Path(__file__).with_name("test_manifest.json").read_text())
    names = [suite for suites in groups.values() for suite in suites]
    if len(set(names)) != len(names) or any(not name.isidentifier() for name in names):
        raise ValueError("Invalid or duplicate iPhone suite")
    return groups


DRAG = "OpenTodoUITests/ManualOrderTests/testDragReordersInboxWithoutSwipeAction"


ACCENT = "OpenTodoUITests/SettingsTests/testChangeAccentFromTheAccountButton"
ISOLATED = {"drag": DRAG, "accent": ACCENT}


def partition(group):
    if group in ISOLATED:
        return ["-only-testing:" + ISOLATED[group]], [ISOLATED[group]]
    groups = load_groups()
    required = ["OpenTodoUITests/" + name for name in groups[group] if name != "PerformanceTests"]
    if group == "remaining":
        # The complement picks up new classes and app unit tests without a manifest edit.
        excluded = [suite for key, suites in groups.items() if key != group for suite in suites]
        return ["-skip-testing:OpenTodoUITests/" + name for name in excluded], ["OpenTodoTests", *required]
    filters = ["-only-testing:OpenTodoUITests/" + name for name in groups[group]]
    if group == "navigation":
        filters.extend("-skip-testing:" + method for method in ISOLATED.values())
    return filters, required


if __name__ == "__main__":
    import sys
    filters, required = partition(sys.argv[1])
    print(" ".join({"filters": filters, "required": required}[sys.argv[2]]))

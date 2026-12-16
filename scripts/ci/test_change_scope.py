import unittest

from change_scope import check_site_config, classify, plan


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


class PlanTests(unittest.TestCase):
    path = b"Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/SearchModel.swift"

    def test_existing_small_feature_only(self):
        names = [self.path]
        stats = b"50\t50\t" + self.path + b"\0"
        self.assertEqual(plan("pull_request", names, stats), ("Focused", False, "", "SearchTests"))
        for changes in (b"", stats.replace(b"50", b"51", 1), b"-\t-\t" + self.path + b"\0"):
            self.assertEqual(plan("pull_request", names, changes)[0], "Full")
        for extra in (b"App/iOS/Search/Search.swift", b"docs/old.swift", b"Tests/__Snapshots__/a.png"):
            self.assertEqual(plan("pull_request", names + [extra], stats)[0], "Full")

    def test_combines_approved_suites_but_never_skips_sensitive_changes(self):
        root = b"Packages/OpenTodoKit/Sources/"
        paths = [self.path, root + b"OpenTodoFeatures/Repeat/RepeatChoices.swift"]
        def route(names):
            stats = b"".join(b"1\t1\t" + path + b"\0" for path in names)
            return plan("pull_request", names, stats)
        self.assertEqual(route(paths), ("Focused", False, "", "RepeatingTaskTests SearchTests"))
        for critical in (b"OpenTodoSync/SyncEngine.swift", b"OpenTodoPersistence/Store.swift",
                         b"OpenTodoFeatures/SignIn/AccountSession.swift", b"OpenTodoAPI/Auth.swift"):
            self.assertEqual(route(paths + [root + critical])[0], "Full")

    def test_small_ui_repairs_run_the_affected_suites(self):
        from apple_plan import selectors
        def route(*names):
            paths = [f"Tests/OpenTodoUITests/{name}.swift".encode() for name in names]
            stats = b"".join(b"2\t1\t" + path + b"\0" for path in paths)
            return plan("pull_request", paths, stats)
        selected = route("ManualOrderTests", "PhoneShellUITests", "SettingsTests")
        self.assertEqual(selected, ("Focused", False, "", "ManualOrderTests PhoneShellUITests SettingsTests"))
        self.assertIn("OpenTodoUITests/MacSettingsTests", selectors("Mac", selected[3].split()))
        for suite in selected[3].split():
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", selected[3].split()))
        for name in ("UIWait", "SignInFlowTests", "UnknownTests", "WideSidebarUITests"):
            self.assertEqual(route("SettingsTests", name)[0], "Full")
        self.assertEqual(route("SettingsTests", "TaskTreesTests", "ProjectsTests", "SearchTests")[0], "Full")
        self.assertEqual(plan("pull_request", [b"Tests/OpenTodoUITests/SettingsTests.swift"])[0], "Full")

    def test_broader_mapping_is_report_only(self):
        name = b"App/iOS/Search/Search.swift"
        self.assertEqual(plan("pull_request", [name], b"1\t1\t" + name + b"\0")[0], "Full")
        self.assertEqual(plan("pull_request", [])[0], "Full")

    def test_companion_markdown_does_not_consume_the_feature_budget(self):
        docs = [b"README.md", b"docs/guide.md", b"docs/help/de/index.md"]
        paths = docs + [self.path]
        # Modified README plus added/deleted docs (absent from --diff-filter=M).
        stats = b"240\t20\tREADME.md\0" + b"50\t50\t" + self.path + b"\0"
        self.assertEqual(plan("pull_request", paths, stats), ("Focused", False, "", "SearchTests"))
        for invalid in (b"", stats.replace(b"50", b"51", 1)):
            self.assertEqual(plan("pull_request", paths, invalid)[0], "Full")
        for extra in (b"website/index.html", b"docs/a.png", b"App/View.swift", b"docs-old/a.md"):
            self.assertEqual(plan("pull_request", paths + [extra], stats)[0], "Full")

    def test_main_skips_only_content_and_preserves_release_checks(self):
        self.assertEqual(plan("main_push", [b"docs/guide.md", b"website/index.html"]),
                         ("Content", False, "", ""))
        notes = [b"website/changelog.html"]
        self.assertEqual(plan("main_push", notes), ("Content", True, "", ""))
        self.assertEqual(plan("main_push", notes + [self.path]), ("Full", True, "", ""))
        for paths in ([], [self.path], [b"unknown"]):
            self.assertEqual(plan("main_push", paths)[0], "Full")

    def test_ci_only_and_mixed(self):
        files = [b".github/workflows/ci.yml", b"scripts/ci/partition.py", b"scripts/ci/run-watch-snapshots.sh",
                 b".github/dependabot.yml", b"docs/workflow.md", b"CONTRIBUTING.md"]
        for event in ("pull_request", "main_push", "push"):
            self.assertEqual(plan(event, files)[0], "CI")
        for event in ("schedule", "workflow_dispatch"):
            self.assertEqual(plan(event, files)[0], "Full")
        for extra in (self.path, b"scripts/ci/x25519/main.swift", b"scripts/release/archive.sh",
                      b"App/New.swift", b"scripts/ci/unknown", b"Tests/Snapshots.swift"):
            self.assertEqual(plan("pull_request", files + [extra])[0], "Full")
            self.assertEqual(plan("main_push", files + [extra])[0], "Full")

    def test_four_files_for_one_suite(self):
        paths = sorted(f"Packages/OpenTodoKit/{root}/QuickAdd/{file}{suffix}.swift".encode()
                       for root, suffix in (("Sources/OpenTodoFeatures", ""), ("Tests/OpenTodoFeaturesTests", "Tests"))
                       for file in ("QuickAddRecognition", "QuickAddEditor"))
        stats = b"".join(b"1\t1\t" + path + b"\0" for path in paths)
        self.assertEqual(plan("pull_request", paths, stats)[3], "QuickAddTests")
        self.assertEqual(plan("pull_request", paths, stats.split(b"\0", 1)[1])[0], "Full")

    def test_events(self):
        for event in ("schedule", "workflow_dispatch"):
            self.assertEqual(plan(event, [b"docs/a.md"])[0], "Full")
        self.assertEqual(plan("push", [self.path], covered=True)[0], "Covered by PR")
        self.assertEqual(plan("push", [self.path]), ("Quick", False, "OpenTodoFeaturesTests", ""))
        self.assertEqual(plan("pull_request", [self.path], draft=True)[0], "Quick")
        self.assertEqual(plan("pull_request", [b"docs/roadmap.md"])[0], "Content")
        self.assertEqual(plan("pull_request", [b"website/changelog.html", b"scripts/release/roadmap.py"]),
                         ("Content", True, "", ""))

    def test_static_site_root_and_date(self):
        source = '// site\n{"name":"dayline","assets":{"directory":"./website"},"compatibility_date":"2026-12-01"}'
        check_site_config(source)
        for invalid in (source.replace("./website", "./"), source.replace("12-01", "13-01"), "{"):
            with self.assertRaises(ValueError):
                check_site_config(invalid)


if __name__ == "__main__":
    unittest.main()

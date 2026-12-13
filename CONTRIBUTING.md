# Contributing to Dayline

Start a branch from `main` and open a pull request against `main`. Fork the repository first if you do not have write access. Keep code, comments and pull requests in English and update both English and German interface strings. For proposed features and bug reports, see the [feedback tracker](https://github.com/Olli0103/dayline-feedback/issues).

Use invented data and placeholder addresses in tests and screenshots. Keep credentials, signing files and local configuration out of Git. Report vulnerabilities through [the private channel](SECURITY.md).

Explain the change and how you tested it. Add a `## Changelog` section with a short line starting with `New:`, `Improved:` or `Fixed:`. Use `none` for changes that users will not notice. For interface changes include screenshots in light and dark mode and at the largest text size.

## Fast feedback and full checks

Push to a topic branch or open a draft PR for the short cycle. GitHub builds the Swift package, runs tests and lints on Linux. An isolated change in Features, DesignSystem, WatchBridge or ExtensionBridge runs that target’s tests. Mixed or broader changes run the full Linux suite. An open PR handles its own pushes, and a newer commit cancels its predecessor.

Mark the PR ready for review when the changes belong together. GitHub runs the full Linux and Apple suites on that revision. A new commit on a ready PR requires a new full run. Switch back to draft before another round of edits. To run the full suite manually, use **Actions → CI → Run workflow**.

Changes confined to `README.md`, `docs/`, `website/` and `.github/FUNDING.yml` use the short PR checks. A rename out of application code or a change to the workflow still requires the full suite before merge.

Public pull requests use GitHub-hosted Linux and macOS runners. A maintainer must approve workflows from outside contributors. The Mac job uses Xcode 27.2 and runs the simulator and desktop tests without release credentials. A maintainer reviews each change before merging. See the [Code of Conduct](CODE_OF_CONDUCT.md).

# Contributing to Dayline

Start a branch from `main` and open a pull request against `main`. Fork the repository first if you do not have write access. Keep code, comments and pull requests in English and update both English and German interface strings. For proposed features and bug reports, see the [feedback tracker](https://github.com/Olli0103/dayline-feedback/issues).

Use invented data and placeholder addresses in tests and screenshots. Keep credentials, signing files and local configuration out of Git. Report vulnerabilities through [the private channel](SECURITY.md).

Explain the change and how you tested it. Add a `## Changelog` section with a short line starting with `New:`, `Improved:` or `Fixed:`. Use `none` for changes that users will not notice. For interface changes include screenshots in light and dark mode and at the largest text size.

Public pull requests use GitHub-hosted Linux and macOS runners. A maintainer must approve workflows from outside contributors. The Mac job uses Xcode 27.2 and runs the simulator and desktop tests without release credentials. A maintainer reviews each change before merging. See the [Code of Conduct](CODE_OF_CONDUCT.md).

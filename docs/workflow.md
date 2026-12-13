# Development

Start a branch from main and open a pull request. Read [Contributing](../CONTRIBUTING.md) and follow the [build instructions](../README.md#requirements). Use fictional data in test cases and screenshots.

## CI

GitHub-hosted Linux checks the Swift package, release tools, dependency pins and lint. Changes limited to website/, docs/ or README.md use only the scope, changelog and roadmap checks. Mixed changes run the complete suite. The GitHub-hosted Mac uses Xcode 27.2 for the Mac, iPhone and Watch builds, unit and UI tests and snapshot comparisons. The roadmap and changelog checks also run on every pull request. Maintainers approve workflow runs for outside contributors and review changes before merging.

## Source updates

Maintain public changes on branches here. Source updates also arrive as ordinary pull requests from the maintainer. A conflicting local change needs reconciliation before the next import. Public changes do not flow back automatically. Signing, release and deployment are separate from pull request checks.

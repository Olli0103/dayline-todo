# Development

Start a branch from main and open a pull request. Read [Contributing](../CONTRIBUTING.md) and follow the [build instructions](../README.md#build-from-source). Use fictional data in test cases and screenshots.

## CI

GitHub-hosted Linux checks the Swift package, release tools, dependency pins and lint. Changes limited to website/, docs/ or README.md use only the scope, changelog and roadmap checks. Mixed changes run the complete suite. The GitHub-hosted Mac uses Xcode 27.2 for the Mac, iPhone and Watch builds, unit and UI tests and snapshot comparisons. The roadmap and changelog checks also run on every pull request. Maintainers approve workflow runs for outside contributors and review changes before merging.

## Development and releases

Development happens directly here. Start feature branches from the current main branch and use pull requests. The maintainer merges reviewed changes after the required checks pass.

TestFlight builds are prepared locally from a reviewed revision of main. The public checks require neither a signing team nor release credentials. Keep local signing configuration, keys, signed packages and raw diagnostic logs out of pull requests. The [release notes guide](release.md) explains the changelog format.

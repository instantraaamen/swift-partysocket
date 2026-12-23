# Contributing

Thank you for helping out.

## Before you open a pull request

- Open an issue first for anything larger than a small fix, so the approach can be agreed on.
- Run `swift test`. The package builds for iOS as well; `xcodebuild build -scheme swift-partysocket -destination 'generic/platform=iOS Simulator'` checks that.
- Run `Scripts/integration-test.sh` when you touch the connection or the URL. It starts a PartyServer room with `wrangler dev` and needs Node.js 22.19 or later.
- Add or update tests for the behaviour you change. A fix for something that went wrong in a real app gets a test that reproduces it, in `FieldRequirementTests`.
- Add a line to the Unreleased section of `CHANGELOG.md`.

## Style

- Follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/).
- Option names and defaults mirror PartySocket for JavaScript. Additions for native clients are marked as such in their documentation. When PartySocket gains an option, add it here and to the table in the README, and pin its default in `PartySocketParityTests`.
- Write code, comments, commits and issues in English.

## Reviews

Pull requests from branches in this repository get an automated review comment in addition to a maintainer's review. Pull requests from forks do not, because the workflow has no access to secrets there; a maintainer reviews those by hand.

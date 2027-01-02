# Contributing to Toggle

[Share feedback or propose a change](https://github.com/lu-zhengda/toggle/issues/new/choose).
For security concerns, follow the [private reporting instructions](SECURITY.md).

## Build and verify

Use macOS with Xcode 26, SwiftLint and Gitleaks 8.30.1. From the repository root run

```sh
./script/lint-secrets.sh
swiftlint --strict
ruby script/check-workflow-artifacts.rb
ruby script/test-workflow-artifacts.rb
./script/test-check-pull-request.sh
./script/test-plan-release.sh
./script/test-update-cask.sh
swift build -Xswiftc -strict-concurrency=complete -Xswiftc -warn-concurrency -Xswiftc -warnings-as-errors
swift test
TOGGLE_CODESIGN_IDENTITY=- ./build-app.sh
open build/Toggle.app
```

This builds an ad-hoc signed universal app for Intel and Apple silicon.
Omit the identity override to use an installed Developer ID certificate.
Test changed controls on a Mac. See [architecture and conventions](AGENTS.md)
and the [user guide](docs/GUIDE.md) for expected behavior.

## Website

Edit the static files in `site/public`. Open `index.html` directly and run
`python3 site/check.py` with Python 3.10 or later. Only that public directory
is deployed by GitHub Actions on main. Keep screenshots free of personal details.

## Pull requests

Branch from main and use a title like `docs(guide): explain timers`.
Include Why, What changed, Blast Radius and Verification headings, plus
a Linear reference (`Refs ZHE-123`, or `Refs ZHE-0` for untracked work).
Keep the body within 40 lines. Leave docs and site changes unlabeled.
See the [release process](docs/RELEASING.md) for versioning and distribution.

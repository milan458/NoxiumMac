# Noxium for Mac

A standalone Mac vault app, sold from the website. The owner's handoff (plan and mocks) is private and is
kept out of this repo.

**This repo replaces the handoff's `Mac/` folder in `darkroom`** (owner, 22 Dec 2026: keep it completely separate
from the iPhone app). Never change the `darkroom` repo from here.

## Rules

- This repo is public (owner, 22 Dec 2026). Never commit the handoff, prices, plans or review history.
- Never change the vault format. See `Packages/NoxiumKit/PROVENANCE.md`.
- Stage 1 only: no iCloud, push, or `VaultSync` until the owner says Apple has accepted Noxium.
- No keys, certificates or passwords in the repo or in chat. Use GitHub secrets.
- Never put a file name, vault name or count in logs, crash reports or reminders.
- Create vaults with `MacVault.create`, which turns off the shared code's iCloud queue.
- Only move an original to the Trash through a `VerifiedOriginal`.
- Don't merge to `main` without approval.

## Building

- `scripts/make-project.sh` makes `Noxium.xcodeproj` from `project.yml` (needs XcodeGen).
- `swift test --package-path Packages/NoxiumKit` runs the vault tests. `scripts/app-tests.sh` runs the app's and takes screenshots.
- `scripts/test-build.sh` makes the unsigned-by-Apple DMG. A push to `main` publishes it as a prerelease.
- `scripts/release.sh` makes the signed, notarised one. See `docs/SIGNING.md`.
- Cloud sessions run on Linux, which can't build the app. GitHub Actions (`ci.yml`, macOS) is the compiler.
- Touch ID only works in a build signed with a provisioning profile.

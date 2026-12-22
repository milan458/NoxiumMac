# Noxium for Mac

A standalone Mac vault app, sold from the website. The plan is `docs/handoff/HANDOFF.md`; mocks are in `docs/handoff/screens`.

**This repo replaces the handoff's `Mac/` folder in `darkroom`** (owner, 22 Dec 2026: keep it completely separate
from the iPhone app). Never change the `darkroom` repo from here.

## Rules

- This repo must be private before anything is pushed. It holds the vault code.
- Never change the vault format. See `Packages/NoxiumKit/PROVENANCE.md`.
- Stage 1 only: no iCloud, push, or `VaultSync` until the owner says Apple has accepted Noxium.
- Stop at the end of each phase and show the result on a real Mac.
- No keys, certificates or passwords in the repo or in chat. Use GitHub secrets.
- Never put a file name, vault name or count in logs, crash reports or reminders.
- Create vaults with `MacVault.create`, which turns off the shared code's iCloud queue.
- Only move an original to the Trash through a `VerifiedOriginal`.
- Don't merge to `main` without approval.

## Building

- `scripts/make-project.sh` makes `Noxium.xcodeproj` from `project.yml` (needs XcodeGen).
- `swift test --package-path Packages/NoxiumKit` runs the tests.
- Cloud sessions run on Linux, which can't build the app. GitHub Actions (`ci.yml`, macOS) is the compiler.
- Touch ID only works in a build signed with a provisioning profile.

# Maintaining MonitorBlock

Rules for agents that maintain this repository. MonitorBlock is a macOS menu bar app for Apple Silicon. It enables and disables displays, edits the multi-display layout, and controls external displays over DDC/CI (input source, brightness, volume). It is released under the [MIT License](LICENSE). The user-facing docs are in [README.md](README.md), which is written in Chinese.

The owner's standing instructions are:

- Look at everything people raise in issues and PRs. Merge what should be merged, ask the owner about anything uncertain, and reply where a reply is due.
- Release a small version as soon as merged changes are worth one. Don't wait a long time between releases.
- Every release must have properly written change notes.

## Never do these

- Never rewrite the history of `main` or force-push it. Never force-push a branch someone else owns.
- Never change [LICENSE](LICENSE).
- Never delete, rename, transfer or archive the repository, and never change whether it is public or private.
- Never launch MonitorBlock, neither `build/MonitorBlock.app` nor an installed copy. This includes `open build/MonitorBlock.app` and running `build/MonitorBlock.app/Contents/MacOS/MonitorBlock` or `.build/*/MonitorBlockApp`. The app reconfigures the real displays of the machine it runs on (it can disable screens, change the main display and mirroring, and switch a monitor's input away from this Mac), and the owner runs it every day. Leave live checks on real displays to the owner and say in the PR which ones are needed.
- Never install, replace or delete anything in `/Applications`, and never quit or kill a running MonitorBlock.
- Never change `CFBundleIdentifier` in `scripts/bundle_app.sh`. User settings (`UserDefaults`), the menu bar icon position, launch-at-login and macOS permissions are all tied to it.
- Never rename or move the release assets `MonitorBlock-macos-arm64.zip` and `MonitorBlock-macos-arm64.zip.sha256`. Users download them by name.
- Never delete or move a pushed `v*` tag or a published release. If a release is broken, fix it forward with a new patch version.
- Never change the release mechanics (`.github/`, `scripts/` apart from the version lines in `scripts/bundle_app.sh`) without asking the owner first.

## Project layout

- `Package.swift`: SwiftPM package, macOS 13+, swift-tools-version 5.9.
- `Sources/MonitorBlockCore/`: library with the logic and no UI. `DisplayManager` and `DisplayBackend` (CoreGraphics display configuration, always `kCGConfigureForSession`), `DDCController` (DDC/CI over I2C), `AudioManager` and `SoftwareVolumeEngine` (CoreAudio, Audio Process Tap), `StateStore` (persisted state), and small pure helpers such as `MenuBarPanelPlacement` and `StatusBarPresentation`.
- Scenes (saved as `presets` in `state.json`) are in `DisplayManager+Scenes.swift` (save and apply), `SceneAutomation.swift` (when a scene applies itself) and `AudioManager+Scenes.swift` (brightness and sound output). Scenes switch displays only through `DisplayManager.switchPower`, the same guarded path as manual changes.
- `Sources/MonitorBlockApp/`: the AppKit and SwiftUI app. `AppDelegate`, the status item and menu bar panel (`MenuBarPanelController`, `MenuBarPopoverView`), the main window (`MainAppWindow`) and `LaunchAtLoginManager`.
- `Tests/MonitorBlockCoreTests/`: tests for the Core library, written with Swift Testing (`@Test`, `@Suite`). They use mock backends and never touch real displays or audio devices. Test names are in Chinese; follow that.
- `scripts/bundle_app.sh`: builds the release binary and assembles `build/MonitorBlock.app`, including its `Info.plist`, then signs it ad-hoc.
- `Resources/`: app icon.
- `scripts/prepare_release.py`: version bump, CHANGELOG and release notes. `scripts/release_check.py`: decides whether `main` has a version to publish. `scripts/pr_gate.py` and `scripts/pr_report.py`: the Merge checks. All use only the Python standard library.
- `Tests/test_release_tools.py`: tests for those Python scripts.
- `.github/workflows/`: `ci.yml` (tests and build), `release.yml` (publishes releases) and `pr-review.yml` (Merge checks). `.github/MAINTAINERS` lists the maintainers' logins.

Persisted state lives in `~/Library/Application Support/MonitorBlock/state.json` (`StateStore`) and in `UserDefaults`. Users upgrade in place, so new fields in `state.json` must decode with `decodeIfPresent` and a default, and renamed keys need a migration, as `StatusItemPositionMigration` does for the status item position. Add a test for every migration.

Keep the logic that can be tested in `MonitorBlockCore` and test it there. The app target has no tests.

## Build, test and lint

Run these from the repository root. GitHub Actions minutes may run out, so run everything locally before you push. Don't rely on CI alone.

```sh
swift test                  # builds debug and runs all tests (83 tests at the time of writing, about 20 s)
./scripts/bundle_app.sh     # release build + build/MonitorBlock.app with ad-hoc signature (about 25 s)
plutil -lint build/MonitorBlock.app/Contents/Info.plist
python3 -B -m unittest discover -s Tests   # release and pull request scripts
```

These worked on macOS 27.2 with Apple Swift 6.4.4 on Apple Silicon. CI uses the `macos-15` runner with its default Xcode, which is older, so don't use APIs or language features newer than that toolchain without an availability check (v1.5.0 needed a follow-up fix for exactly this).

To reproduce the packaging step of CI (ad-hoc signed; never publish this zip):

```sh
ditto -c -k --sequesterRsrc --keepParent build/MonitorBlock.app build/MonitorBlock-macos-arm64.zip
(cd build && shasum -a 256 MonitorBlock-macos-arm64.zip > MonitorBlock-macos-arm64.zip.sha256 && shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256)
```

These match what CI runs. The `.sha256` file records only the file name, so users can run `shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256` in their download folder. The `.sha256` assets of v1.5.3 and earlier record `build/MonitorBlock-macos-arm64.zip` instead; leave those assets as they are.

There is no Swift linter or formatter configured in this repository; don't add one in an unrelated PR. Lint the scripts and the workflows when you touch them:

```sh
shellcheck scripts/*.sh .github/*.sh
actionlint
```

`build/`, `.build/` and `.swiftpm/` are gitignored. Never commit build output.

Every PR needs `swift test` and `./scripts/bundle_app.sh` to pass locally. Put the commands you ran and their results in the PR description. If a change affects how the app behaves on real displays or audio devices, list the live checks the owner should do, because you can't run the app.

## CI

`ci.yml` runs on every pull request and every push to `main`. It has two jobs, and both names are required checks, so don't rename them:

- `Build macOS App (Apple Silicon)` runs `swift test` and `./scripts/bundle_app.sh`, and packages the zip and its `.sha256`.
- `Release tools` tests the Python scripts and runs `shellcheck`.

A push to `main` never cancels the CI run of an earlier push, because a release needs CI on its own commit. `pr-review.yml` adds the `Merge checks` job to pull requests (see "Issues and pull requests").

```sh
gh pr checks <number>
gh run list --limit 5
gh run view <run-id> --log-failed
```

If CI can't run because the Actions quota is used up, say so in the PR together with your local results, and tell the owner.

## Releases

### Version and semver

- The version lives only in `scripts/bundle_app.sh`, in the `Info.plist` heredoc: `CFBundleShortVersionString`, and the build number `CFBundleVersion`, which goes up by one with each release. `scripts/prepare_release.py prepare` changes both. Never bump them in another PR: a new version on `main` is released.
- Bug fixes get a patch release (`1.5.3` → `1.5.4`). New user-facing features get a minor release (`1.5.3` → `1.6.0`). Some old releases shipped features as patches; don't copy that. A major version, or anything that drops a macOS version or removes a feature, needs the owner's decision.
- The tag is `v` plus `CFBundleShortVersionString`, for example `v1.5.4`. The release workflow creates it. Never push a `v*` tag by hand.

### When to release

Release a small version as soon as merged changes are worth one, such as a user-visible fix or a feature. Don't batch them for weeks. Docs-only or CI-only changes don't need a release on their own. A release needs a green CI run on `main`. `python3 scripts/prepare_release.py pending` prints how many CHANGELOG lines are waiting.

### How to release

Merging the release PR is the only step. Nobody tags, uploads or edits notes by hand.

1. Branch `release/vX.Y.Z` from the latest `origin/main` and run:

   ```sh
   python3 scripts/prepare_release.py prepare --bump patch   # or minor; major needs the owner's decision
   python3 scripts/prepare_release.py notes X.Y.Z            # read the notes that will be published
   ```

   `prepare` bumps the version and the build number and moves the `Unreleased` entries under `## vX.Y.Z - YYYY-MM-DD`. It refuses if either language has no entries. Fix unclear entries in CHANGELOG.md, because the notes come from there. Run `swift test` and `./scripts/bundle_app.sh`.
2. Open the PR with the title `Release X.Y.Z`. It may change only the version lines and CHANGELOG.md. Squash-merge it when CI and Merge checks are green.
3. When CI passes on `main` for that commit, [release.yml](.github/workflows/release.yml) builds it on a macOS runner, signs it with the pinned identity ([macos-signing.md](.github/macos-signing.md)) and checks the zip. It then creates a draft release `MonitorBlock vX.Y.Z` with the notes and both assets, downloads the assets again and compares them, creates the tag, and publishes the release as Latest. If a step fails, no release is public. Watch it with `gh run list --workflow release.yml`.
4. A last job opens a pull request in cliecy/homebrew-tap that updates `Casks/monitorblock.rb`. It needs the secret `TAP_TOKEN`. If the token is missing or refused, the run shows a warning with the version and SHA-256 to set by hand, and the release stays valid.

The release commit is the commit on `main` that introduced the current version. PRs merged after it wait for the next release.

**Retry.** A version counts as released only when its GitHub release is published. Every later passing CI run on `main` therefore retries a failed release. To retry at once, run `gh workflow run release.yml --ref main`. If CI failed on the release commit, re-run that CI run (`gh run rerun <run-id> --failed`); when it passes, the release continues. A leftover draft is replaced, and an existing tag is used if it points at the release commit. If the release commit itself is broken, or the tag points somewhere else, fix `main` and release the next patch version. Never move the tag.

**Dry run.** `gh workflow run release.yml --ref main -f dry_run=true` builds, signs and checks the current version, even if it is already released. It keeps the zip, its checksum and the notes as artifacts of the run and changes nothing else. Use it after changing the release workflow or the signing setup.

The jobs that sign or publish run in the GitHub environment `release`, which only `main` may use. They need the secrets `MACOS_RELEASE_P12` and `MACOS_RELEASE_PASSWORD`, and optionally `TAP_TOKEN`. If Actions can't run at all, ask the owner. Don't publish a release by hand.

To check a published release, without installing or running the app:

```sh
gh release view vX.Y.Z --json name,isDraft,isPrerelease,assets,body
mkdir -p /tmp/mb-release && gh release download vX.Y.Z -D /tmp/mb-release --clobber
(cd /tmp/mb-release && shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256)
```

### Release notes

`scripts/prepare_release.py notes` builds the notes from the version's CHANGELOG section, Simplified Chinese first and English second: the Chinese install text, `## 更新内容`, `## What's new`, `## 升级注意事项`, `## Upgrade notes` and the English install text. The upgrade notes are fixed text in the script (system requirements, self-signed and not notarized, permissions). Migrated settings, changed defaults and removed features belong in the CHANGELOG lines. When a system requirement or the signing changes, update the text in the script.

## CHANGELOG

[CHANGELOG.md](CHANGELOG.md) starts with an `Unreleased` section, and each version has a `### 更新内容` list and a `### What's new` list. Every merged PR that users would notice adds one bullet to both lists under `Unreleased`, in the PR itself. Write one bullet for each change a user can notice, saying what changed for them rather than how the code changed; leave out internal refactors, CI and docs. The bullets are published as the release notes. `prepare_release.py prepare` moves them under the new version.

## Issues and pull requests

Check open items regularly:

```sh
gh issue list --state open
gh pr list --state open
gh pr view <number> --comments
gh pr diff <number>
gh pr checks <number>
```

Reply in the language the person wrote in.

Triage:

- **Merge** an external PR that meets the bar below. Run `swift test` and `./scripts/bundle_app.sh` on it locally too (`gh pr checkout <number>`). Squash-merge with `gh pr merge <number> --squash`, which is how every PR here has been merged. Merge checks need its CHANGELOG bullets, so ask the author for them if they are missing. Then decide whether it is worth a release.
- **Ask the owner** about feature requests that change defaults or scope, anything about signing, notarization, permissions, licensing or the release process, and anything you are not sure about. Ask through your coordinator or in the issue, and wait before acting.
- **Reply** to questions, duplicates (link the original) and reports that need more information. For display and DDC problems, ask for the macOS version, the Mac model, the display model, how it is connected (direct, adapter, dock) and the MonitorBlock version. Don't ask for personal files. Close an issue only when the fix is released or the reporter confirms it.
- If a report is a real bug you can fix, fix it in a PR that references the issue, and tell the reporter which release contains the fix.

An external PR can be merged when all of these hold:

- CI and Merge checks are green, and it passes locally.
- The change is clear, focused and within the project's scope: a menu bar tool for display configuration and DDC/CI and audio control of displays.
- It doesn't touch LICENSE, `.github/` or `scripts/` (build, signing, version, release and PR checks). The owner makes such changes in their own PR.
- It doesn't bundle unrelated changes, build output or local settings.
- Logic changes in `MonitorBlockCore` come with tests, and persisted-state changes stay backward compatible.
- Display configuration keeps using `kCGConfigureForSession` and the safety rules in the README (never disable the last active display, restore the built-in display when all external displays are gone).

If a PR meets everything except a small fix, ask the author to make it. Don't push to their branch without asking. If it changes behaviour on real hardware, ask the owner to test it live before you merge.

### Merge checks

[pr-review.yml](.github/workflows/pr-review.yml) runs `scripts/pr_gate.py` from `main`, never from the PR, on every pull request. It checks only the rules that can be read from file names and changed lines, and it does not replace a review. It sets one label and one comment, and the `Merge checks` job passes only for `ready-to-merge`. Fork PRs get a read-only token, so their label and comment may be missing, but the job result still counts.

- `needs-changes`: `Sources/` or `Resources/` changed without a CHANGELOG bullet in both languages, build output is included, or the version in a release PR doesn't match its branch name.
- `needs-owner`: a maintainer's PR touches LICENSE, `.github/` or `scripts/`, or a release PR from `release/vX.Y.Z` changes more than the version lines and CHANGELOG.md. The owner accepts it with the label `owner-approved`. A new commit removes that label. Agents never add it themselves unless the owner says so.
- `blocked`: an external PR touches LICENSE, `.github/` or `scripts/`. No label overrides this.

The label `no-changelog` says that users cannot notice the change and skips only the CHANGELOG rule. Use it for refactors, tests and maintainer docs. Adding or removing either label runs the checks again.

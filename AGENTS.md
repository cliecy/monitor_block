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
- Never change the release mechanics (`.github/workflows/build-release.yml`, `scripts/bundle_app.sh` apart from the version lines) without asking the owner first.

## Project layout

- `Package.swift`: SwiftPM package, macOS 13+, swift-tools-version 5.9.
- `Sources/MonitorBlockCore/`: library with the logic and no UI. `DisplayManager` and `DisplayBackend` (CoreGraphics display configuration, always `kCGConfigureForSession`), `DDCController` (DDC/CI over I2C), `AudioManager` and `SoftwareVolumeEngine` (CoreAudio, Audio Process Tap), `StateStore` (persisted state), and small pure helpers such as `MenuBarPanelPlacement` and `StatusBarPresentation`.
- `Sources/MonitorBlockApp/`: the AppKit and SwiftUI app. `AppDelegate`, the status item and menu bar panel (`MenuBarPanelController`, `MenuBarPopoverView`), the main window (`MainAppWindow`) and `LaunchAtLoginManager`.
- `Tests/MonitorBlockCoreTests/`: tests for the Core library, written with Swift Testing (`@Test`, `@Suite`). They use mock backends and never touch real displays or audio devices. Test names are in Chinese; follow that.
- `scripts/bundle_app.sh`: builds the release binary and assembles `build/MonitorBlock.app`, including its `Info.plist`, then signs it ad-hoc.
- `Resources/`: app icon.
- `.github/workflows/build-release.yml`: the only CI workflow. It also publishes releases.

Persisted state lives in `~/Library/Application Support/MonitorBlock/state.json` (`StateStore`) and in `UserDefaults`. Users upgrade in place, so new fields in `state.json` must decode with `decodeIfPresent` and a default, and renamed keys need a migration, as `StatusItemPositionMigration` does for the status item position. Add a test for every migration.

Keep the logic that can be tested in `MonitorBlockCore` and test it there. The app target has no tests.

## Build, test and lint

Run these from the repository root. GitHub Actions minutes may run out, so run everything locally before you push. Don't rely on CI alone.

```sh
swift test                  # builds debug and runs all tests (46 tests at the time of writing, about 20 s)
./scripts/bundle_app.sh     # release build + build/MonitorBlock.app with ad-hoc signature (about 25 s)
plutil -lint build/MonitorBlock.app/Contents/Info.plist
```

These worked on macOS 27.2 with Apple Swift 6.4.4 on Apple Silicon. CI uses the `macos-15` runner with its default Xcode, which is older, so don't use APIs or language features newer than that toolchain without an availability check (v1.5.0 needed a follow-up fix for exactly this).

To reproduce the release packaging step of CI without publishing anything:

```sh
ditto -c -k --sequesterRsrc --keepParent build/MonitorBlock.app build/MonitorBlock-macos-arm64.zip
(cd build && shasum -a 256 MonitorBlock-macos-arm64.zip > MonitorBlock-macos-arm64.zip.sha256 && shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256)
```

These match what CI runs. The `.sha256` file records only the file name, so users can run `shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256` in their download folder. The `.sha256` assets of v1.5.3 and earlier record `build/MonitorBlock-macos-arm64.zip` instead; leave those assets as they are.

There is no Swift linter or formatter configured in this repository; don't add one in an unrelated PR. Lint the script and the workflow when you touch them (both pass today):

```sh
shellcheck scripts/bundle_app.sh
actionlint
```

`build/`, `.build/` and `.swiftpm/` are gitignored. Never commit build output.

Every PR needs `swift test` and `./scripts/bundle_app.sh` to pass locally. Put the commands you ran and their results in the PR description. If a change affects how the app behaves on real displays or audio devices, list the live checks the owner should do, because you can't run the app.

## CI

`build-release.yml` runs on pull requests to `main`, on pushes to `main`, on pushes of `v*` tags and on manual dispatch. It runs `swift test`, `./scripts/bundle_app.sh`, and packages the zip and its `.sha256`. On `v*` tags and manual runs it uploads them as the `MonitorBlock-macos-arm64` artifact; pushes to `main` and PRs only test and build. On a `v*` tag it first checks that the tag equals `v` plus `CFBundleShortVersionString` in `scripts/bundle_app.sh` and fails if not, and at the end it runs `gh release create`. It is the PR check, named `Build macOS App (Apple Silicon)`.

```sh
gh pr checks <number>
gh run list --limit 5
gh run view <run-id> --log-failed
```

If CI can't run because the Actions quota is used up, say so in the PR together with your local results, and tell the owner.

## Releases

### Version and semver

- The version lives only in `scripts/bundle_app.sh`, in the `Info.plist` heredoc. Bump `CFBundleShortVersionString` (for example `1.5.3` → `1.5.4`) and increment `CFBundleVersion` by one (for example `15` → `16`). Check that nothing else mentions the old version: `git grep -n "<old version>" -- ':!CHANGELOG.md'`.
- Bug fixes get a patch release (`1.5.3` → `1.5.4`). New user-facing features get a minor release (`1.5.3` → `1.6.0`). Some old releases shipped features as patches; don't copy that. A major version, or anything that drops a macOS version or removes a feature, needs the owner's decision.
- The tag is `v` plus `CFBundleShortVersionString`, for example `v1.5.4`. The tagged commit must contain that version in `scripts/bundle_app.sh`. The workflow fails on a tag that doesn't match, before it publishes anything; check it yourself before tagging anyway.

### When to release

Release a small version as soon as merged changes are worth one, such as a user-visible fix or a feature. Don't batch them for weeks. Docs-only or CI-only changes don't need a release on their own. A release needs a green CI run on `main` or, if Actions can't run, a passing local `swift test` and `./scripts/bundle_app.sh` on the commit you tag.

### How to release

Pushing a `v*` tag publishes the release. The workflow builds, tests, packages, and creates the GitHub release `MonitorBlock vX.Y.Z` with two assets, `MonitorBlock-macos-arm64.zip` and `MonitorBlock-macos-arm64.zip.sha256`. Its generated notes contain only the one-line install text, so you always replace the notes by hand afterwards. Write `${TAG}`, not `$TAG`, when a variable is followed by Chinese text in the workflow: before v1.5.4, `$TAG。` made the runner's bash drop the tag and garble the next character.

1. Open a release PR from the latest `origin/main`, for example `release/vX.Y.Z`. In it, bump the version in `scripts/bundle_app.sh` and move the CHANGELOG `Unreleased` entries under a new `## vX.Y.Z - YYYY-MM-DD` heading, leaving an empty `Unreleased` section. Run `swift test` and `./scripts/bundle_app.sh`, check `plutil -extract CFBundleShortVersionString raw build/MonitorBlock.app/Contents/Info.plist`, and squash-merge the PR once its check is green.
2. Tag the merge commit and push only that tag:

   ```sh
   git fetch origin
   git show origin/main:scripts/bundle_app.sh | grep -A1 CFBundleShortVersionString   # must show X.Y.Z
   git tag vX.Y.Z origin/main
   git push origin vX.Y.Z
   ```

3. Watch the tag's run until it passes: `gh run list --branch vX.Y.Z --limit 1`, then `gh run watch <run-id> --exit-status`. If it fails before the release step, fix the cause on `main` and release the next patch version instead of moving the tag.
4. Write the release notes (below) to a file outside the repository and apply them: `gh release edit vX.Y.Z --notes-file <notes.md>`.
5. Check the result. Don't install or run the app.

   ```sh
   gh release view vX.Y.Z --json name,isDraft,isPrerelease,assets,body
   mkdir -p /tmp/mb-release && gh release download vX.Y.Z -D /tmp/mb-release --clobber
   (cd /tmp/mb-release && shasum -a 256 -c MonitorBlock-macos-arm64.zip.sha256)
   (cd /tmp/mb-release && rm -rf MonitorBlock.app && ditto -x -k MonitorBlock-macos-arm64.zip . && plutil -extract CFBundleShortVersionString raw MonitorBlock.app/Contents/Info.plist)
   ```

   The release must be marked Latest, not a draft or prerelease, have both assets, show the right version inside the zip, and have the full notes.

If Actions can't run at all, ask the owner before you publish a release by hand. If they agree, build and package on the tagged commit with the commands in "Build, test and lint" (including the packaging commands), then run `gh release create vX.Y.Z build/MonitorBlock-macos-arm64.zip build/MonitorBlock-macos-arm64.zip.sha256 --title "MonitorBlock vX.Y.Z" --notes-file <notes.md>`. Keep the same asset names.

### Release notes

Write the notes from the version's CHANGELOG section. Follow the format of the v1.5.3 release (`gh release view v1.5.3`), which has Simplified Chinese first and English second:

1. The one-line install text in Chinese, as in v1.5.3, with the right version.
2. `## 更新内容`, then `## What's new`: one bullet for each change a user can notice, saying what changed for them rather than how the code changed. Leave out internal refactors, CI and docs.
3. `## 升级注意事项`, then `## Upgrade notes`. Always say that the app is ad-hoc signed and not notarized, so the first launch of a new version may need right-click → Open or System Settings → Privacy & Security, and macOS may ask again for the audio capture permission used by the software volume. Also mention migrated settings, changed defaults, removed features and macOS version requirements (the app needs macOS 13; software volume needs macOS 14.2).
4. The English install text, as in v1.5.3.

## CHANGELOG

[CHANGELOG.md](CHANGELOG.md) starts with an `Unreleased` section, and each version has a `### 更新内容` list and a `### What's new` list. Every merged PR that users would notice adds one bullet to both lists under `Unreleased`, in the PR itself. If an external PR lacks it, add it when you merge. When you release, build the release notes from the `Unreleased` section, then rename it to the version as described above.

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

- **Merge** an external PR that meets the bar below. Run `swift test` and `./scripts/bundle_app.sh` on it locally too (`gh pr checkout <number>`). Squash-merge with `gh pr merge <number> --squash`, which is how every PR here has been merged, and add its CHANGELOG bullet if the author didn't. Then decide whether it is worth a release.
- **Ask the owner** about feature requests that change defaults or scope, anything about signing, notarization, permissions, licensing or the release process, and anything you are not sure about. Ask through your coordinator or in the issue, and wait before acting.
- **Reply** to questions, duplicates (link the original) and reports that need more information. For display and DDC problems, ask for the macOS version, the Mac model, the display model, how it is connected (direct, adapter, dock) and the MonitorBlock version. Don't ask for personal files. Close an issue only when the fix is released or the reporter confirms it.
- If a report is a real bug you can fix, fix it in a PR that references the issue, and tell the reporter which release contains the fix.

An external PR can be merged when all of these hold:

- CI is green, and it passes locally.
- The change is clear, focused and within the project's scope: a menu bar tool for display configuration and DDC/CI and audio control of displays.
- It doesn't touch LICENSE, `.github/workflows/`, the release parts of `scripts/bundle_app.sh` (bundle identifier, signing, packaging) or the version number.
- It doesn't bundle unrelated changes, build output or local settings.
- Logic changes in `MonitorBlockCore` come with tests, and persisted-state changes stay backward compatible.
- Display configuration keeps using `kCGConfigureForSession` and the safety rules in the README (never disable the last active display, restore the built-in display when all external displays are gone).

If a PR meets everything except a small fix, ask the author to make it. Don't push to their branch without asking. If it changes behaviour on real hardware, ask the owner to test it live before you merge.

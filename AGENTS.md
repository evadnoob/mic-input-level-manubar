# Agent instructions for mic-input-level-manubar

This repository is public at https://github.com/evadnoob/mic-input-level-manubar. Everything committed, every
pull request, and every release is visible to anyone. The repository name keeps the spelling "manubar"; do not
rename it.

## Git workflow

This repository uses one long-lived development branch. Do not create feature branches or feature worktrees.
These rules replace the global "create a worktree per branch" rule for this repository only.

- Development branch: `evadnoob/feat/development`.
- Development worktree: `.worktrees/evadnoob-feat-development`.
- Do all work in the development worktree. Commit and push there.
- Do not commit directly to `main`. The repository root checkout stays on `main` and is used only to fast-forward from `origin/main`.
- To ship changes, open a pull request from `evadnoob/feat/development` into `main`, then squash-merge it.
- After a pull request is squash-merged, reset the development branch onto `origin/main` so old commits do not show as ahead:
  1. Run `git fetch`.
  2. If the development worktree has uncommitted changes, stash them.
  3. Run `git reset --hard origin/main`, then `git push --force-with-lease`.
  4. If you stashed changes, run `git stash pop`.
- If the development branch has commits that are not in the merged pull request, rebase them onto `origin/main` instead of resetting.

## Commits and pull requests

These rules replace the global "follow-up commits have no prefix" rule for this repository.

- Every commit subject uses a Conventional Commits prefix: `feat:`, `fix:`, `docs:`, `test:`, `ci:`, `build:`. No exceptions for follow-up commits.
- Do not use `chore:` unless the user asks for it. Use `fix:` instead.
- Every pull request title uses a Conventional Commits prefix. The squash-merge commit on `main` uses the pull request title, so `main` history stays conventional.
- Release notes are grouped by prefix, so pick the prefix that describes the user-visible effect.
- Commit author must be `David Boon <david.boon@gmail.com>`. Before the first commit in a session, check `git config user.email`. If it is not `david.boon@gmail.com`, run `git config user.email david.boon@gmail.com` in this repository. Never commit with an `outreach.io` address.
- Before pushing, run `git log --format='%h %ae %s' origin/main..HEAD` and confirm every commit has the gmail address and a prefix.
- Never commit secrets, tokens, local paths under `/Users/`, or personal data. If unsure, run `gitleaks detect` before pushing.

## User interface

- The menu bar item opens a control panel, not an `NSMenu`. The panel copies the look of the Simple Clipboard History
  control panel in `~/Projects/simple-clipboard` (`SettingsPanelView.swift`, `PanelControls.swift`,
  `InterfaceStyle.swift`, screenshot `docs/screenshots/control-panel.png`).
- Keep the same structure: a header with icon, title, live meter and status line; gray section bars with bold titles;
  rows with a label on the left and a native popup button on the right; native checkboxes; and a footer of centered
  icon links separated by dividers (Sound Settings, Quit).
- Files copied from Simple Clipboard History are marked "Copied from Simple Clipboard History" at the top
  (`Sources/MicLevel/Panel/`). Change them only to stay in sync with Simple Clipboard, or to remove parts MicLevel does not use.
- If Simple Clipboard changes its panel style, copy the change here instead of inventing a different style.
- Do not add a main window, a preferences window, or a settings file. Settings live in the panel and in user defaults.
- The menu bar item has a fixed width in every state, so it never shifts other menu bar items.
- After a user interface change, build, run, and take a screenshot of the open panel before reporting it done:
  1. Run `pkill -x MicLevel`, then `open build/MicLevel.app --args --show-panel`. With `--show-panel` the panel opens
     after 3 seconds and stays open until Esc.
  2. Find the panel window id with `CGWindowListCopyWindowInfo` (owner name `MicLevel`, width 390).
  3. Run `screencapture -x -o -l <window id> .agent-workspace/panel.png` with an absolute path.

## Build and run

- Run `./build.sh` in the development worktree. It writes `build/MicLevel.app`.
- To restart the app, run `pkill -x MicLevel`, then `open build/MicLevel.app` from the development worktree.
- A new build can ask for microphone access again.
- Keep scratch files in `.agent-workspace/` at the repository root. It is ignored by git.
- If the meter shows no input with the lid closed, the default input is probably the built-in microphone, which macOS
  turns off in clamshell mode. Check `ioreg -r -k AppleClamshellState -d 4` before debugging the code.

## Releases

- The app is not code signed with a Developer ID and is not notarized. Do not add signing or notarization unless the user asks.
- The version lives in `Resources/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`).
- Release steps, in order:
  1. In a pull request, change the version in `Resources/Info.plist`. Title: `build: Release <version>`.
  2. After it merges, tag `main` with `v<version>` and push the tag. The `release` workflow builds a universal app and
     publishes `MicLevel-<version>.zip` and its `.sha256` to a GitHub release.
  3. Wait for the workflow to succeed: `gh run watch`.
  4. Run `scripts/update-cask.sh <version>` to update the Homebrew cask.
  5. Verify: `brew update && brew upgrade --cask miclevel` (or `brew install --cask evadnoob/tap/miclevel`), then launch the app.
- Do not delete or retag a published release. If a release is broken, publish a new patch version.

## Homebrew

- The tap is the public repository https://github.com/evadnoob/homebrew-tap, cask `Casks/miclevel.rb`.
- Users install with `brew install --cask evadnoob/tap/miclevel`.
- The cask removes the quarantine attribute in `postflight_steps`, because the app is not notarized. Keep that block.
- Homebrew 7 does not allow `postflight` in casks, and step arguments cannot use `appdir`. The step runs `xattr` with
  `chdir: "{{appdir}}"` and a relative app path. After changing the cask, run `brew style --cask evadnoob/tap/miclevel`
  and `brew audit --cask --strict --online evadnoob/tap/miclevel`.
- Users install from a non-official tap, which Homebrew must trust. The fully qualified `brew install --cask
  evadnoob/tap/miclevel` trusts only that cask, so keep the README install command fully qualified.
- Update the cask only with `scripts/update-cask.sh`, which takes the sha256 from the published release. Do not edit the
  version or sha256 by hand.
- Commits to the tap also use Conventional Commits and the gmail author address.

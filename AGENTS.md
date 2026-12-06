# Agent instructions for mic-input-level-manubar

## Git workflow

This repository uses one long-lived development branch. Do not create feature branches or feature worktrees.
These rules replace the global "create a worktree per branch" rule for this repository only.

- Development branch: `evadnoob/feat/development`.
- Development worktree: `.worktrees/evadnoob-feat-development`.
- Do all work in the development worktree. Commit and push there.
- Do not commit directly to `main`. The repository root checkout stays on `main` and is used only to fast-forward from `origin/main`.
- To ship changes, open a pull request from `evadnoob/feat/development` into `main`. The pull request title uses a Conventional Commits prefix.
- After a pull request is squash-merged, reset the development branch onto `origin/main` so old commits do not show as ahead:
  1. Run `git fetch`.
  2. If the development worktree has uncommitted changes, stash them.
  3. Run `git reset --hard origin/main`, then `git push --force-with-lease`.
  4. If you stashed changes, run `git stash pop`.
- If the development branch has commits that are not in the merged pull request, rebase them onto `origin/main` instead of resetting.

## Build and run

- Run `./build.sh` in the development worktree. It writes `build/MicLevel.app`.
- To restart the app, run `pkill -x MicLevel`, then `open build/MicLevel.app` from the development worktree.
- A new build can ask for microphone access again.
- Keep scratch files in `.agent-workspace/` at the repository root. It is ignored by git.

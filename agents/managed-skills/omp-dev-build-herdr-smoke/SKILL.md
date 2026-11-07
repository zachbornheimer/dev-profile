---
name: omp-dev-build-herdr-smoke
description: Smoke-test an oh-my-pi source worktree (extension or session changes) in a herdr pane without building Rust natives.
---

# Smoke-testing an omp source worktree in herdr

1. Natives: a worktree has no `packages/natives/native/pi_natives.darwin-arm64.node`. Copy a prebuilt one from `~/.bun/install/cache/@oh-my-pi/pi-natives-darwin-arm64@<ver>@@@1/` (gitignored, no Rust build needed).
2. Isolate config: `PI_CODING_AGENT_DIR=/tmp/omp-<x>` with an `extensions/` dir of probe extensions. Never touch `~/.omp/agent`.
3. Startup hang: in this repo `loadRuntimeIdentity` (src/session/runtime-identity.ts, native `diffText`) can hang forever. For smoke only, add a temporary early `return null` in `findSourceCheckout` behind an env var, and `git checkout` the file afterwards.
4. Pane: `herdr pane split --current --direction right --cwd <worktree> --no-focus`, then `herdr pane run <id> "<cmd>"`. `pane run` may not submit: follow with `herdr pane send-keys <id> Enter`. If the pane shows raw `^[[200~` paste text, close it and open a fresh pane; do not retry in it.
5. Drive: `herdr pane send-text` the slash command, `send-keys Enter`, then `herdr pane wait-output --regex '<unique notify text>'`. Regex must not match the typed command itself. Notifications are ephemeral; re-probe rather than scrollback-grep.
6. Probes for extension hot reload: edit file, add a syntax-error file, `/reload-plugins`, re-run the command (new text), run a bystander command, delete the file and reload (command becomes a plain prompt: interrupt it).
7. Cleanup: close pane, kill `src/cli.ts`, `rm -rf` the temp agent dir, confirm `git status` clean.
8. Avoid `sleep`; use `wait` arms. Stale timer wakes may fire later; ignore them.
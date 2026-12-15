#!/usr/bin/env bash
# One worktree's ignored files must not abort the whole prune plan: `wt done`
# prunes per-tree, retains the tree that holds ignored data, and still exits 0.
# `wt retire` (DONE_DROP=1) trashes the whole clone, so it stays all-or-nothing.
set -euo pipefail
source "$(dirname "$0")/done-support.sh"
repo=${repo:-}
origin=${origin:-}
work=${work:?fixture workspace missing}
root=${root:?fixture source root missing}

setup_clone prune-ignored
# A shared ignore rule stands in for build output such as .venv/ or .next/.
printf 'private.bin\n' >"$repo/.git/info/exclude"
git -C "$repo" worktree add -q -b ignored-topic "$work/ignored-topic"
git -C "$repo" worktree add -q -b clean-topic "$work/clean-topic"
printf 'private bytes\n' >"$work/ignored-topic/private.bin"

run_done 'done' --no-pr >"$work/prune-ignored.out" 2>&1 || fail "per-tree prune: $(cat "$work/prune-ignored.out")"
[[ ! -d "$work/clean-topic" ]] || fail 'clean merged worktree must be pruned even when a sibling holds ignored files'
[[ -d "$work/ignored-topic" ]] || fail 'worktree with ignored files must be retained'
[[ "$(cat "$work/ignored-topic/private.bin")" == 'private bytes' ]] || fail 'retained worktree lost ignored data'
grep -q 'retained worktree' "$work/prune-ignored.out" || fail 'run must report the retained tree'
grep -q 'ignored-topic' "$work/prune-ignored.out" || fail 'retained-tree report must name the ignored worktree'

# retire trashes the whole clone, so any ignored files anywhere still refuse the run.
setup_clone prune-ignored-retire
printf 'private.bin\n' >"$repo/.git/info/exclude"
git -C "$repo" worktree add -q -b retire-ignored-topic "$work/retire-ignored-topic"
printf 'private bytes\n' >"$work/retire-ignored-topic/private.bin"
# shellcheck disable=SC2154 # fixture_owner is assigned by done-support.sh
if run_done retire --no-pr --owner "$fixture_owner" >"$work/retire-ignored.out" 2>&1; then fail 'retire must still refuse when any worktree holds ignored files'; fi
[[ -d "$repo" && -d "$work/retire-ignored-topic" ]] || fail 'refused retire must not remove work'

echo 'prune ignored fixture ok (per-tree prune, strict retire)'

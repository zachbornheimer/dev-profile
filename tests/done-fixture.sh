#!/usr/bin/env bash
# Behavior at the real native wt CLI boundary, with signed Git commits/hooks.
set -euo pipefail
source "$(dirname "$0")/done-support.sh"
repo=${repo:-}
origin=${origin:-}
work=${work:?fixture workspace missing}
root=${root:?fixture source root missing}

setup_clone keep
printf 'dirty\n' >"$repo/base.txt"
printf 'untracked\n' >"$repo/new file.txt"
run_done 'done' --no-pr --no-prune >"$work/keep.out" 2>&1 || fail "plain done: $(cat "$work/keep.out")"
[[ -d "$repo" ]] || fail 'plain done must retain clone'
[[ "$(git -C "$origin" show wip:base.txt)" == dirty ]] || fail 'tracked edit not published'
[[ "$(git -C "$origin" show 'wip:new file.txt')" == untracked ]] || fail 'untracked file not published'
[[ "$(git -C "$repo" branch --show-current)" == main ]] || fail 'primary must stay on main'
git -C "$origin" cat-file -p wip | grep -q '^gpgsig' || fail 'snapshot must keep authoritative signing'
git -C "$repo" verify-commit wip >/dev/null 2>&1 || fail 'snapshot signature must verify'

setup_clone hooks
printf 'retained\n' >"$repo/local.txt"
mkdir -p "$repo/.git/hooks"
cat >"$repo/.git/hooks/pre-commit" <<'HOOK'
#!/usr/bin/env sh
exit 1
HOOK
chmod +x "$repo/.git/hooks/pre-commit"
# A repository hook supplements global scanner hooks; it does not disable them.
if run_done retire --no-pr --owner "$fixture_owner" >"$work/hooks.out" 2>&1; then fail 'failed commit hook must stop retirement'; fi
[[ -d "$repo" && "$(cat "$repo/local.txt")" == retained ]] || fail 'failed hook must retain dirty file'

setup_clone pushhook
git -C "$repo" switch -q -c feature
commit_file "$repo" tip.txt original
tip=$(git -C "$repo" rev-parse HEAD)
mkdir -p "$repo/.git/hooks"
printf '#!/bin/sh\nexit 1\n' >"$repo/.git/hooks/pre-push"
chmod +x "$repo/.git/hooks/pre-push"
if run_done drop --no-pr --owner "$fixture_owner" >"$work/pushhook.out" 2>&1; then fail 'failed push hook must stop drop'; fi
[[ -d "$repo" ]] || fail 'failed push hook lost clone'
[[ "$(git -C "$repo" rev-parse feature)" == "$tip" ]] || fail 'failed push hook lost branch'
[[ -z "$(git -C "$origin" for-each-ref refs/heads/feature)" ]] || fail 'push hook was bypassed'

setup_clone remote-reject
git -C "$repo" switch -q -c feature
commit_file "$repo" retained.txt retained
printf '#!/bin/sh\nexit 1\n' >"$origin/hooks/pre-receive"
chmod +x "$origin/hooks/pre-receive"
if run_done retire --no-pr --owner "$fixture_owner" >"$work/remote-reject.out" 2>&1; then fail 'rejected push must stop retirement'; fi
[[ -f "$repo/retained.txt" ]] || fail 'remote rejection lost work'

setup_clone detached
git -C "$repo" switch -q --detach
commit_file "$repo" detached.txt detached
detached=$(git -C "$repo" rev-parse HEAD)
run_done 'done' --no-pr --no-prune >"$work/detached.out" 2>&1 || fail "detached HEAD: $(cat "$work/detached.out")"
[[ -n "$(git -C "$origin" for-each-ref --contains "$detached" refs/heads)" ]] || fail 'detached tip not published'

setup_clone stashclash
printf 'stashed\n' >"$repo/base.txt"
printf 'stash-untracked\n' >"$repo/stash-only.txt"
git -C "$repo" stash push -u -q
git -C "$repo" switch -q -c advance
commit_file "$repo" base.txt advanced
git -C "$repo" switch -q main
git -C "$repo" merge --ff-only -q advance
git -C "$origin" fetch -q "$repo" main:main
git -C "$repo" branch wip/topic
run_done retire --no-pr --owner "$fixture_owner" >"$work/stash.out" 2>&1 || fail "conflicting stash: $(cat "$work/stash.out")"
[[ ! -d "$repo" ]] || fail 'retire did not trash stash clone'
[[ "$(git -C "$origin" show wip-2:base.txt)" == stashed ]] || fail 'conflicting stash snapshot lost'
[[ "$(git -C "$origin" show wip-2:stash-only.txt)" == stash-untracked ]] || fail 'stash untracked file lost'
git -C "$origin" cat-file -p wip-2 | grep -q '^gpgsig' || fail 'stash snapshot unsigned'
git -C "$TRASH_DIR/stashclash" verify-commit wip-2 >/dev/null 2>&1 || fail 'stash snapshot signature must verify'

setup_clone conflict
git -C "$repo" switch -q -c feature
commit_file "$repo" base.txt remote-version
git -C "$origin" fetch -q "$repo" feature:feature
git -C "$repo" reset --hard -q main
commit_file "$repo" base.txt local-version
local_tip=$(git -C "$repo" rev-parse feature)
run_done 'done' --no-pr --no-prune >"$work/conflict.out" 2>&1 || fail "diverged branch: $(cat "$work/conflict.out")"
[[ "$(git -C "$origin" show feature:base.txt)" == remote-version ]] || fail 'remote overwritten'
[[ "$(git -C "$origin" rev-parse backup/conflicts/conflict/feature)" == "$local_tip" ]] || fail 'conflict backup missing'
commit_file "$repo" extra.txt later
run_done 'done' --no-pr --no-prune >"$work/conflict2.out" 2>&1 || fail "second diverged snapshot: $(cat "$work/conflict2.out")"
[[ "$(git -C "$origin" rev-parse backup/conflicts/conflict/feature)" == "$local_tip" ]] || fail 'prior conflict backup overwritten'

# An unfinished merge (the shape a fork-resolve scratch tree is left in) must be snapshotted, not refused.
setup_clone midmerge
git -C "$repo" switch -q -c scratch
commit_file "$repo" base.txt scratch-side
git -C "$repo" switch -q main
commit_file "$repo" base.txt main-side
git -C "$repo" switch -q scratch
if git -C "$repo" merge main >/dev/null 2>&1; then fail 'midmerge fixture did not conflict'; fi
[[ -e "$repo/.git/MERGE_HEAD" ]] || fail 'midmerge fixture has no merge in progress'
if run_done 'done' --no-commit --no-pr --no-prune >"$work/midmerge-nocommit.out" 2>&1; then fail 'unfinished merge must be refused under --no-commit'; fi
[[ -e "$repo/.git/MERGE_HEAD" ]] || fail 'refused done must leave the merge untouched'
run_done 'done' --no-pr --no-prune >"$work/midmerge.out" 2>&1 || fail "unfinished merge: $(cat "$work/midmerge.out")"
[[ ! -e "$repo/.git/MERGE_HEAD" ]] || fail 'merge must be concluded as a snapshot'
[[ "$(git -C "$repo" rev-list --parents -n1 scratch | wc -w)" == 3 ]] || fail 'snapshot must keep both merge parents'
snapshot=backup/conflicts/midmerge/scratch
[[ "$(git -C "$origin" rev-parse "$snapshot")" == "$(git -C "$repo" rev-parse scratch)" ]] || fail 'snapshot not published'
git -C "$origin" merge-base --is-ancestor "$(git -C "$repo" rev-parse main)" "$snapshot" || fail 'main side lost from published snapshot'
git -C "$origin" show "$snapshot:base.txt" | grep -q '<<<<<<<' || fail 'conflicted bytes not preserved'

# A detached HEAD mid-merge (an interrupted fork-resolve tree) cannot `git switch -c` until the merge is concluded.
setup_clone detachedmerge
git -C "$repo" switch -q -c scratch
commit_file "$repo" base.txt scratch-side
git -C "$repo" switch -q main
commit_file "$repo" base.txt main-side
git -C "$repo" switch -q --detach scratch
if git -C "$repo" merge main >/dev/null 2>&1; then fail 'detachedmerge fixture did not conflict'; fi
run_done 'done' --no-pr --no-prune >"$work/detachedmerge.out" 2>&1 || fail "detached unfinished merge: $(cat "$work/detachedmerge.out")"
[[ ! -e "$repo/.git/MERGE_HEAD" ]] || fail 'detached merge must be concluded as a snapshot'
git -C "$origin" for-each-ref --format='%(refname)' 'refs/heads/detached-*' | grep -q . || fail 'detached snapshot not published under a detached-* branch'

setup_clone linked
git -C "$repo" worktree add -q -b topic "$work/linked-topic"
printf 'linked\n' >"$work/linked-topic/linked.txt"
git -C "$repo" worktree lock "$work/linked-topic"
run_done 'done' --no-pr >"$work/linked-keep.out" 2>&1 || fail "locked worktree: $(cat "$work/linked-keep.out")"
[[ -d "$work/linked-topic" ]] || fail 'plain done removed locked worktree'
run_done drop --no-pr --owner "$fixture_owner" >"$work/linked-drop.out" 2>&1 || fail "explicit locked drop: $(cat "$work/linked-drop.out")"
[[ ! -d "$repo" && ! -d "$work/linked-topic" ]] || fail 'explicit drop must remove linked worktree and trash primary'
[[ "$(git -C "$origin" show topic:linked.txt)" == linked ]] || fail 'linked work not preserved'

setup_clone size
head -c 1048577 /dev/zero >"$repo/large.bin"
if DEV_PROFILE_SYNC_MAX_FILE_MB=1 run_done retire --no-pr --owner "$fixture_owner" >"$work/size.out" 2>&1; then fail 'size gate must stop retirement'; fi
[[ -f "$repo/large.bin" ]] || fail 'size refusal lost file'

setup_clone nested
git init -q "$repo/child"
if run_done drop --no-pr --owner "$fixture_owner" >"$work/nested.out" 2>&1; then fail 'nested repo must stop retirement'; fi
[[ -d "$repo/child/.git" ]] || fail 'nested refusal lost repository'

setup_clone dry
printf 'unchanged\n' >"$repo/dry.txt"
before=$(git -C "$repo" status --porcelain)
run_done 'done' -- --drop --dry-run --owner "$fixture_owner" >"$work/dry.out" 2>&1 || fail "dry run: $(cat "$work/dry.out")"
[[ -d "$repo" && "$(git -C "$repo" status --porcelain)" == "$before" ]] || fail 'dry run changed work'

setup_clone no-push
printf 'retained\n' >"$repo/local.txt"
if run_done retire --no-push --no-pr --owner "$fixture_owner" >"$work/no-push.out" 2>&1; then fail 'unpublished tips must stop retirement'; fi
[[ -d "$repo" ]] || fail '--no-push lost clone'

setup_clone staged
printf 'staged\n' >"$repo/staged.txt"
git -C "$repo" add staged.txt
rm "$repo/base.txt"
run_done 'done' --no-pr --no-prune >"$work/staged.out" 2>&1 || fail "staged/deletion: $(cat "$work/staged.out")"
[[ "$(git -C "$origin" show wip:staged.txt)" == staged ]] || fail 'staged bytes missing'
if git -C "$origin" cat-file -e wip:base.txt 2>/dev/null; then fail 'intentional deletion resurrected'; fi

setup_clone branch-only
git -C "$repo" switch -q -c orphan-work
commit_file "$repo" branch.txt branch-only
branch_tip=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" switch -q main
run_done 'done' --no-pr --no-prune >"$work/branch-only.out" 2>&1 || fail "branch-only: $(cat "$work/branch-only.out")"
[[ "$(git -C "$origin" rev-parse orphan-work)" == "$branch_tip" ]] || fail 'branch without worktree missing'

setup_clone secondary
secondary="$work/secondary-backup.git"
git init -q --bare "$secondary"
git -C "$repo" switch -q -c local-only
commit_file "$repo" secondary.txt secondary
secondary_tip=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" remote add backup "$secondary"
git -C "$secondary" fetch -q "$repo" local-only:local-only
git -C "$repo" fetch -q backup
if run_done retire --no-push --no-pr --owner "$fixture_owner" >"$work/secondary.out" 2>&1; then fail 'secondary remote cannot authorize retirement'; fi
[[ -d "$repo" && "$(git -C "$repo" rev-parse local-only)" == "$secondary_tip" ]] || fail 'origin containment refusal lost branch'

setup_clone multi-stash
printf 'first\n' >"$repo/base.txt"
printf 'first-only\n' >"$repo/first.txt"
git -C "$repo" stash push -u -q
printf 'second\n' >"$repo/base.txt"
printf 'second-only\n' >"$repo/second.txt"
git -C "$repo" stash push -u -q
git -C "$origin" fetch -q "$repo" main:refs/heads/wip/remote
run_done 'done' --no-pr --no-prune >"$work/multi-stash.out" 2>&1 || fail "multiple stashes: $(cat "$work/multi-stash.out")"
[[ "$(git -C "$origin" show wip-2:base.txt)" == second ]] || fail 'latest stash conflict bytes missing'
[[ "$(git -C "$origin" show wip-2:second.txt)" == second-only ]] || fail 'latest stash untracked missing'
[[ "$(git -C "$origin" show wip-3:base.txt)" == first ]] || fail 'older stash conflict bytes missing'
[[ "$(git -C "$origin" show wip-3:first.txt)" == first-only ]] || fail 'older stash untracked missing'
[[ -z "$(git -C "$repo" stash list)" ]] || fail 'published stashes were not cleared'

setup_clone ignored
git -C "$repo" worktree add -q -b ignored-topic "$work/ignored-topic"
printf 'private.bin\n' >"$repo/.git/info/exclude"
printf 'private bytes\n' >"$work/ignored-topic/private.bin"
run_done 'done' --no-pr >"$work/ignored-keep.out" 2>&1 || fail "ignored keep: $(cat "$work/ignored-keep.out")"
[[ "$(cat "$work/ignored-topic/private.bin")" == 'private bytes' ]] || fail 'plain prune discarded ignored data'
if run_done retire --no-pr --owner "$fixture_owner" >"$work/ignored-drop.out" 2>&1; then fail 'retirement must reject unpreserved linked ignored data'; fi
[[ -d "$repo" && "$(cat "$work/ignored-topic/private.bin")" == 'private bytes' ]] || fail 'retirement lost linked ignored data'

setup_clone submodule
mkdir -p "$repo/.git/modules/absent"
if run_done retire --no-pr --owner "$fixture_owner" >"$work/submodule.out" 2>&1; then fail 'submodule object store must block retirement'; fi
[[ -d "$repo/.git/modules/absent" ]] || fail 'submodule metadata removed'

# Git creates an empty modules/ itself for any repo that declares submodules; plain done must not fail over it.
setup_clone empty-modules
mkdir -p "$repo/.git/modules"
git -C "$repo" worktree add -q -b empty-modules-topic "$work/empty-modules-topic"
run_done 'done' --no-pr >"$work/empty-modules.out" 2>&1 || fail "empty modules/ must not block plain done: $(cat "$work/empty-modules.out")"

setup_clone aggregate
git -C "$repo" worktree add -q -b reject "$work/aggregate-reject"
printf 'reject\n' >"$work/aggregate-reject/secret.txt"
mkdir -p "$repo/.git/hooks"
printf '#!/bin/sh\ncase "$PWD" in *aggregate-reject) exit 1 ;; esac\n' >"$repo/.git/hooks/pre-commit"
chmod +x "$repo/.git/hooks/pre-commit"
if run_done drop --no-pr --owner "$fixture_owner" >"$work/aggregate.out" 2>&1; then fail 'for-each failure must stop before removal'; fi
[[ -d "$repo" && "$(cat "$work/aggregate-reject/secret.txt")" == reject ]] || fail 'aggregate failure removed worktree'

setup_clone late-write
git -C "$repo" worktree add -q -b late-topic "$work/late-topic"
commit_file "$work/late-topic" late.txt original
cat >>"$WORKTRUNK_CONFIG_PATH" <<'TOML'
[pre-remove]
late-write = 'printf "late bytes\n" > late-arrival.txt'
TOML
if run_done drop --no-pr --owner "$fixture_owner" >"$work/late-write.out" 2>&1; then fail 'pre-remove new work must stop removal'; fi
[[ -d "$repo" && "$(cat "$work/late-topic/late-arrival.txt")" == 'late bytes' ]] || fail 'late hook write lost'
# Restore the fixture config by removing only our appended test hook (Python fixture utility, not production hook bypass).
python3 - "$WORKTRUNK_CONFIG_PATH" <<'PY'
import sys
p=sys.argv[1]
s=open(p).read()
s=s[:s.rindex('[pre-remove]')]
open(p,'w').write(s)
PY

# Project hooks run after user hooks; the final native hook must guard both.
for operation in 'done' drop; do
	setup_clone "ignored-hook-$operation"
	git -C "$repo" worktree add -q -b hook-topic "$work/ignored-hook-$operation-topic"
	printf 'hook-private.bin\n' >>"$repo/.git/info/exclude"
	mkdir -p "$work/ignored-hook-$operation-topic/.config"
	cat >"$work/ignored-hook-$operation-topic/.config/wt.toml" <<'TOML'
[pre-remove]
write-private = 'printf "hook private bytes\n" > hook-private.bin'
TOML
	git -C "$work/ignored-hook-$operation-topic" add .config/wt.toml
	git -C "$work/ignored-hook-$operation-topic" commit -q -m 'test: configure ignored hook writer'
	git -C "$repo" merge --ff-only -q hook-topic
	git -C "$origin" fetch -q "$repo" main:main
	# Clear only the fixture isolation override so the actual per-tree project config loads.
	if (
		unset WORKTRUNK_PROJECT_CONFIG_PATH
		run_done "$operation" --no-pr --owner "$fixture_owner"
	) >"$work/ignored-hook-$operation.out" 2>&1; then
		fail 'late ignored write must stop removal'
	fi
	[[ -d "$repo" && "$(cat "$work/ignored-hook-$operation-topic/hook-private.bin")" == 'hook private bytes' ]] || fail 'late ignored project hook lost bytes'
done

setup_clone missing
git -C "$repo" worktree add -q -b missing-topic "$work/missing-topic"
printf 'staged recovery\n' >"$work/missing-topic/staged.txt"
git -C "$work/missing-topic" add staged.txt
mv "$work/missing-topic" "$work/missing-recovery"
if run_done retire --no-pr --owner "$fixture_owner" >"$work/missing.out" 2>&1; then fail 'missing worktree must stop retirement before pruning metadata'; fi
[[ -d "$repo/.git/worktrees/missing-topic" && "$(cat "$work/missing-recovery/staged.txt")" == 'staged recovery' ]] || fail 'missing worktree recovery state lost'

setup_clone restack
git -C "$repo" switch -q -c feature
commit_file "$repo" feature.txt feature
original=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" switch -q -c upstream-advance main
commit_file "$repo" advanced.txt advanced
git -C "$origin" fetch -q "$repo" upstream-advance:main
git -C "$repo" switch -q feature
run_done 'done' --no-pr --no-prune >"$work/restack.out" 2>&1 || fail "restack: $(cat "$work/restack.out")"
[[ "$(git -C "$origin" rev-parse "backup/restack/$original")" == "$original" ]] || fail 'original restack tip not preserved'
git -C "$repo" merge-base --is-ancestor origin/main feature || fail 'feature not restacked'

# --drop is refused unless the origin owner is named by an explicit --owner. Every
# entry point to DONE_DROP=1 (done --drop, done -- --drop, retire, drop, dry-run) is covered.
guard_state() {
	printf '%s|%s|%s|%s\n' "$(git -C "$repo" show-ref)" "$(git -C "$repo" --no-optional-locks status --porcelain)" \
		"$(git -C "$origin" for-each-ref)" "$(cat "$FORGE_LOG" 2>/dev/null)"
}
expect_refused() { # <label> <expected-substring>... -- <wt args>
	local label=$1 out="$work/refused-$1.out" status=0
	shift
	local needles=()
	while [[ $1 != -- ]]; do needles+=("$1"); shift; done
	shift
	local before
	before=$(guard_state)
	run_done "$@" >"$out" 2>&1 || status=$?
	((status == 2)) || fail "$label: expected exit 2, got $status: $(cat "$out")"
	[[ -d "$repo" && ! -e "$TRASH_DIR/${repo##*/}" ]] || fail "$label: clone moved"
	[[ "$(guard_state)" == "$before" ]] || fail "$label: refused drop changed refs, status, origin or forge"
	local needle
	for needle in "${needles[@]}"; do grep -qiF -- "$needle" "$out" || fail "$label: message lacks '$needle': $(cat "$out")"; done
}

setup_clone owner-guard
printf 'guarded\n' >"$repo/guarded.txt"
expect_refused no-owner-done '--owner' 'nothing was changed' -- 'done' --drop --no-pr --no-prune
expect_refused no-owner-done-forward '--owner' 'nothing was changed' -- 'done' -- --drop --no-pr --no-prune
expect_refused no-owner-retire '--owner' 'nothing was changed' -- retire --no-pr --no-prune
expect_refused no-owner-drop '--owner' 'nothing was changed' -- drop --no-pr --no-prune
expect_refused no-owner-dry-run '--owner' 'nothing was changed' -- 'done' --drop --dry-run
for entry in 'done --drop' 'done -- --drop' retire drop; do
	# shellcheck disable=SC2086
	expect_refused "wrong-owner-${entry// /-}" fixture-owner other-owner -- $entry --owner other-owner --no-pr --no-prune
done
expect_refused wrong-owner-dry-run fixture-owner other-owner -- 'done' --drop --dry-run --owner other-owner
expect_refused partial-owner-name fixture-owne -- 'done' --drop --owner fixture-owne --no-pr
expect_refused owner-missing-value '--owner needs a value' -- 'done' --drop --owner
# Refusal must also hold when the owner is named only as a substring of the repo path.
git -C "$repo" config remote.origin.url "git@github.com:someone-else/fixture-owner.git"
expect_refused owner-in-repo-segment someone-else fixture-owner -- 'done' --drop --owner fixture-owner
git -C "$repo" config remote.origin.url "$origin"
expect_refused local-path-origin 'no parsable origin owner' -- 'done' --drop --owner fixture-owner
git -C "$repo" remote remove origin
expect_refused no-origin 'no parsable origin owner' -- retire --owner fixture-owner

setup_clone owner-match
printf 'allowed\n' >"$repo/allowed.txt"
before=$(guard_state)
run_done 'done' --drop --dry-run --owner FIXTURE-OWNER >"$work/owner-dry.out" 2>&1 || fail "case-insensitive matching owner dry run: $(cat "$work/owner-dry.out")"
grep -q 'status only' "$work/owner-dry.out" || fail 'matching dry run must stay status-only'
[[ "$(guard_state)" == "$before" ]] || fail 'matching dry run changed state'
git -C "$repo" config remote.origin.url 'https://github.com/Fixture-Owner/owner-match'
run_done 'done' --drop --dry-run --owner other --owner fixture-owner >"$work/owner-https.out" 2>&1 || fail "https origin with repeated --owner: $(cat "$work/owner-https.out")"
git -C "$repo" config remote.origin.url "git@github.com:$fixture_owner/owner-match.git"
run_done 'done' --drop --owner=fixture-owner --no-pr --no-prune >"$work/owner-drop.out" 2>&1 || fail "matching --owner= drop: $(cat "$work/owner-drop.out")"
[[ ! -d "$repo" && -d "$TRASH_DIR/owner-match" ]] || fail 'matching owner must drop the clone'

# Plain done (no --drop) neither needs nor reads --owner.
setup_clone owner-plain
run_done 'done' --no-pr --no-prune >"$work/owner-plain.out" 2>&1 || fail "plain done: $(cat "$work/owner-plain.out")"
[[ -d "$repo" ]] || fail 'plain done removed clone'

# Informational forms must leave repository bytes and refs untouched.
setup_clone information
printf 'informational\n' >"$repo/info.txt"
git -C "$repo" add info.txt
refs_before=$(git -C "$repo" show-ref)
index_before=$(git -C "$repo" hash-object .git/index)
fetch_before=$(git -C "$repo" hash-object .git/FETCH_HEAD)
fetch_mtime=$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$repo/.git/FETCH_HEAD")
status_before=$(git -C "$repo" --no-optional-locks status --porcelain)
stash_before=$(git -C "$repo" stash list --format=%H)
for command in 'done' retire drop; do
	run_done "$command" --help >"$work/$command-help.out" 2>&1 || fail "$command help"
	run_done "$command" -- --dry-run --owner "$fixture_owner" >"$work/$command-dry.out" 2>&1 || fail "$command dry-run"
done
[[ "$(git -C "$repo" show-ref)" == "$refs_before" ]] || fail 'informational command changed refs'
[[ "$(git -C "$repo" hash-object .git/index)" == "$index_before" ]] || fail 'informational command changed index'
[[ "$(git -C "$repo" hash-object .git/FETCH_HEAD)" == "$fetch_before" && "$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$repo/.git/FETCH_HEAD")" == "$fetch_mtime" ]] || fail 'informational command fetched'
[[ "$(git -C "$repo" --no-optional-locks status --porcelain)" == "$status_before" && "$(git -C "$repo" stash list --format=%H)" == "$stash_before" ]] || fail 'informational command changed status or stashes'
[[ "$(cat "$repo/info.txt")" == informational ]] || fail 'informational command changed bytes'
# A managed fork caches its default branch as `fork`, the config lane. A topic
# already shipped on the upstream mirror is an ancestor of nothing prune measures,
# so `wt step prune` plans nothing. done-prune must still remove that worktree and
# keep a sibling whose tip the mirror does not contain.
setup_clone shipped-base
git -C "$repo" config worktrunk.default-branch fork
git -C "$repo" branch fork
git -C "$repo" remote set-url origin "$origin"
git -C "$origin" fetch -q "$repo" fork:fork
commit_file "$repo" shipped.txt shipped
git -C "$repo" branch shipped
git -C "$origin" fetch -q "$repo" main:main
git -C "$origin" symbolic-ref HEAD refs/heads/main
git -C "$repo" remote add upstream "$origin"
git -C "$repo" fetch -q upstream
git -C "$repo" remote set-head upstream --auto >/dev/null
git -C "$repo" fetch -q origin
git -C "$repo" worktree add -q -b shipped-topic "$work/shipped-topic" shipped
commit_file "$repo" unique.txt unique
git -C "$repo" branch unique-topic
git -C "$repo" switch -q fork
(cd "$repo" && wt -y prune) >"$work/shipped-base.out" 2>&1 || fail "shipped base: $(cat "$work/shipped-base.out")"
[[ ! -d "$work/shipped-topic" ]] || fail 'worktree shipped on the upstream mirror must be removed'
[[ -z "$(git -C "$repo" for-each-ref refs/heads/shipped-topic)" ]] || fail 'shipped topic branch must be deleted'
git -C "$repo" show-ref --verify --quiet refs/heads/unique-topic || fail 'unshipped topic must be kept'
git -C "$repo" show-ref --verify --quiet refs/heads/fork || fail 'fork lane must be kept'

echo 'done fixture ok (keep, hooks, remote rejection, detached, stashes, conflicts, unfinished merge, locked worktrees, size, nested, dry-run, unpublished)'

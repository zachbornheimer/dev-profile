#!/usr/bin/env bash
# The case-conflicts push gate fails on the case-insensitive collisions a push
# creates, not on the ones it inherits: duplicate spellings already on the target
# branch must not block a push, while a file or directory the push adds under a
# second spelling of a tracked one must.
#
# The profile's hk config, run through the real pre-push path with only the
# case-conflicts step selected. Paths are staged with update-index, which records
# each spelling exactly even on a case-insensitive filesystem.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT
work="${scratch}/work"

fail() {
	echo "FAIL pre-push-case-conflicts: $*" >&2
	[[ ! -f "${scratch}/push.txt" ]] || sed 's/^/  | /' "${scratch}/push.txt" >&2
	exit 1
}

mkdir -p "${scratch}/hk-config"
ln -s "${repo}/hk/hk.pkl" "${scratch}/hk-config/config.pkl"
export HK_CONFIG_DIR="${scratch}/hk-config" GIT_CONFIG_SYSTEM=/dev/null
export GIT_CONFIG_COUNT=2 \
	GIT_CONFIG_KEY_0=hook.hk-pre-push.event GIT_CONFIG_VALUE_0=pre-push \
	GIT_CONFIG_KEY_1=hook.hk-pre-push.command \
	GIT_CONFIG_VALUE_1="PATH=\"${repo}/bin:\${PATH}\" dev-profile-pre-push -S case-conflicts"
unset HK HK_FILE DEV_PROFILE_PUSH_REFS DEV_PROFILE_PUSH_INTRODUCED

add() { # <path>... — one content for every file, so folded spellings agree on disk
	local path
	for path in "$@"; do
		mkdir -p "${work}/$(dirname "${path}")"
		printf 'content\n' >"${work}/${path}"
		git -C "${work}" update-index --add --cacheinfo \
			"100644,$(git -C "${work}" hash-object -w "${work}/${path}"),${path}"
	done
}
commit() { # <message>
	git -C "${work}" commit -qm "$1" >"${scratch}/commit.txt" 2>&1 ||
		fail "committing '$1': $(cat "${scratch}/commit.txt")"
}
topic() { # <branch> — a fresh branch at the published main
	git -C "${work}" switch -qf -C "$1" origin/main
}
push() { # <refspec>
	(cd "${work}" && git push -q origin "$1") >"${scratch}/push.txt" 2>&1
}
direct() { # hk without the git wrapper, so no push refs
	(cd "${work}" && PATH="${repo}/bin:${PATH}" hk run pre-push --from-ref origin/main --to-ref HEAD -S case-conflicts) \
		>"${scratch}/push.txt" 2>&1
}
assert_passes() { # <why> <command...>
	local why="$1"
	shift
	"$@" || fail "${why} must pass"
	grep -q 'case-conflicts' "${scratch}/push.txt" || fail "${why}: the case-conflicts step must have been selected"
}
assert_refused() { # <why> <collision, as reported> <command...>
	local why="$1" collision="$2"
	shift 2
	if "$@"; then
		fail "${why} must be refused"
	fi
	grep -q '✗ case-conflicts' "${scratch}/push.txt" || fail "${why}: the case-conflicts step must be the one that fails"
	grep -qF "${collision}" "${scratch}/push.txt" || fail "${why}: the collision '${collision}' must be reported"
}

# The target branch already carries a file pair and a directory pair: the remote
# is a clone of the seed, so the pairs are there before any push.
git init -q -b seed "${work}"
add README.txt readme.txt lib/one.txt Lib/two.txt notes.txt old.txt docs/guide.txt
commit "feat: seed the target branch"
git -C "${work}" branch -m main
git clone -q --bare "${work}" "${scratch}/remote.git"
git -C "${work}" remote add origin "${scratch}/remote.git"
git -C "${work}" fetch -q origin
git -C "${work}" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main

# Inherited collisions pass, also for a file added inside the directory pair.
topic clean
add src/new.txt lib/three.txt
commit "feat: unrelated work"
assert_passes "a clean push over pre-existing collisions" push clean
assert_passes "a clean direct hk run" direct
# The branch's next push is measured from its published tip.
git -C "${work}" update-index --force-remove old.txt
add Notes.txt
commit "refactor: rename onto a collision"
assert_refused "a rename onto a collision" 'Notes.txt <> notes.txt' push clean

topic case-only-rename
git -C "${work}" update-index --force-remove old.txt
add Old.txt
commit "refactor: recase a file"
assert_passes "a case-only rename" push case-only-rename

topic colliding-file
add NOTES.txt
commit "feat: add a colliding file"
assert_refused "a colliding file in a direct hk run" 'NOTES.txt <> notes.txt' direct
# The pushed tip is judged, not whatever the checkout holds.
git -C "${work}" switch -qf main
assert_refused "an added file that collides" 'NOTES.txt <> notes.txt' push colliding-file

topic colliding-directory
add Docs/other.txt
commit "feat: add a colliding directory"
assert_refused "a directory-case collision" 'Docs <> docs' push colliding-directory

topic third-spelling
add Readme.txt
commit "feat: add a third spelling"
assert_refused "a third spelling of an inherited pair" 'README.txt <> Readme.txt <> readme.txt' push third-spelling

# Two published branches that each pass still collide once merged, although the
# merge writes no file of its own.
topic theirs
add Extra.txt
commit "feat: one spelling"
assert_passes "one spelling on its own branch" push theirs
topic ours
add extra.txt
commit "feat: another spelling"
assert_passes "the other spelling on its own branch" push ours
git -C "${work}" merge -q --no-commit -s ours theirs >"${scratch}/commit.txt" 2>&1
add Extra.txt
commit "chore: merge theirs"
assert_refused "a collision created by a merge" 'Extra.txt <> extra.txt' push ours

# With no published base nothing is known to be inherited, so every collision fails.
work="${scratch}/first"
git init -q --bare "${scratch}/empty.git"
git init -q -b topic "${work}"
git -C "${work}" remote add origin "${scratch}/empty.git"
add a.txt A.txt
commit "feat: first commit"
assert_refused "a first push that carries a collision" 'A.txt <> a.txt' push topic

echo "ok pre-push-case-conflicts"

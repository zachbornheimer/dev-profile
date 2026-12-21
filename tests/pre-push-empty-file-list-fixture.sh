#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT

STEPS_INCLUDING_FILELESS_DESTROYED_SYMLINKS="-S betterleaks -S check-executables-have-shebangs -S merge-conflicts -S private-keys -S destroyed-symlinks"
HK_ZERO_FILES_MARK='(0 files)'
PRIVATE_KEYS_STEP_MARK='✗ private-keys'

fail() {
	echo "FAIL pre-push-empty-file-list: $*" >&2
	[[ ! -f "${scratch}/push.txt" ]] || sed 's/^/  | /' "${scratch}/push.txt" >&2
	exit 1
}

link_profile_hk_config() {
	mkdir -p "${scratch}/hk-config"
	ln -s "${repo}/hk/hk.pkl" "${scratch}/hk-config/config.pkl"
	export HK_CONFIG_DIR="${scratch}/hk-config" GIT_CONFIG_SYSTEM=/dev/null
	unset HK HK_FILE
}

commit() { # <message>
	git -C "${scratch}/work" add -A
	HK=0 git -C "${scratch}/work" commit -qm "$1"
}

push_from() {
	local cwd="$1"
	shift
	(cd "${cwd}" && git "$@") >"${scratch}/push.txt" 2>&1
}

assert_hk_saw_zero_files() {
	grep -q "${HK_ZERO_FILES_MARK}" "${scratch}/push.txt" || fail "$1: hk must have seen no pushed files"
}

assert_exit_42() {
	local why="$1" status=0
	shift
	"$@" >/dev/null 2>&1 || status=$?
	[[ "${status}" -eq 42 ]] || fail "${why}"
}

# 1. The pushed commit under a new branch name: the diff against origin/main holds no files.
push "${scratch}/work" push -q origin main:copy || fail "a push with no changed files must pass"
expect_empty_diff "new branch name"

seed_origin_main() {
	git init -q --bare "${scratch}/remote.git"
	git init -q -b main "${scratch}/work"
	git -C "${scratch}/work" remote add origin "${scratch}/remote.git"
	printf 'hello\n' >"${scratch}/work/a.txt"
	commit_work "feat: first file"
	push_from "${scratch}/work" push -q origin main || fail "the first push of a file must pass"
}

assert_renamed_branch_push_passes() {
	push_from "${scratch}/work" push -q origin main:copy || fail "a push with no changed files must pass"
	assert_hk_saw_zero_files "new branch name"
}

plant_cwd_bearer_decoy() {
	mkdir -p "${scratch}/elsewhere"
	printf "curl -H 'authorization: Bearer %s' https://api.example.invalid\n" \
		"7f3c9a1e5b2d8f4a6c0e9b3d7a1f5c8e2b4d6a9f" >"${scratch}/elsewhere/notes.sh"
	assert_exit_42 "control: betterleaks must detect the decoy, not fail with a usage error" \
		betterleaks fs --redact --no-banner --exit-code=42 "${scratch}/elsewhere"
}

assert_git_dir_push_ignores_cwd() {
	push_from "${scratch}/elsewhere" --git-dir="${scratch}/work/.git" push -q "file://${scratch}/remote.git" main:archive ||
		fail "a git-dir push must not judge the directory it was run from"
	assert_hk_saw_zero_files "git-dir push"
}

echo "ok pre-push-empty-file-list"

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

write_pre_push_hook() {
	export GIT_CONFIG_COUNT=2 \
		GIT_CONFIG_KEY_0=hook.hk-pre-push.event GIT_CONFIG_VALUE_0=pre-push \
		GIT_CONFIG_KEY_1=hook.hk-pre-push.command GIT_CONFIG_VALUE_1="$1"
}

install_selected_hk_steps() {
	write_pre_push_hook "PATH=\"\${PATH}:${repo}/bin\" hk run pre-push ${STEPS_INCLUDING_FILELESS_DESTROYED_SYMLINKS}"
}

install_dev_profile_pre_push() {
	write_pre_push_hook "DEV_PROFILE_HOOK_GIT_DIR=\"\${GIT_DIR:-}\" PATH=\"${repo}/bin:\${PATH}\" dev-profile-pre-push"
}

commit_work() {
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

write_split_private_key() {
	local dashes='-----' kind='PRIVATE KEY'
	printf -- '%sBEGIN RSA %s%s\nMIIfixture\n%sEND RSA %s%s\n' \
		"${dashes}" "${kind}" "${dashes}" "${dashes}" "${kind}" "${dashes}" >"$1"
}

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

assert_dotfile_private_key_fails_push() {
	git -C "${scratch}/work" switch -q -c feature
	write_split_private_key "${scratch}/work/.deploy-key"
	commit_work "feat: add a key"
	if push_from "${scratch}/work" push -q origin feature; then fail "a pushed private key must fail the push"; fi
	grep -q "${PRIVATE_KEYS_STEP_MARK}" "${scratch}/push.txt" || fail "the private-keys step must be the one that fails"
}

init_bare_history() {
	git init -q --bare "${scratch}/history.git"
}

baseline_zshrc_commit() {
	local blob tree
	blob="$(printf 'alias ll="ls -lah"\n' | git --git-dir="${scratch}/history.git" hash-object -w --stdin)"
	tree="$(printf '100644 blob %s\t.zshrc\n' "${blob}" | git --git-dir="${scratch}/history.git" mktree)"
	git --git-dir="${scratch}/history.git" commit-tree "${tree}" -m "baseline"
}

assert_clean_bare_history_passes() {
	local clean="$1"
	push_from "${scratch}/elsewhere" --git-dir="${scratch}/history.git" push -q "${scratch}/remote.git" "${clean}:refs/heads/mise-history" ||
		fail "a clean bare-repo history push must pass dev-profile-pre-push"
}

leaking_zshrc_commit() {
	local parent="$1" blob tree
	blob="$(git --git-dir="${scratch}/history.git" hash-object -w "${scratch}/elsewhere/notes.sh")"
	tree="$(printf '100644 blob %s\t.zshrc\n' "${blob}" | git --git-dir="${scratch}/history.git" mktree)"
	git --git-dir="${scratch}/history.git" commit-tree "${tree}" -p "${parent}" -m "leaked"
}

assert_scanner_sees_bare_range() {
	assert_exit_42 "betterleaks must detect the secret in the bare-repo revision range" \
		betterleaks git --redact --no-banner --exit-code=42 --revision="$1..$2" "${scratch}/history.git"
}

assert_leaking_bare_push_fails() {
	local leak="$1"
	if push_from "${scratch}/elsewhere" --git-dir="${scratch}/history.git" push -q "${scratch}/remote.git" "${leak}:refs/heads/mise-history"; then
		fail "a bare-repo history push containing a secret must fail dev-profile-pre-push"
	fi
}

link_profile_hk_config
install_selected_hk_steps
seed_origin_main
assert_renamed_branch_push_passes
plant_cwd_bearer_decoy
assert_git_dir_push_ignores_cwd
assert_dotfile_private_key_fails_push
install_dev_profile_pre_push
init_bare_history
clean="$(baseline_zshrc_commit)"
assert_clean_bare_history_passes "${clean}"
leak="$(leaking_zshrc_commit "${clean}")"
assert_scanner_sees_bare_range "${clean}" "${leak}"
assert_leaking_bare_push_fails "${leak}"
echo "ok pre-push-empty-file-list"

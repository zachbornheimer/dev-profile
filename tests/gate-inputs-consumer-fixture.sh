#!/usr/bin/env bash
# Exercise actual full-lint hook selection, including paths absent from --all.
set -euo pipefail
owner="$(cd "${1:-$(dirname "$0")/..}" && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export PATH="$owner/bin:$PATH"
export HK_CONFIG_DIR="$work/user-hk"
mkdir -p "$HK_CONFIG_DIR"
unset HK HK_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
fail() { echo "FAIL gate input consumer: $*" >&2; cat "$work/output" >&2; exit 1; }
check() { hk --slow check --all --step check-added-large-files >"$work/output" 2>&1; }
for state in untracked staged-deleted staged-small committed-deleted committed-small; do
	git init -q -b main "$work/$state"
	cd "$work/$state"
	cp "$owner/hk/hk.pkl" hk.pkl
	export HK_FILE="$PWD/hk.pkl"
	head -c 600000 /dev/zero >existing.bin
	git add .
	git commit -qm baseline
	git update-ref refs/remotes/origin/main HEAD
	check || fail "$state: existing remote asset must pass"
	# Gitlinks are typed commit references, including commits unavailable in
	# the superproject object store; neither index nor HEAD makes them files.
	git update-index --add --cacheinfo 160000,1111111111111111111111111111111111111111,submodule
	check || fail "$state: staged gitlink is not a file blob"
	git commit -qm gitlink
	check || fail "$state: committed gitlink is not a file blob"
	# Root and nested lockfiles retain the hook's prior policy in every state.
	mkdir nested
	for name in aube-lock.yaml pnpm-lock.yaml package-lock.json go.sum bun.lockb cargo.lock; do
		for prefix in '' nested/; do
			head -c 600000 /dev/zero >"$prefix$name"
		done
	done
	check || fail "$state: untracked lockfiles must remain excluded"
	git add .
	check || fail "$state: indexed lockfiles must remain excluded"
	git commit -qm lockfiles
	check || fail "$state: unpushed lockfiles must remain excluded"
	name='new asset.bin'
	head -c 600000 /dev/zero >"$name"
	if [[ "$state" != untracked ]]; then git add "$name"; fi
	case "$state" in committed-*) git commit -qm addition ;; esac
	case "$state" in
	*-deleted) rm "$name" ;;
	*-small) printf 'small replacement\n' >"$name" ;;
	esac
	if check; then fail "$state: full lint missed oversized addition"; fi
	grep -F "$name" "$work/output" >/dev/null || fail "$state: failure must identify added asset"
done
echo 'gate input consumer fixtures ok'

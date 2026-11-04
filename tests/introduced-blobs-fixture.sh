#!/usr/bin/env bash
# Size checks must inspect committed/index content, not just its working copy.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
helper="${1:-$root/bin/dev-profile-introduced-files}"
only="${2:-all}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Fixture GIT_COMMITTER_NAME=Fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
fail() { echo "FAIL introduced blobs: $*" >&2; cat "$work/output" >&2; exit 1; }
command -v hk >/dev/null || { echo 'hk is required' >&2; exit 1; }
for state in committed staged; do
	for replacement in deleted small; do
		case_name="$state-$replacement"
		[[ "$only" == all || "$only" == "$case_name" ]] || continue
		git init -q -b main "$work/$case_name"
		cd "$work/$case_name"
		printf 'baseline\n' >base.txt
		git add base.txt
		git commit -qm baseline
		git update-ref refs/remotes/origin/main HEAD
		name='introduced asset.bin'
		head -c 600000 /dev/zero >"$name"
		git add "$name"
		if [[ "$state" == committed ]]; then git commit -qm addition; fi
		if [[ "$replacement" == deleted ]]; then
			rm "$name"
		else
			printf 'small replacement\n' >"$name"
		fi
		if "$helper" >"$work/output" 2>&1; then fail "$case_name hidden blob passed"; fi
		grep -F "$name" "$work/output" >/dev/null || fail "$case_name must identify oversized path"
		# Candidate selection must still reject the hidden blob when selected,
		# but may exclude it when hk intentionally selected another path.
		if "$helper" "$name" >"$work/output" 2>&1; then fail "$case_name selected blob passed"; fi
		"$helper" base.txt >"$work/output" 2>&1 || fail "$case_name ignored caller selection"
	done
done
echo 'introduced blob fixtures ok'

#!/usr/bin/env bash
# Fail if any file the dev profile deploys or imports names a worktree. Every path in the
# config is the main checkout (~/Developer/Personal/dev-profile); a worktree path would
# send a live link at a checkout that gets deleted.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

needle=".worktrees"
status=0

for dir in profile root languages hk; do
	[ -e "$dir" ] || {
		echo "FAIL: $dir is missing" >&2
		status=1
		continue
	}
	# -r does not follow symlinks, so hk/languages is read once, as languages/.
	if hits="$(grep -rIn --fixed-strings -- "$needle" "$dir")"; then
		echo "FAIL: $needle in $dir:" >&2
		echo "$hits" >&2
		status=1
	fi
done

# A link's target text counts too.
while IFS= read -r link; do
	target="$(readlink "$link")"
	case "$target" in
	*"$needle"*)
		echo "FAIL: $link points at $target" >&2
		status=1
		;;
	esac
done < <(find profile root languages hk -type l)

[ "$status" -eq 0 ] || exit 1
echo "ok"

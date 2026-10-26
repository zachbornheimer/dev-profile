#!/usr/bin/env bash
# Run every first-pass split test that exists, then scan this branch's commits
# for secrets. Fails if any step fails. Commit hooks skip gitleaks here, so the
# scan below is what covers each task commit.
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 1

tests=(
	tests/conf-d-fragment.sh
	tests/profile-layout.sh
	tests/no-worktree-paths.sh
	tests/profile-deploy.sh
	tests/bin-path-free.sh
	tests/public-only.sh
)
base_branch=main

failed=()
for t in "${tests[@]}"; do
	if [ ! -f "$t" ]; then
		echo "skip: $t (not written yet)"
		continue
	fi
	echo "run: $t"
	if bash "$t"; then
		echo "pass: $t"
	else
		echo "FAIL: $t" >&2
		failed+=("$t")
	fi
done

echo "run: gitleaks git --log-opts=$base_branch..HEAD"
if command -v gitleaks >/dev/null 2>&1; then
	gitleaks=(gitleaks)
else
	gitleaks=(mise exec -- gitleaks)
fi
if "${gitleaks[@]}" git --log-opts="$base_branch..HEAD" --no-banner; then
	echo "pass: gitleaks $base_branch..HEAD"
else
	echo "FAIL: gitleaks $base_branch..HEAD" >&2
	failed+=("gitleaks $base_branch..HEAD")
fi

if [ "${#failed[@]}" -gt 0 ]; then
	echo "FAILED: ${failed[*]}" >&2
	exit 1
fi
echo "ok"

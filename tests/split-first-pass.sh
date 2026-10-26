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
	tests/hook-path-free.sh
	tests/public-only.sh
	tests/conform-resolve-fixture.sh
	tests/commit-fix-fixture.sh
)
base_branch=main

failed=()

# macOS ships bash 3.2 as /bin/bash, and a login `bash -lc` can resolve to it. It reads a comment
# inside $(...) differently from bash 5, so a script that parses under Homebrew bash can fail to
# parse here. Parse every bash script in the tests and bin folders with /bin/bash.
echo "run: /bin/bash -n tests/*.sh bin/*"
parse_failed=0
for f in tests/*.sh tests/*/*.sh bin/*; do
	[ -f "$f" ] || continue
	case "$(head -n 1 "$f")" in
	*bash*) ;;
	*) continue ;;
	esac
	if ! /bin/bash -n "$f" 2>"${TMPDIR:-/tmp}/split-first-pass-parse.err"; then
		echo "FAIL: /bin/bash -n $f" >&2
		sed 's/^/  /' "${TMPDIR:-/tmp}/split-first-pass-parse.err" >&2
		parse_failed=1
	fi
done
rm -f "${TMPDIR:-/tmp}/split-first-pass-parse.err"
if [ "$parse_failed" -eq 0 ]; then
	echo "pass: /bin/bash -n"
else
	failed+=("/bin/bash -n")
fi

for t in "${tests[@]}"; do
	if [ ! -f "$t" ]; then
		echo "skip: $t (not written yet)"
		continue
	fi
	echo "run: $t"
	if "$BASH" "$t"; then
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

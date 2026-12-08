#!/usr/bin/env bash
# Check the files this branch installs. There is no Pkl render.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
# Every check runs even after one fails: a fixture that dies silently cost three
# CI round trips, and an abort-on-first-failure suite reports one per run.
failed=()
fail() {
	echo "FAIL: $*" >&2
	failed+=("$*")
}
HK_FILE="$root/hk/hk.pkl" hk validate >/dev/null || fail hk/hk.pkl
dprint output-resolved-config --config "$root/config/dprint.jsonc" >/dev/null || fail config/dprint.jsonc
# zsh's own syntax and fixture checks. zsh is a system tool the profile expects:
# dev-env/mise.linux.toml bootstraps it on Linux and CI apt-installs it beside
# the other tools doctor needs. A box without it cannot run these checks, and
# failing them made `mise bootstrap` die on a machine that was otherwise fine
# (ZYS-9630). Skip them loudly instead; every other check still runs.
skipped=()
zsh_check() {
	local what="$1"
	shift
	if ! command -v zsh >/dev/null 2>&1; then
		echo "SKIP: $what (no zsh on this machine)"
		skipped+=("$what")
		return 0
	fi
	"$@" >/dev/null || fail "$what"
}
zsh_check shell/shell.zsh zsh -n "$root/shell/shell.zsh"
for f in "$root"/shell/zsh/*.zsh; do
	zsh_check "shell/zsh/${f##*/}" zsh -n "$f"
done
zsh_check "output fixture" bash "$root/tests/output-fixture.sh"
zsh_check "cd latency fixture" zsh -f "$root/tests/cd-latency-fixture.zsh"
zsh_check "op token validation fixture" zsh -f "$root/tests/op-token-validation-fixture.zsh"
zsh_check "ai-keys refusal fixture" zsh -f "$root/tests/ai-keys-refusal-fixture.zsh"
bash "$root/tests/hook-path-free.sh" >/dev/null || fail "hook path fixture"
bash "$root/tests/foreign-home-paths-fixture.sh" "$root" >/dev/null || fail "foreign-home-paths fixture"
bash "$root/tests/ban-trunk-prettier-fixture.sh" >/dev/null || fail "ban-trunk-prettier fixture"
mise -C "$root" run test:dot-save-turn >/dev/null || fail "dot-save-turn fixtures"
bash "$root/tests/dprint-ts-js-fixture.sh" >/dev/null || fail "dprint-ts-js fixture"
python3 "$root/tests/dprint-shell-fixture.py" || fail "dprint shell fixture"
bash "$root/tests/retire-legacy-hooks-fixture.sh" "$root" >/dev/null || fail "retire-legacy-hooks fixture"
bash "$root/tests/pre-push-empty-file-list-fixture.sh" >/dev/null || fail "pre-push empty file list fixture"
bash "$root/tests/pre-push-refs-fixture.sh" >/dev/null || fail "pre-push refs fixture"
bash "$root/tests/ruby-security-steps-fixture.sh" >/dev/null || fail "ruby security steps fixture"
bash "$root/tests/brakeman-fixture.sh" >/dev/null || fail "brakeman introduced-only fixture"
bash "$root/tests/cargo-deny-introduced-fixture.sh" >/dev/null || fail "cargo-deny introduced-only fixture"
bash "$root/tests/gitleaks-pushed-range-fixture.sh" >/dev/null || fail "gitleaks pushed-range fixture"
bash "$root/tests/oxlint-all-ignored-fixture.sh" >/dev/null || fail "oxlint all ignored fixture"
bash "$root/tests/pre-commit-fixture.sh" >/dev/null || fail "pre-commit fixture"
bash "$root/tests/dprint-repo-formatter-fixture.sh" >/dev/null || fail "dprint repo formatter fixture"
bash "$root/tests/dev-family-fixture.sh" "$root" >/dev/null || fail "dev-family fixture"
bash "$root/tests/commit-fix-fixture.sh" "$root" >/dev/null || fail "commit-fix fixture"
bash "$root/tests/bench-fixture.sh" "$root" >/dev/null || fail "bench fixture"
bash "$root/tests/done-fixture.sh" "$root" >/dev/null || fail "done fixture"
bash "$root/tests/unowned-repo-conventions-fixture.sh" >/dev/null || fail "unowned-repo-conventions fixture"
bash "$root/tests/worktree-copy-excludes-fixture.sh" "$root" >/dev/null || fail "worktree copy excludes fixture"
bash "$root/tests/worktree-readiness-fixture.sh" "$root" >/dev/null || fail "worktree readiness fixture"
bash "$root/tests/worktree-copy-fixture.sh" "$root" >/dev/null || fail "worktree copy fixture"
bash "$root/tests/changed-files-fixture.sh" >/dev/null || fail "changed-files fixture"
bash "$root/tests/pre-push-upstream-merge.sh" >/dev/null || fail "pre-push upstream merge fixture"
bash "$root/tests/mise-dot-encryption-heal-fixture.sh" >/dev/null || fail "mise dot encryption heal fixture"
bash "$root/tests/php-fmt-basepath-fixture.sh" >/dev/null || fail "php fmt basepath fixture"
bash "$root/tests/mise-history-watchdog-plaintext-policy-fixture.sh" >/dev/null || fail "mise history watchdog plaintext policy fixture"
bash "$root/tests/mise-history-watchdog-repair-fixture.sh" >/dev/null || fail "mise history watchdog repair fixture"
bash "$root/tests/mise-history-watchdog-hang-fixture.sh" >/dev/null || fail "mise history watchdog hang fixture"
bash "$root/tests/uv-lock-cooldown-fixture.sh" "$root" >/dev/null || fail "uv-lock-cooldown fixture"
bash "$root/tests/tools-install-fixture.sh" "$root" >/dev/null || fail "tools install fixture"
bash "$root/tests/review-tools-fixture.sh" "$root" >/dev/null || fail "review tools fixture"
bash "$root/tests/fork-sync-fixture.sh" "$root" >/dev/null || fail "fork sync fixture"
bash "$root/tests/zachbornheimer-tool-pins-fixture.sh" "$root" >/dev/null || fail "zachbornheimer tool pins fixture"
bash "$root/tests/herdr-plugins-fixture.sh" >/dev/null || fail "herdr plugins fixture"
bash "$root/tests/adoption-fixture.sh" >/dev/null || fail "adoption fixture"
bash "$root/tests/owners-fixture.sh" >/dev/null || fail "owners fixture"
# Validate that every installed omp custom tool and extension loads. Its own
# script so it is also runnable directly: `mise run test:omp` (ZYS-9134).
bash "$root/tests/rules-gate-fixture.sh" >/dev/null || fail "rules gate fixture"
bash "$root/tests/omp-tools-fixture.sh" >/dev/null || fail "omp tools validation fixture"
bash "$root/tests/omp-tools-validate.sh" || fail "omp tools validate"
for f in "$root"/bin/*; do
	# A directory that a previous run left behind (a stray __pycache__, say) is not
	# an installed entrypoint, and `head -1` on it fails the check for a file that
	# is not there: the worktree copy carries one into every fresh worktree.
	[ -f "$f" ] || continue
	if head -1 "$f" | grep -q python; then
		python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$f" ||
			fail "bin/${f##*/}"
	else
		bash -n "$f" || fail "bin/${f##*/}"
	fi
done
node --check "$root/dev-relay.mjs" || fail dev-relay.mjs
bun test "$root/apps/omp/extensions/agent-checkpoint-publish.test.ts" || fail "agent-checkpoint publisher fixtures"
[ -f "$root/config/personal-overlay.toml" ] || fail config/personal-overlay.toml
if [ "${#failed[@]}" -gt 0 ]; then
	echo "FAIL: ${#failed[@]} check(s) failed" >&2
	exit 1
fi
if [ "${#skipped[@]}" -gt 0 ]; then
	echo "ok (${#skipped[@]} zsh check(s) skipped: no zsh on this machine)"
else
	echo "ok"
fi

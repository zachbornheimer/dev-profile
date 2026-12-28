#!/usr/bin/env bash
# dev-profile-foxguard-introduced is the push gate's foxguard step: it scans
# only the files a push introduces and reports only the findings those files
# introduce, so what the common ancestor carried stays suppressed and no
# untouched file is opened at all. Real foxguard; skips when it is not
# installed. Usage: foxguard-introduced-fixture.sh <generated-dir>
set -euo pipefail

out="$(cd "${1:?usage: foxguard-introduced-fixture.sh <generated-dir>}" && pwd -P)"
# An installed helper is exercised when the directory has one; an empty
# directory exercises this checkout's source helper.
helper="${out}/bin/dev-profile-foxguard-introduced"
[[ -x ${helper} ]] || helper="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/bin/dev-profile-foxguard-introduced"
command -v foxguard >/dev/null 2>&1 || {
	echo "foxguard fixture skipped: foxguard not installed"
	exit 0
}

work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'chmod -R u+rwX "${work}" 2>/dev/null || true; rm -rf "${work}"' EXIT
fail() {
	echo "FAIL foxguard-introduced fixture: $*" >&2
	exit 1
}

export GIT_CONFIG_GLOBAL="${work}/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --file "${GIT_CONFIG_GLOBAL}" user.name fixture
git config --file "${GIT_CONFIG_GLOBAL}" user.email fixture@example.invalid
git config --file "${GIT_CONFIG_GLOBAL}" commit.gpgsign false
export HK=0

pack="${work}/pack.json"
cat >"${pack}" <<'JSON'
{ "rules": [ { "id": "fixture.dangerous-run", "message": "dangerouslyRun executes a string", "severity": "MEDIUM", "languages": ["typescript", "javascript"], "pattern": "dangerouslyRun(...)" } ] }
JSON

repo="${work}/repo"
git init -q -b main "${repo}"
cd "${repo}"
printf 'export const legacy = () => dangerouslyRun("legacy-fixed");\n' >legacy.ts
printf 'export const untouched = () => dangerouslyRun("untouched-fixed");\n' >untouched.ts
for i in $(seq 1 300); do printf 'export const v%d = %d;\n' "${i}" "${i}" >"unrelated${i}.ts"; done
git add -A
git commit -q -m main
git update-ref refs/remotes/origin/main HEAD

git switch -q -c topic
printf 'export const legacy = () => dangerouslyRun("legacy-fixed");\nexport const added = () => dangerouslyRun("introduced");\n' >legacy.ts
printf 'export const added = () => dangerouslyRun("introduced");\n' >added.ts
git add -A
git commit -q -m topic

gate() {
	set +e
	"${helper}" --rules "${pack}" --target origin/main "$@" >"${work}/out" 2>"${work}/err"
	status=$?
	set -e
}

# The finding the branch introduces is reported, and it is the only one: the
# finding the target already carries in the same file stays suppressed.
gate legacy.ts added.ts
[[ ${status} -eq 1 ]] || fail "an introduced finding must exit 1, got ${status}: $(cat "${work}/err")"
grep -q 'introduced' "${work}/out" || fail "the introduced finding was not reported: $(cat "${work}/out")"
grep -q 'legacy-fixed' "${work}/out" && fail "a finding the target already carries was reported"
grep -q 'untouched-fixed' "${work}/out" && fail "a file the push did not introduce was scanned"

# Neither side scans the tree: an untouched file the scan never opens cannot
# fail it, even unreadable.
chmod 000 untouched.ts
gate legacy.ts added.ts
[[ ${status} -eq 1 ]] || fail "an unreadable untouched file must not reach the scan, got ${status}: $(cat "${work}/out" "${work}/err")"

! grep -qiE 'permission denied|cannot read file|scan incomplete' "${work}/out" "${work}/err" ||
	fail "the step's scan reported an unreadable file it should never open"
# The whole-tree scan foxguard's own diff runs does open that file and reports
# it unreadable; the step's scan never opened it. That difference is the fix.
set +e
foxguard diff --rules "${pack}" origin/main >"${work}/control" 2>&1
set -e
grep -qiE 'permission denied|cannot read file|scan incomplete' "${work}/control" ||
	fail "the control scan never hit the unreadable file: $(cat "${work}/control")"

# A push whose files introduce nothing passes, and no file at all runs nothing.
git switch -q -c clean origin/main
gate legacy.ts
[[ ${status} -eq 0 ]] || fail "an unchanged file must pass, got ${status}: $(cat "${work}/out")"
gate
[[ ${status} -eq 0 ]] || fail "no file must pass, got ${status}"
[[ ! -s "${work}/out" && ! -s "${work}/err" ]] || fail "no file must run nothing"

# Shifting an inherited finding's line does not introduce it.
printf '\n\n' >legacy.ts
git show HEAD:legacy.ts >>legacy.ts
gate legacy.ts
[[ ${status} -eq 0 ]] || fail "line-shifted inherited findings must pass, got ${status}: $(cat "${work}/out" "${work}/err")"
git restore legacy.ts

# Git can publish a branch other than the checkout. Findings in the checkout
# are not part of that push, and findings in the outgoing branch must not hide.
push_refs="${work}/push-refs"
zero="0000000000000000000000000000000000000000"
printf 'export const checkoutOnly = () => dangerouslyRun("checkout-only");\n' >>legacy.ts
printf 'refs/heads/clean %s refs/heads/clean %s\n' "$(git rev-parse clean)" "${zero}" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts
[[ ${status} -eq 0 ]] || fail "a clean outgoing branch must ignore checkout findings, got ${status}: $(cat "${work}/out" "${work}/err")"
pack="../pack.json" DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts
[[ ${status} -eq 0 ]] || fail "relative rule packs must retain caller resolution, got ${status}: $(cat "${work}/out" "${work}/err")"
printf 'refs/heads/topic %s refs/heads/topic %s\n' "$(git rev-parse topic)" "${zero}" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts added.ts
[[ ${status} -eq 1 ]] || fail "findings in a nonchecked-out outgoing branch must block, got ${status}: $(cat "${work}/out" "${work}/err")"
grep -q 'introduced' "${work}/out" || fail "the outgoing branch finding was not reported"
grep -q 'checkout-only' "${work}/out" && fail "an unrelated checkout finding was reported"
# Multiple outgoing refs are independent; a clean last ref cannot erase a
# finding in an earlier ref. Deletes send no source, malformed refs fail closed.
printf 'refs/heads/clean %s refs/heads/clean %s\n' "$(git rev-parse clean)" "${zero}" >>"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts added.ts
[[ ${status} -eq 1 ]] || fail "a new finding in any outgoing ref must block, got ${status}"
printf 'refs/heads/deleted %s refs/heads/deleted %s\n' "${zero}" "$(git rev-parse clean)" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts
[[ ${status} -eq 0 ]] || fail "a ref deletion must not scan the checkout, got ${status}"
printf 'malformed refs\n' >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts
[[ ${status} -eq 2 ]] || fail "malformed push refs must fail closed, got ${status}"
DEV_PROFILE_PUSH_REFS="${work}/missing-refs" gate legacy.ts
[[ ${status} -eq 2 ]] || fail "unreadable push refs must fail closed, got ${status}"
git restore legacy.ts

# A push holds one tip checkout at a time, however many tips it has, and a
# killed push leaves only the one in flight. The probe scanner counts worktrees
# at every scan; the mktemp shim keeps this run's directories countable.
export PROBE="${work}/probe" PROBE_REPO="${repo}"
REAL_FOXGUARD="$(command -v foxguard)"
REAL_MKTEMP="$(command -v mktemp)"
export REAL_FOXGUARD REAL_MKTEMP
mkdir -p "${PROBE}/bin" "${PROBE}/tmp"
cat >"${PROBE}/bin/foxguard" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
git -C "${PROBE_REPO}" worktree list --porcelain | grep -c '^worktree ' >>"${PROBE}/counts"
pwd -P >>"${PROBE}/scanned"
[[ "${PWD##*/}" != "${KILL_AT:-}" ]] || kill -9 "$(cat "${PROBE}/parent")"
exec "${REAL_FOXGUARD}" "$@"
SH
cat >"${PROBE}/bin/mktemp" <<'SH'
#!/usr/bin/env bash
exec "${REAL_MKTEMP}" -d "${PROBE}/tmp/tmp.XXXXXXXX"
SH
chmod +x "${PROBE}/bin/foxguard" "${PROBE}/bin/mktemp"

: >"${push_refs}"
for i in 1 2 3 4; do
	tip="$(git commit-tree "clean^{tree}" -p clean -m "tip ${i}")"
	printf 'refs/heads/tip%s %s refs/heads/tip%s %s\n' "${i}" "${tip}" "${i}" "${zero}" >>"${push_refs}"
done
PATH="${PROBE}/bin:${PATH}" DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts
[[ ${status} -eq 0 ]] || fail "four clean tips must pass, got ${status}: $(cat "${work}/out" "${work}/err")"
[[ $(grep -c -- "-${zero}\$" "${PROBE}/scanned") -eq 4 ]] || fail "all four tips must be scanned: $(cat "${PROBE}/scanned")"
max="$(sort -n "${PROBE}/counts" | tail -n 1)"
# Main checkout, the tip in flight, and its scan's common-ancestor snapshot.
[[ ${max} -le 3 ]] || fail "a four-tip push must hold one tip checkout at a time, saw ${max} worktrees"

second="$(awk '{ print $2 }' "${push_refs}" | sort | sed -n 2p)"
set +e
# The pipe stays open until the orphaned scan of the second tip has exited too.
# shellcheck disable=SC2016 # the inner shell expands its own pid and arguments
KILL_AT="${second}-${zero}" PATH="${PROBE}/bin:${PATH}" DEV_PROFILE_PUSH_REFS="${push_refs}" \
	bash -c 'echo "$$" >"${PROBE}/parent"; exec "$@"' _ "${helper}" --rules "${pack}" --target origin/main legacy.ts 2>&1 |
	cat >"${work}/out"
status=${PIPESTATUS[0]}
set -e
[[ ${status} -eq 137 ]] || fail "the push must have been killed, got ${status}: $(cat "${work}/out")"
left_dirs=("${PROBE}/tmp"/*)
[[ ${#left_dirs[@]} -eq 1 ]] || fail "a killed push must leave one mktemp dir, left: ${left_dirs[*]}"
left="$(git worktree list --porcelain | grep '^worktree ' | tail -n +2)"
[[ "${left}" == "worktree ${left_dirs[0]}/${second}-${zero}" ]] ||
	fail "a killed push must leave only the in-flight tip checkout, left: ${left}"
rm -rf "${left_dirs[0]}"
git worktree prune

# Two tips, in either scan order: both are scanned and one finding blocks.
dirty_first="" clean_first=""
for i in $(seq 1 64); do
	dirty="$(git commit-tree "topic^{tree}" -p topic -m "dirty ${i}")"
	tip="$(git commit-tree "clean^{tree}" -p clean -m "clean ${i}")"
	if [[ ${dirty} < ${tip} ]]; then dirty_first="${dirty} ${tip}"; else clean_first="${tip} ${dirty}"; fi
	[[ -z ${dirty_first} || -z ${clean_first} ]] || break
done
for pair in "${dirty_first}" "${clean_first}"; do
	read -r one two <<<"${pair}"
	printf 'refs/heads/one %s refs/heads/one %s\nrefs/heads/two %s refs/heads/two %s\n' \
		"${one}" "${zero}" "${two}" "${zero}" >"${push_refs}"
	rm "${PROBE}/scanned"
	PATH="${PROBE}/bin:${PATH}" DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts added.ts
	[[ ${status} -eq 1 ]] || fail "a finding in either of two tips must block, got ${status}: $(cat "${work}/out" "${work}/err")"
	for tip in "${one}" "${two}"; do
		grep -q -- "/${tip}-${zero}\$" "${PROBE}/scanned" || fail "tip ${tip} was not scanned"
	done
done

# A previously published finding remains inherited beside an import-only edit.
git switch -q -c published-replacement topic
printf 'import type { Existing } from "./types";\n' >legacy.ts
git show topic:legacy.ts >>legacy.ts
git add legacy.ts
git commit -q -m import-only
printf 'refs/heads/published %s refs/heads/published %s\n' "$(git rev-parse HEAD)" "$(git rev-parse topic)" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts added.ts
[[ ${status} -eq 0 ]] || fail "an unchanged published finding beside an import must pass, got ${status}: $(cat "${work}/out" "${work}/err")"
printf 'export const newFinding = () => dangerouslyRun("fresh-published");\n' >>legacy.ts
# The same snippet on a new path is also new, never inherited across files.
git show topic:added.ts >copied.ts
git add legacy.ts copied.ts
git commit -q -m new-findings
printf 'refs/heads/published %s refs/heads/published %s\n' "$(git rev-parse HEAD)" "$(git rev-parse topic)" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts copied.ts
[[ ${status} -eq 1 ]] || fail "genuine additions after a published finding must block, got ${status}"
grep -q fresh-published "${work}/out" || fail "a new finding in a published path was suppressed"
grep -q './copied.ts:' "${work}/out" || fail "an identical snippet on a new path was suppressed"
# A scanner may leave snapshot files dirty. Each baseline must be checked out
# independently, and the caller's pre-existing edits must survive untouched.
real_foxguard="$(command -v foxguard)"
mkdir -p "${work}/scanner-bin"
cat >"${work}/scanner-bin/foxguard" <<'SH'
#!/usr/bin/env bash
status=0
"${REAL_FOXGUARD}" "$@" || status=$?
printf '// scanner left this snapshot dirty\n' >>legacy.ts
exit "${status}"
SH
chmod +x "${work}/scanner-bin/foxguard"
printf '// caller owns this edit\n' >>legacy.ts
caller_content="$(cat legacy.ts)"
PATH="${work}/scanner-bin:${PATH}" REAL_FOXGUARD="${real_foxguard}" DEV_PROFILE_PUSH_REFS="${push_refs}" gate legacy.ts copied.ts
[[ ${status} -eq 1 ]] || fail "dirty scanner snapshots must not prevent baseline comparisons, got ${status}: $(cat "${work}/out" "${work}/err")"
[[ "$(cat legacy.ts)" == "${caller_content}" ]] || fail "baseline scans changed the caller's edits"
git restore legacy.ts

git show topic:added.ts >>added.ts
git add added.ts
git commit -q -m duplicated-finding
printf 'refs/heads/published %s refs/heads/published %s\n' "$(git rev-parse HEAD)" "$(git rev-parse topic)" >"${push_refs}"
DEV_PROFILE_PUSH_REFS="${push_refs}" gate added.ts
[[ ${status} -eq 1 ]] || fail "a second identical finding in the same path must block, got ${status}"
grep -q 'introduced 1 finding' "${work}/out" || fail "exactly the added duplicate must be introduced"
git switch -q clean

# Upstream rewrote the old code after this branch forked. Its deleted/moved
# findings are still inherited by the branch, not introduced by it.
chmod 644 untouched.ts
ancestor="$(git rev-parse HEAD)"
git switch -q -c rewritten-target
git mv legacy.ts moved-legacy.ts
git rm -q untouched.ts
git commit -q -m "upstream rewrites old paths"
git update-ref refs/remotes/origin/main HEAD
git switch -q clean
git commit -q --allow-empty -m "branch diverges from rewritten upstream"
gate legacy.ts untouched.ts
[[ ${status} -eq 0 ]] || fail "findings inherited from the common ancestor must pass after upstream moves/deletes them, got ${status}: $(cat "${work}/out" "${work}/err")"
printf 'export const added = () => dangerouslyRun("diverged-new");\n' >diverged-new.ts
gate legacy.ts untouched.ts diverged-new.ts
[[ ${status} -eq 1 ]] || fail "a genuinely new finding on a diverged branch must block, got ${status}: $(cat "${work}/out" "${work}/err")"
grep -q 'diverged-new' "${work}/out" || fail "the diverged branch's new finding was not reported"
grep -qE 'legacy-fixed|untouched-fixed' "${work}/out" && fail "upstream rewriting old code made inherited findings look introduced"
rm diverged-new.ts
git update-ref refs/remotes/origin/main "${ancestor}"
# A target with none of the new files has zero findings, not empty invalid JSON.
printf 'export const addedOnly = () => dangerouslyRun("new-only");\n' >new-only.ts
gate new-only.ts
[[ ${status} -eq 1 ]] || fail "an all-new input must be compared, got ${status}: $(cat "${work}/err")"
grep -q new-only "${work}/out" || fail "the all-new finding was not reported"
rm new-only.ts

# A target the repository does not have, and a call without one, fail closed.
gate --target origin/nope legacy.ts
[[ ${status} -eq 2 ]] || fail "an unknown target must fail closed, got ${status}"
unrelated="$(git commit-tree "HEAD^{tree}" -m "unrelated target")"
git update-ref refs/remotes/origin/unrelated "${unrelated}"
gate --target origin/unrelated legacy.ts
[[ ${status} -eq 2 ]] || fail "a target without a common ancestor must fail closed, got ${status}"
grep -q 'could not find a common ancestor' "${work}/err" || fail "missing ancestry must explain why the baseline is unavailable"
set +e
"${helper}" --rules "${pack}" legacy.ts >"${work}/out" 2>"${work}/err"
status=$?
set -e
[[ ${status} -eq 2 ]] || fail "a call without --target must fail closed, got ${status}"
grep -q 'usage:' "${work}/err" || fail "a call without --target must explain itself"

# A file foxguard cannot parse at the target contributes no findings there, and
# only that file: findings the target's parseable files carry stay suppressed.
# `export const = (;` is invalid TypeScript, which foxguard skips as a parse error. (This
# fixture once used `export type * from`; the zachbornheimer/foxguard fork the profile
# pins parses that, so it no longer exercised the skip.)
git switch -q -c unparseable-target origin/main
printf 'export const = (;\n' >skipped.ts
git add skipped.ts
git commit -q -m "target with an unparseable file"
git update-ref refs/remotes/origin/unparseable-target HEAD
git switch -q -c parseable-branch
gate_unparseable_target() { gate --target origin/unparseable-target "$@"; }

printf 'export const parsed = 1;\n' >skipped.ts
gate_unparseable_target skipped.ts
[[ ${status} -eq 0 ]] || fail "a clean branch over an unparseable target file must pass, got ${status}: $(cat "${work}/out" "${work}/err")"

printf 'export const parsed = () => dangerouslyRun("newly-parseable");\n' >skipped.ts
gate_unparseable_target skipped.ts
[[ ${status} -eq 1 ]] || fail "a finding in a newly parseable file must be introduced, got ${status}: $(cat "${work}/out" "${work}/err")"
grep -q 'newly-parseable' "${work}/out" || fail "the newly parseable file's finding was not reported: $(cat "${work}/out")"

printf 'export const parsed = 1;\n' >skipped.ts
gate_unparseable_target legacy.ts skipped.ts
[[ ${status} -eq 0 ]] || fail "a parseable target file's finding must stay suppressed beside an unparseable one, got ${status}: $(cat "${work}/out" "${work}/err")"
grep -q 'legacy-fixed' "${work}/out" && fail "a finding the target's parseable file carries was reported"

# The branch breaks the parse of a file the target scans: only the branch skipped it.
printf 'export const = (;\n' >legacy.ts
gate_unparseable_target legacy.ts
[[ ${status} -eq 2 ]] || fail "an unparseable branch file must fail closed, got ${status}: $(cat "${work}/out" "${work}/err")"

# Inherited parse failures remain informational rather than blocking.
printf 'export const = (;\n' >skipped.ts
gate_unparseable_target skipped.ts
[[ ${status} -eq 0 ]] || fail "an inherited skipped file must pass, got ${status}: $(cat "${work}/out" "${work}/err")"
grep -q 'not scanned on the common ancestor either' "${work}/err" || fail "an inherited skipped file must be reported"
echo "ok foxguard-introduced fixture"

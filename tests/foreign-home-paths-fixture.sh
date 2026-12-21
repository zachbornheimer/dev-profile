#!/usr/bin/env bash
# The foreign-home-paths push judge against real git: a push may not add an absolute home path, in a line or as
# a symlink target, but a file that already holds one can still be edited, and a relative target passes.
# Usage: foreign-home-paths-fixture.sh [<repo root>]
set -euo pipefail

root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${work}"' EXIT
judge="${root}/bin/dev-profile-foreign-home-paths"

fail() {
	echo "FAIL foreign-home-paths: $*" >&2
	[[ ! -f "${work}/output.txt" ]] || sed 's/^/  | /' "${work}/output.txt" >&2
	exit 1
}

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
origin="${work}/origin.git"
git init -q --bare -b main "${origin}"
repo="${work}/repo"
git clone -q "${origin}" "${repo}" 2>/dev/null
cd "${repo}"
git config commit.gpgsign false
mkdir -p app docs
printf 'legacy: /home/old/tool/bin\n' >app/legacy.conf
printf 'x\n' >app/real.ts
git add -A && git commit -qm base && git push -q origin HEAD:main
git remote set-head origin main >/dev/null
git switch -q -c feature

run_judge() { "${judge}" "$@" >"${work}/output.txt" 2>&1; }
commit() { git add -A && git commit -qm "$1"; }
expect_pass() { run_judge "$@" || fail "must pass: $*"; }
expect_fail() { # <needle> <file>...
	local needle="$1"
	shift
	if run_judge "$@"; then fail "must fail: $*"; fi
	grep -Fq -- "${needle}" "${work}/output.txt" || fail "the failure must name '${needle}'"
}

# A file that already holds a literal can be edited: only added lines are judged.
printf 'legacy: /home/old/tool/bin\n# a comment\n' >app/legacy.conf
commit "edit a file that holds an old literal"
expect_pass app/legacy.conf

# An added literal fails, for either OS's home, and the failure names the line.
printf 'x\nHOME_DIR=/home/user/Developer\n' >app/real.ts
commit "add a linux home"
expect_fail "/home/user/Developer" app/real.ts
printf 'x\nHOME_DIR=/Users/someone/Developer\n' >app/real.ts
commit "add a mac home"
expect_fail "/Users/someone/Developer" app/real.ts

# Portable spellings and placeholders pass.
printf 'x\nA="$HOME/Developer"\nB=~/Developer\nC={{ env.HOME }}/d\nD=/Users/<name>/d\nE=/Users/Shared/d\n' >app/real.ts
commit "portable spellings"
expect_pass app/real.ts

# A deliberate literal carries the marker.
printf 'x\nF=/home/user/x # portable-home-ok: sandbox fixture\n' >app/real.ts
commit "marked literal"
expect_pass app/real.ts

# Prose and tests are exempt.
printf 'see /home/user/Developer\n' >docs/notes.md
commit "prose"
expect_pass docs/notes.md

# A symlink: an absolute target into a home fails, a relative target passes.
ln -s /home/user/Developer/target.ts app/abs-link.ts
ln -s ../app/real.ts app/rel-link.ts
commit "symlinks"
expect_fail "symlink to /home/user/Developer/target.ts" app/abs-link.ts
expect_pass app/rel-link.ts

# A directory inside a longer path is only named like a home root: a relative import, a package directory, a
# URL path. None of them is an absolute path, so none is judged.
cat >app/real.ts <<'EOF'
x
import { spawnRootSessionId } from "../task/root-session";
import page from "./home/page";
const pkg = "packages/home/index.ts";
const list = "src/Users/list.ts";
const notes = "~/root.txt";
const cause = "/root-cause.md";
const docs = "https://example.com/home/docs/";
const out = "$(pwd)/home/out/";
EOF
commit "relative segments"
expect_pass app/real.ts

# The superuser's home is still one, with or without a path below it.
printf 'x\ncd /root\n' >app/real.ts
commit "add the superuser home"
expect_fail "cd /root" app/real.ts
printf 'x\nKEY=/root/.ssh/id\n' >app/real.ts
commit "add a path below the superuser home"
expect_fail "/root/.ssh/id" app/real.ts

# A one-letter flag glued to its path still starts an absolute path.
printf 'x\nCFLAGS=-I/home/user/include\n' >app/real.ts
commit "add a home behind a compiler flag"
expect_fail "-I/home/user/include" app/real.ts
# In a push the hook saves git's pre-push stdin in DEV_PROFILE_PUSH_REFS, and the judge measures from it.
zeros=0000000000000000000000000000000000000000
refs="${work}/refs"
push_refs() { printf '%s %s %s %s\n' "$@" >"${refs}"; } # <local ref> <local sha> <remote ref> <remote sha>
judge_push() { DEV_PROFILE_PUSH_REFS="${refs}" run_judge "$@"; }

# A new branch (remote sha all zeros) is measured from the commits a remote already holds.
push_refs refs/heads/feature "$(git rev-parse HEAD)" refs/heads/feature "${zeros}"
if judge_push app/abs-link.ts; then fail "an added absolute symlink must fail on a new branch"; fi

# A literal the remote tip already holds is not the push's, even when the default branch lacks it: only what
# the push adds above that tip is judged.
printf 'HELD=/home/user/held\n' >app/held.conf
commit "a literal that gets published"
git push -q origin HEAD:refs/heads/feature
git fetch -q origin
published="$(git rev-parse HEAD)"
printf 'HELD=/home/user/held\n# a comment\n' >app/held.conf
commit "edit above the published literal"
push_refs refs/heads/feature "$(git rev-parse HEAD)" refs/heads/feature "${published}"
judge_push app/held.conf || fail "a literal the remote tip already holds must pass"
printf 'HELD=/home/user/held\n# a comment\nMORE=/home/user/more\n' >app/held.conf
commit "add a literal above the published one"
push_refs refs/heads/feature "$(git rev-parse HEAD)" refs/heads/feature "${published}"
if judge_push app/held.conf; then fail "a literal added above the remote tip must fail"; fi
grep -Fq -- "/home/user/more" "${work}/output.txt" || fail "the failure must name the added literal"
if grep -Fq -- "/home/user/held" "${work}/output.txt"; then fail "the published literal must not be named"; fi

# A branch the remote has never seen inherits what another published branch holds.
git switch -q -c topic "${published}"
printf 'HELD=/home/user/held\n# topic\n' >app/held.conf
commit "a new branch edits a file that holds a published literal"
push_refs refs/heads/topic "$(git rev-parse HEAD)" refs/heads/topic "${zeros}"
judge_push app/held.conf || fail "a literal a new branch inherited from a published branch must pass"

# A published commit pushed under a new name publishes nothing new.
push_refs refs/heads/feature "${published}" refs/heads/backup "${zeros}"
judge_push app/held.conf || fail "a published commit pushed under a new name must pass"

# A rewritten branch (its remote tip is not an ancestor of the pushed tip) inherits published history too.
git switch -q -c side origin/main
printf 'y\n' >app/side.ts
commit "the tip the remote holds"
git push -q origin HEAD:refs/heads/side
git fetch -q origin
old_side="$(git rev-parse HEAD)"
git reset -q --hard "${published}"
printf 'HELD=/home/user/held\n# side\n' >app/held.conf
commit "the branch moved onto a published branch"
push_refs refs/heads/side "$(git rev-parse HEAD)" refs/heads/side "${old_side}"
judge_push app/held.conf || fail "a literal a rewritten branch inherited must pass"
zeros=0000000000000000000000000000000000000000

echo "ok foreign-home-paths"

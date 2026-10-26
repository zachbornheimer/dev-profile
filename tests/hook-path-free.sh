#!/usr/bin/env bash
# Every hook runs its hk steps in one process that may be git, launchd or cron: none of those
# carries the profile bin directory on PATH the way a login shell does. The hook must add it
# itself, then a commit in a repo under ~/Developer/Personal with an empty PATH finds every
# dev-profile-* helper the steps call by bare name. Two direct cases cover the class for callers
# outside git: the wrapper the editor runs on save, and a script through the symlinked bin
# directory dprint's exec plugin names.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
live_home="$HOME"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

fail() {
	echo "FAIL hook-path-free: $*" >&2
	exit 1
}

export HOME="$scratch/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export MISE_DATA_DIR="$scratch/mise-data"
export MISE_STATE_DIR="$scratch/mise-state"
export MISE_CACHE_DIR="$scratch/mise-cache"
export GIT_CONFIG_NOSYSTEM=1
unset MISE_GLOBAL_CONFIG_FILE MISE_TRUSTED_CONFIG_PATHS GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM
[ "$HOME" != "$live_home" ] || fail "scratch HOME is the live HOME"

# A deployed dev-profile at the path the hook commands name.
bin_dir="$HOME/.local/share/dev-profile/bin"
checkout="$HOME/Developer/Personal/dev-profile"
mkdir -p "$checkout" "$HOME/.config/mise/conf.d" "$HOME/Developer/Personal/sample"
tar -C "$root" --exclude=.git -cf - . | tar -C "$checkout" -xf -
ln -s "$checkout/profile" "$HOME/.config/mise/conf.d/dev-profile"
(cd "$HOME" && mise dot apply --yes) >"$scratch/apply.out" 2>&1 || {
	cat "$scratch/apply.out" >&2
	fail "mise dot apply --yes exited nonzero"
}
[ -x "$bin_dir/dev-profile-php-fmt" ] || fail "$bin_dir is not deployed"

# Only the steps this fixture judges, all dev-profile-* helpers called by bare name. The install
# resolution needs the network once per hk version; `mise exec hk --` caches it after that.
cat >"$scratch/hk-config.pkl" <<'PKL'
amends "package://github.com/jdx/hk/releases/download/v2.5.0/hk@2.5.0#/Config.pkl"
hooks {
  ["pre-commit"] {
    steps {
      ["commit-msg"] { check = "dev-profile-commit-msg {{commit_msg_file}}" }
      ["no-commit-to-default-branch"] { check = "dev-profile-no-commit-to-default-branch" }
      ["shebang-fix"] { fix = "dev-profile-shebang-scripts-executable {{files}}" }
      ["noop-fix"] { fix = "dev-profile-fix true" }
    }
  }
}
PKL
export HK_CONFIG_DIR="$scratch/hk-config"

# The hook names its own PATH extension, in every entry that starts hk.
hooks="$(git config --file "$checkout/gitconfig" --get-regexp '^hook\.hk-.*\.command$')"
[ -n "$hooks" ] || fail "no hook.hk-*.command in the deployed gitconfig"
while IFS= read -r line; do
	[[ "$line" == *'${PATH}:${HOME}/.local/share/dev-profile/bin'* ]] ||
		fail "${line%% *} does not put the dev-profile bin directory on PATH"
done <<<"$hooks"

git_bin="$(mise which git 2>/dev/null || command -v git || true)"
git_dir="$(dirname "$git_bin")"
bare_path="$git_dir:/usr/bin:/bin"
dprint_bin="$(command -v dprint || mise which dprint 2>/dev/null || true)"
[ -n "$dprint_bin" ] || fail "dprint is not installed"
bare_path="$bare_path:$(dirname "$dprint_bin")"

printf '#!/bin/sh\necho 1;\n' >"$HOME/Developer/Personal/sample/run.sh"
chmod -x "$HOME/Developer/Personal/sample/run.sh"
git init -q -b feat "$HOME/Developer/Personal/sample"
git -C "$HOME/Developer/Personal/sample" add run.sh

# env -i: no PATH of this shell, no mise shims. Only git's own directory and the two system dirs.
status=0
env -i HOME="$HOME" XDG_CONFIG_HOME="$HOME/.config" PATH="$bare_path" \
	HK=1 HK_CONFIG_DIR="$scratch/hk-config" MISE_DATA_DIR="$scratch/mise-data" \
	GIT_CONFIG_GLOBAL="$HOME/.config/git/dev-profile.gitconfig" \
	GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid \
	GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid \
	"$git_bin" -C "$HOME/Developer/Personal/sample" -c commit.gpgsign=false commit -qm "feat: fixture" >"$scratch/commit.out" 2>&1 || status=$?
if grep -q 'command not found' "$scratch/commit.out"; then
	cat "$scratch/commit.out" >&2
	fail "a hook step could not find its dev-profile helper"
fi
[ "$status" -eq 0 ] || {
	cat "$scratch/commit.out" >&2
	fail "commit exited $status"
}
for step in dev-profile-commit-msg dev-profile-no-commit-to-default-branch dev-profile-shebang-scripts-executable; do
	grep -q "$step" "$scratch/commit.out" || {
		cat "$scratch/commit.out" >&2
		fail "step $step did not run"
	}
done
# The fixers ran, not just resolved: the shebang file is executable and the commit landed.
[ -x "$HOME/Developer/Personal/sample/run.sh" ] || fail "dev-profile-shebang-scripts-executable did not run"

# The direct caller class: the wrapper the editor runs on save with no bin on PATH.
src=$'<?php\necho 1;\n'
mkdir -p "$scratch/Downloads"
printf '%s' "$src" | env -i HOME="$HOME" PATH="/usr/bin:/bin" \
	"$bin_dir/dev-profile-php-fmt" --stdin-path "$scratch/Downloads/test.php" >"$scratch/out.txt" || {
	fail "dev-profile-php-fmt exited $? with PATH=/usr/bin:/bin"
}
out="$(cat "$scratch/out.txt")"
[[ "$out"$'\n' == "$src" ]] || fail "dev-profile-php-fmt changed or lost the input"

# ... and the same script through a symlinked bin dir, as dprint's exec plugin names it.
ln -s "$checkout/bin" "$scratch/bin"
printf '%s' "$src" | env -i HOME="$HOME" PATH="/usr/bin:/bin" \
	"$scratch/bin/dev-profile-php-fmt" --stdin-path "$scratch/Downloads/test.php" >/dev/null ||
	fail "dev-profile-php-fmt via a linked bin dir"

echo "ok hook-path-free"

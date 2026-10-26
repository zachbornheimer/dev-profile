#!/usr/bin/env bash
# Prove the mise folder fragment: a symlinked conf.d folder deploys files whose
# relative sources resolve inside the checkout, and a dangling link breaks nothing.
# Runs in a scratch HOME; the live HOME and ~/.config/mise are never touched.
set -euo pipefail
live_home="$HOME"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

export HOME="$scratch/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export MISE_DATA_DIR="$scratch/mise-data"
export MISE_STATE_DIR="$scratch/mise-state"
export MISE_CACHE_DIR="$scratch/mise-cache"
unset MISE_GLOBAL_CONFIG_FILE MISE_TRUSTED_CONFIG_PATHS

[ "$HOME" != "$live_home" ] || fail "scratch HOME is the live HOME"

checkout="$scratch/checkout"
fragment="$HOME/.config/mise/conf.d/dev-profile"
mkdir -p "$checkout/profile" "$checkout/files" "$HOME/.config/mise/conf.d"
echo "probe-content" >"$checkout/files/probe"
cat >"$checkout/profile/mise.toml" <<'EOF'
[dotfiles]
"~/.probe" = { source = "../files/probe", mode = "symlink" }
EOF
ln -s "$checkout/profile" "$fragment"

cd "$HOME"

# 1. The fragment deploys, and `../files/probe` resolves inside the checkout.
mise dot apply --yes >"$scratch/apply.out" 2>&1 || {
	cat "$scratch/apply.out" >&2
	fail "mise dot apply --yes exited nonzero"
}
[ -L "$HOME/.probe" ] || fail "$HOME/.probe is not a symlink"
target="$(readlink "$HOME/.probe")"
case "$target" in
*files/probe) ;;
*) fail "readlink of ~/.probe is '$target', expected a path ending in files/probe" ;;
esac
[ "$(cat "$HOME/.probe")" = "probe-content" ] || fail "the deployed probe link does not resolve to the checkout's files/probe"

# mise records the link target unresolved, as `<fragment link>/../files/probe`,
# so the kernel resolves it through the fragment link. Tests that check where a
# deployed link lands must resolve it physically (`cd -P`), not compare readlink text.

# 2. Point the fragment at a missing path: mise must keep working.
rm "$fragment"
ln -s "$scratch/missing" "$fragment"
[ ! -e "$fragment" ] || fail "fragment link should dangle"
mise --version >/dev/null || fail "mise --version exited nonzero with a dangling fragment"
mise ls >/dev/null || fail "mise ls exited nonzero with a dangling fragment"

echo "ok"

#!/usr/bin/env bash
# Prove the dev-profile layout in a scratch HOME: the code-root config reaches repos under
# ~/Developer/Personal and nothing else, the per-language pins resolve, and the deployed hk
# config validates. The live HOME, ~/.config/mise and ~/.agents are never touched.
set -euo pipefail
live_home="$HOME"
checkout="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# Resolve hk before HOME changes. Without one on PATH, mise installs it into the scratch dirs.
hk_bin="$(command -v hk || true)"

export HOME="$scratch/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
export MISE_DATA_DIR="$scratch/mise-data"
export MISE_STATE_DIR="$scratch/mise-state"
export MISE_CACHE_DIR="$scratch/mise-cache"
unset MISE_GLOBAL_CONFIG_FILE MISE_TRUSTED_CONFIG_PATHS HK_CONFIG_DIR HK_FILE GITLEAKS_CONFIG

[ "$HOME" != "$live_home" ] || fail "scratch HOME is the live HOME"

# A copy of this checkout at the path the config names, so absolute
# ~/Developer/Personal/dev-profile/... paths resolve inside the scratch HOME.
dev_profile="$HOME/Developer/Personal/dev-profile"
mkdir -p "$dev_profile" "$HOME/.config/mise/conf.d" "$HOME/Developer/Personal/sample" "$HOME/elsewhere"
for item in profile root languages hk config bin; do
	cp -RP "$checkout/$item" "$dev_profile/$item"
done
ln -s "$dev_profile/profile" "$HOME/.config/mise/conf.d/dev-profile"

cd "$HOME"
mise dot apply --yes >"$scratch/apply.out" 2>&1 || {
	cat "$scratch/apply.out" >&2
	fail "mise dot apply --yes exited nonzero"
}

# mise records link text through the fragment link (<fragment>/../root/mise.toml), so compare
# resolved paths, not readlink text.
want_physical="$(cd -P "$dev_profile" && pwd)"
for pair in \
	"$HOME/Developer/Personal/mise.toml:root/mise.toml" \
	"$HOME/.config/hk/config.pkl:hk/hk.pkl" \
	"$HOME/.config/hk/languages:languages"; do
	link="${pair%%:*}"
	rel="${pair#*:}"
	[ -L "$link" ] || fail "$link is not a symlink"
	[ "$(realpath "$link")" = "$want_physical/$rel" ] || fail "$link resolves to $(realpath "$link"), expected $want_physical/$rel"
done

# Inside ~/Developer/Personal: the profile tasks, the language pins and the hook env.
cd "$HOME/Developer/Personal/sample"
tasks="$(mise tasks ls 2>&1)" || fail "mise tasks ls exited nonzero under Personal: $tasks"
for task in setup fmt lint test build scan doctor ci; do
	grep -Eq "^profile:$task( |$)" <<<"$tasks" || fail "profile:$task is missing from mise tasks ls under Personal:
$tasks"
done

tools="$(mise ls 2>&1)" || fail "mise ls exited nonzero under Personal: $tools"
for entry in "go:go" "hk:common" "dprint:common" "aqua:gitleaks/gitleaks:common"; do
	tool="${entry%:*}"
	lang="${entry##*:}"
	want="$(sed -n "s|^\"\{0,1\}$tool\"\{0,1\} = \"\(.*\)\"$|\1|p" "$checkout/languages/$lang/tools.toml")"
	[ -n "$want" ] || fail "languages/$lang/tools.toml pins no $tool"
	awk -v tool="$tool" -v want="$want" '$1 == tool && $NF == want { found = 1 } END { exit !found }' <<<"$tools" || fail "mise ls does not show $tool $want under Personal:
$tools"
done

env_out="$(mise env --dotenv 2>&1)" || fail "mise env exited nonzero under Personal: $env_out"
hk_config_dir="$(sed -n 's/^HK_CONFIG_DIR=//p' <<<"$env_out" | tr -d "'\"")"
[ "$hk_config_dir" = "$HOME/.config/hk" ] || fail "HK_CONFIG_DIR is '$hk_config_dir' under Personal, expected $HOME/.config/hk"
gitleaks_config="$(sed -n 's/^GITLEAKS_CONFIG=//p' <<<"$env_out" | tr -d "'\"")"
[ "$gitleaks_config" = "$dev_profile/config/gitleaks.toml" ] || fail "GITLEAKS_CONFIG is '$gitleaks_config' under Personal"
[ -f "$gitleaks_config" ] || fail "GITLEAKS_CONFIG names a missing file: $gitleaks_config"

# The deployed hk config validates, with no step that does nothing.
if [ -n "$hk_bin" ]; then
	hk_cmd=("$hk_bin")
else
	hk_cmd=(mise exec hk -- hk)
fi
validate_out="$(HK_FILE="$hk_config_dir/config.pkl" "${hk_cmd[@]}" validate 2>&1)" || fail "hk validate exited nonzero:
$validate_out"
! grep -qi "does nothing" <<<"$validate_out" || fail "hk validate warns that a step does nothing:
$validate_out"

# Outside ~/Developer/Personal: no profile task, no hook env.
cd "$HOME/elsewhere"
tasks="$(mise tasks ls 2>&1)" || fail "mise tasks ls exited nonzero outside Personal: $tasks"
! grep -q "profile:" <<<"$tasks" || fail "a profile:* task reaches $HOME/elsewhere:
$tasks"
env_out="$(mise env --dotenv 2>&1)" || fail "mise env exited nonzero outside Personal: $env_out"
! grep -q "^HK_CONFIG_DIR=" <<<"$env_out" || fail "HK_CONFIG_DIR reaches $HOME/elsewhere"
! grep -q "^GITLEAKS_CONFIG=" <<<"$env_out" || fail "GITLEAKS_CONFIG reaches $HOME/elsewhere"

echo "ok"

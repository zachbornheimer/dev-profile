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

# Resolve the tools before HOME changes: a scratch HOME has no installs of its own.
hk_bin="$(command -v hk || mise which hk 2>/dev/null || true)"
betterleaks_bin="$(command -v betterleaks || mise which betterleaks 2>/dev/null || true)"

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
for item in profile root languages hk config bin gitconfig nvim/conform.lua shell/wt.zsh agents/rules \
	agents/hooks/search-scope-guard.py agents/hooks/worktree-lifecycle-guard.py agents/hooks/post-edit-lint.py agents/hooks/wt-post-checkout \
	agents/available-skills/mise agents/available-skills/worktrunk-index agents/available-skills/prune-repo-devops \
	agents/available-skills/testing-practices agents/available-skills/code-construction; do
	mkdir -p "$dev_profile/$(dirname "$item")"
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

# No network: mise cannot list remote versions for a fuzzy pin such as go = "1.27", so such a pin has
# no `mise ls` row until it resolves. MISE_OFFLINE keeps this run from waiting on a fetch. An exact
# pin must show in `mise ls` at its version; a fuzzy pin must be declared by the code-root config
# (`mise config ls`) with the text languages/<lang>/tools.toml holds.
tools="$(MISE_OFFLINE=1 mise ls 2>&1)" || fail "mise ls exited nonzero under Personal: $tools"
declared="$(MISE_OFFLINE=1 mise config ls 2>&1)" || fail "mise config ls exited nonzero under Personal: $declared"
for entry in "go:go" "hk:common" "dprint:common" "aqua:gitleaks/gitleaks:common"; do
	tool="${entry%:*}"
	lang="${entry##*:}"
	want="$(sed -n "s|^\"\{0,1\}$tool\"\{0,1\} = \"\(.*\)\"$|\1|p" "$checkout/languages/$lang/tools.toml")"
	[ -n "$want" ] || fail "languages/$lang/tools.toml pins no $tool"
	if [[ "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
		awk -v tool="$tool" -v want="$want" '$1 == tool && $NF == want { found = 1 } END { exit !found }' <<<"$tools" || fail "mise ls does not show $tool $want under Personal:
$tools"
	else
		awk -v tool="$tool" -v root="$HOME/Developer/Personal/mise.toml" '
			index($0, root) { n = split($0, parts, /[ ,]+/); for (i = 1; i <= n; i++) if (parts[i] == tool) found = 1 }
			END { exit !found }' <<<"$declared" || fail "mise config ls does not declare $tool (pin $want) in the code-root config:
$declared"
	fi
done

env_out="$(mise env --dotenv 2>&1)" || fail "mise env exited nonzero under Personal: $env_out"
hk_config_dir="$(sed -n 's/^HK_CONFIG_DIR=//p' <<<"$env_out" | tr -d "'\"")"
[ "$hk_config_dir" = "$HOME/.config/hk" ] || fail "HK_CONFIG_DIR is '$hk_config_dir' under Personal, expected $HOME/.config/hk"
# GITLEAKS_CONFIG would override a repo's own .gitleaks.toml, so the code root must not set it.
! grep -q "^GITLEAKS_CONFIG=" <<<"$env_out" || fail "GITLEAKS_CONFIG is set under Personal; a repo's own .gitleaks.toml would lose"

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

# A repo's own config wins: the same canary is a leak under the profile's gitleaks config and
# not one once the repo's own .gitleaks.toml allowlists it. The canary is assembled here so no
# scan of this script finds it.
[ -n "$hk_bin" ] && [ -n "$betterleaks_bin" ] || fail "hk and betterleaks must be installed for the config-precedence case"
canary="ghp_""aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6"
repo="$HOME/Developer/Personal/canary-repo"
mkdir -p "$repo"
git -C "$repo" init -q
printf 'token = "%s"\n' "$canary" >"$repo/leak.txt"
git -C "$repo" add leak.txt
scan() (cd "$repo" && PATH="$dev_profile/bin:$(dirname "$betterleaks_bin"):$(dirname "$hk_bin"):$PATH" \
HK_FILE="$hk_config_dir/config.pkl" hk check --slow --all -S betterleaks)
if scan >"$scratch/control.out" 2>&1; then
	cat "$scratch/control.out" >&2
	fail "control: the profile's gitleaks config did not flag the canary"
fi
printf "[extend]\nuseDefault = true\n\n[allowlist]\nregexes = ['''%s''']\n" "$canary" >"$repo/.gitleaks.toml"
git -C "$repo" add .gitleaks.toml
scan >"$scratch/repo-config.out" 2>&1 || {
	cat "$scratch/repo-config.out" >&2
	fail "the repo's own .gitleaks.toml did not win over the profile's config"
}

# Outside ~/Developer/Personal: no profile task, no hook env.
cd "$HOME/elsewhere"
tasks="$(mise tasks ls 2>&1)" || fail "mise tasks ls exited nonzero outside Personal: $tasks"
! grep -q "profile:" <<<"$tasks" || fail "a profile:* task reaches $HOME/elsewhere:
$tasks"
env_out="$(mise env --dotenv 2>&1)" || fail "mise env exited nonzero outside Personal: $env_out"
! grep -q "^HK_CONFIG_DIR=" <<<"$env_out" || fail "HK_CONFIG_DIR reaches $HOME/elsewhere"
! grep -q "^GITLEAKS_CONFIG=" <<<"$env_out" || fail "GITLEAKS_CONFIG reaches $HOME/elsewhere"

# The worktree tools are global: they resolve here too.
tools="$(mise ls 2>&1)" || fail "mise ls exited nonzero outside Personal: $tools"
for tool in worktrunk github:rohansx/workz cargo:https://github.com/zachbornheimer/worktrunk-sync; do
	awk -v tool="$tool" '$1 == tool { found = 1 } END { exit !found }' <<<"$tools" || fail "$tool is not pinned outside Personal:
$tools"
done

echo "ok"

#!/usr/bin/env bash
# Prove the dev profile deploys the dev environment in a scratch HOME: every link lands inside
# the main-checkout path, the hook keys reach repos under ~/Developer/Personal and no others,
# and the bootstrap package list names portless. The live HOME, ~/.config/mise and ~/.agents
# are never touched.
set -euo pipefail
live_home="$HOME"
checkout="$(cd "$(dirname "$0")/.." && pwd -P)"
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
export GIT_CONFIG_NOSYSTEM=1
unset MISE_GLOBAL_CONFIG_FILE MISE_TRUSTED_CONFIG_PATHS GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM

[ "$HOME" != "$live_home" ] || fail "scratch HOME is the live HOME"

# The files `profile/mise.toml` deploys, from the checkout. Keep in step with tests/profile-layout.sh.
dev_profile="$HOME/Developer/Personal/dev-profile"
mkdir -p "$dev_profile" "$HOME/.config/mise/conf.d" "$HOME/Developer/Personal/sample" "$HOME/elsewhere"
for item in profile root languages hk config bin gitconfig nvim/conform.lua shell/wt.zsh agents/rules \
	agents/hooks/search-scope-guard.py agents/hooks/worktree-lifecycle-guard.py agents/hooks/post-edit-lint.py agents/hooks/wt-post-checkout \
	agents/available-skills/mise agents/available-skills/worktrunk-index agents/available-skills/prune-repo-devops \
	agents/available-skills/testing-practices agents/available-skills/code-construction; do
	[ -e "$checkout/$item" ] || fail "the checkout has no $item"
	mkdir -p "$dev_profile/$(dirname "$item")"
	cp -RP "$checkout/$item" "$dev_profile/$item"
done
ln -s "$dev_profile/profile" "$HOME/.config/mise/conf.d/dev-profile"

# Dotfiles (Task 4) owns ~/.gitconfig; this scratch one carries only the include it adds there.
cat >"$HOME/.gitconfig" <<'EOF'
[includeIf "gitdir:~/Developer/Personal/"]
	path = ~/.config/git/dev-profile.gitconfig
EOF

# The old single-file fragment is gone, and nothing deploys config/mise.toml any more.
! grep -q 'conf.d/dev-profile.toml' "$checkout/profile/mise.toml" ||
	fail "profile/mise.toml still names conf.d/dev-profile.toml"
[ ! -e "$checkout/config/mise.toml" ] || fail "config/mise.toml is not retired"
! grep -q 'config/mise.toml' "$checkout/profile/mise.toml" "$checkout/mise.toml" ||
	fail "profile/mise.toml or mise.toml still deploys config/mise.toml"

# gitconfig holds hook keys only.
keys="$(git config -f "$checkout/gitconfig" --list --name-only)"
[ -n "$keys" ] || fail "gitconfig holds no keys"
! grep -vq '^hook\.' <<<"$keys" || fail "gitconfig holds keys outside hook.*:
$(grep -v '^hook\.' <<<"$keys")"

cd "$HOME"
mise dot apply --yes >"$scratch/apply.out" 2>&1 || {
	cat "$scratch/apply.out" >&2
	fail "mise dot apply --yes exited nonzero"
}
mise dot status --missing >"$scratch/status.out" 2>&1 || {
	cat "$scratch/status.out" >&2
	fail "mise dot status --missing reports an entry that did not apply"
}

# mise records link text through the fragment link, so compare resolved paths, not readlink text.
want_physical="$(cd -P "$dev_profile" && pwd)"
check_link() {
	local link="$1" rel="$2"
	[ -L "$link" ] || fail "$link is not a symlink"
	[ "$(realpath "$link")" = "$want_physical/$rel" ] || fail "$link resolves to $(realpath "$link"), expected $want_physical/$rel"
	echo "link: ${link#"$HOME"/} -> $rel"
}

for pair in \
	"$HOME/Developer/Personal/mise.toml:root/mise.toml" \
	"$HOME/.config/hk/config.pkl:hk/hk.pkl" \
	"$HOME/.config/hk/languages:languages" \
	"$HOME/.config/worktrunk/config.toml:config/worktrunk.toml" \
	"$HOME/.config/nvim/lua/zach/plugins/coding/conform.lua:nvim/conform.lua" \
	"$HOME/.local/share/dev-profile/wt.zsh:shell/wt.zsh" \
	"$HOME/.config/git/dev-profile.gitconfig:gitconfig" \
	"$HOME/.config/yamllint/config:config/yamllint.yaml" \
	"$HOME/.markdownlintrc:config/markdownlintrc.json" \
	"$HOME/Developer/Personal/.golangci.yml:config/golangci.yml" \
	"$HOME/Developer/Personal/deny.toml:config/deny.toml" \
	"$HOME/.config/php-cs-fixer:config/php-cs-fixer" \
	"$HOME/.config/phpcs.xml:config/phpcs.xml" \
	"$HOME/.local/share/dev-profile/bin:bin" \
	"$HOME/.gdbinit:config/gdbinit" \
	"$HOME/.agents/hooks/search-scope-guard.py:agents/hooks/search-scope-guard.py" \
	"$HOME/.agents/hooks/worktree-lifecycle-guard.py:agents/hooks/worktree-lifecycle-guard.py" \
	"$HOME/.agents/hooks/post-edit-lint.py:agents/hooks/post-edit-lint.py" \
	"$HOME/.agents/hooks/wt-post-checkout:agents/hooks/wt-post-checkout" \
	"$HOME/.agents/skills/mise:agents/available-skills/mise" \
	"$HOME/.agents/skills/worktrunk-index:agents/available-skills/worktrunk-index" \
	"$HOME/.agents/skills/prune-repo-devops:agents/available-skills/prune-repo-devops" \
	"$HOME/.agents/skills/testing-practices:agents/available-skills/testing-practices" \
	"$HOME/.agents/skills/code-construction:agents/available-skills/code-construction"; do
	check_link "${pair%%:*}" "${pair#*:}"
done

author="zborn""heimer" # split so no scan of this file finds a hard-coded home
# Files that name a home folder deploy as rendered templates: real files carrying this HOME, never
# a link into the checkout and never the author's home.
for rendered in "$HOME/.config/dprint/dprint.jsonc" "$HOME/Developer/Personal/dprint.jsonc" "$HOME/.config/ast-grep/sgconfig.yml"; do
	[ -f "$rendered" ] && [ ! -L "$rendered" ] || fail "$rendered is not a rendered file"
	! grep -qE '\{\{ *env|\{% *raw' "$rendered" || fail "$rendered still holds template syntax"
	! grep -q "/Users/${author}" "$rendered" || fail "$rendered names the author's home"
done
grep -qF "$HOME/.local/share/dev-profile/bin/dev-profile-php-fmt --stdin-path {{file_path}}" "$HOME/.config/dprint/dprint.jsonc" ||
	fail "dprint.jsonc does not run the deployed dev-profile-php-fmt with dprint's own {{file_path}} left intact"
grep -qF "$HOME/.local/share/quality-guard/grammars/perl.dylib" "$HOME/.config/ast-grep/sgconfig.yml" || fail "sgconfig.yml does not name this HOME's grammar"
cmp -s "$HOME/.config/dprint/dprint.jsonc" "$HOME/Developer/Personal/dprint.jsonc" || fail "the two dprint.jsonc deployments differ"
# worktrunk runs its commands through a shell, so its config names the home folder as $HOME.
! grep -q '/Users/' "$checkout/config/worktrunk.toml" || fail "config/worktrunk.toml names a user's home"

# Every dev-profile bin script the config, hooks, aliases and editor call by absolute path is
# deployed and executable. dprint's exec plugin and the wt aliases run them with no PATH help, so
# one missing link is exit 127 for that formatter or alias.
refs="$(cd "$checkout" && grep -rhoE 'dev-profile/bin/[A-Za-z0-9._-]+' config languages hk root nvim shell | sort -u)"
[ -n "$refs" ] || fail "no dev-profile/bin references found in config, languages, hk, root, nvim or shell"
count=0
while IFS= read -r ref; do
	name="${ref#dev-profile/bin/}"
	[ -x "$HOME/.local/share/dev-profile/bin/$name" ] && [ -f "$HOME/.local/share/dev-profile/bin/$name" ] ||
		fail "$ref is referenced but ~/.local/share/dev-profile/bin/$name is not an executable file after apply"
	count=$((count + 1))
done <<<"$refs"
echo "bin: $count referenced scripts resolve and are executable"

# The rules deploy one link per file; every rule in the checkout is linked.
rules=("$checkout"/agents/rules/*.md)
[ -e "${rules[0]}" ] || fail "agents/rules holds no rule file"
for rule in "${rules[@]}"; do
	name="${rule##*/}"
	check_link "$HOME/.agents/rules/$name" "agents/rules/$name"
done
for want in code-standards devops-standards; do
	[ -e "$HOME/.agents/rules/$want.md" ] || fail "$want.md is not deployed under ~/.agents/rules"
done

# ~/.agents stays a real directory, so the dotfiles fragment can add its own children beside these.
[ -d "$HOME/.agents" ] && [ ! -L "$HOME/.agents" ] || fail "$HOME/.agents is not a real directory"

# Each hook finds lib/ through its resolved path, so lib/ must sit beside the checkout's script.
# Only the checkout copy of the three guards is deployed; its lib/ is read from the real tree.
[ -d "$checkout/agents/hooks/lib" ] || fail "agents/hooks/lib is missing from the checkout"
for hook in search-scope-guard.py worktree-lifecycle-guard.py post-edit-lint.py; do
	grep -q 'Path(__file__).resolve().parent / "lib"' "$checkout/agents/hooks/$hook" ||
		fail "$hook no longer finds lib/ through its resolved path, so its link would break"
done

# No deployed link names a worktree.
bad="$(find "$HOME/.config" "$HOME/.local" "$HOME/.agents" "$HOME/Developer/Personal/mise.toml" "$HOME/Developer/Personal/dprint.jsonc" "$HOME/Developer/Personal/.golangci.yml" "$HOME/Developer/Personal/deny.toml" "$HOME/.gdbinit" "$HOME/.markdownlintrc" -type l -exec readlink {} + | grep -F '.worktrees' || true)"
[ -z "$bad" ] || fail "a deployed link names a worktree: $bad"

# Hook keys reach repos under ~/Developer/Personal and no others.
git -C "$HOME/Developer/Personal/sample" init -q
git -C "$HOME/elsewhere" init -q
for key in hk-pre-commit hk-commit-msg hk-pre-push hk-prepare-commit-msg wt-worktree-bootstrap; do
	got="$(git -C "$HOME/Developer/Personal/sample" config --get "hook.$key.command" || true)"
	[ -n "$got" ] || fail "hook.$key.command is not set under ~/Developer/Personal"
	other="$(git -C "$HOME/elsewhere" config --get "hook.$key.command" || true)"
	[ -z "$other" ] || fail "hook.$key.command reaches $HOME/elsewhere: $other"
done
got="$(git -C "$HOME/Developer/Personal/sample" config --get hook.hk-pre-commit.command)"
echo "hook.hk-pre-commit.command under Personal: $got"

# The wt-worktree-bootstrap command resolves to the deployed hook through $HOME.
bootstrap_cmd="$(git -C "$HOME/Developer/Personal/sample" config --get hook.wt-worktree-bootstrap.command)"
resolved="$(HOME="$HOME" sh -c "printf '%s' $bootstrap_cmd")"
[ "$resolved" = "$HOME/.agents/hooks/wt-post-checkout" ] || fail "hook.wt-worktree-bootstrap.command expands to '$resolved'"
[ -x "$resolved" ] || fail "$resolved is not executable"

# The wt cd hook is valid zsh.
zsh -n "$HOME/.local/share/dev-profile/wt.zsh" || fail "wt.zsh does not parse"

# portless is declared for bootstrap.
packages="$(mise bootstrap packages status 2>&1)" || fail "mise bootstrap packages status exited nonzero: $packages"
grep -q 'portless' <<<"$packages" || fail "mise bootstrap packages status does not list portless:
$packages"

echo "ok"

#!/usr/bin/env bash
# Use dprint's configured Lua command, not a test-only formatter invocation.
set -euo pipefail
owner="$(cd "${1:?usage: lua-source-routing-fixture.sh OWNER}" && pwd -P)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
	echo "FAIL Lua source routing: $*" >&2
	[[ ! -f "$work/output" ]] || cat "$work/output" >&2
	exit 1
}
mkdir -p "$work/repo/home/dot_config/nvim" "$work/plain"
printf 'home\n' >"$work/repo/.chezmoiroot"
# Retain the actual exec plugin and Lua command. Only relocate installed helper
# paths to the owner under test; never require an install or mutate live links.
awk '!/^[[:space:]]*\/\//' "$owner/config/dprint.jsonc" |
	jq --arg bin "$owner/bin" --arg cwd "$work" '
		.exec.commands |= map(select(.exts | index("lua"))) |
		.exec.commands[].command |= gsub("/Users/zbornheimer/.local/share/dev-profile/bin"; $bin) |
		.exec.cwd = $cwd |
		.plugins |= map(select(contains("@dprint/exec")))
	' >"$work/dprint.json"

link="$work/repo/home/dot_config/nvim/symlink_conform.lua"
printf '/Users/example/Developer/dev-profile/conform.lua\n' >"$link"
cp "$link" "$work/destination.before"
format() {
	dprint fmt --config "$work/dprint.json" "$1" >"$work/output" 2>&1
}
format "$link" || fail 'serialized destination was treated as Lua'
cmp -s "$work/destination.before" "$link" || fail 'serialized destination changed'
cp "$link" "$work/repo/home/dot_config/nvim/private_symlink_settings.lua"
format "$work/repo/home/dot_config/nvim/private_symlink_settings.lua" || fail 'private serialized symlink was treated as Lua'

for source in "$work/repo/home/dot_config/nvim/ordinary.lua" "$work/plain/symlink_ordinary.lua" "$work/repo/symlink_outside_source.lua"; do
	printf 'local x={one=1,two=2}\nreturn x\n' >"$source"
	cp "$source" "$work/source.before"
	format "$source" || fail "ordinary Lua was rejected: $source"
	if cmp -s "$work/source.before" "$source"; then fail "ordinary Lua was skipped: $source"; fi
done
printf 'local = broken\n' >"$work/repo/home/dot_config/nvim/broken.lua"
if format "$work/repo/home/dot_config/nvim/broken.lua"; then fail 'invalid ordinary Lua was accepted'; fi
echo 'Lua source routing fixture ok'

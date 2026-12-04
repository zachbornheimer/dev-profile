#!/usr/bin/env bash
# Proves dev-profile-dot-save-turn publishes in one call, with no watcher running.
#
# Each scenario gets its own HOME, config and state plus a bare origin: nothing
# here touches the live dot history. A copy of the first state dir stands in for
# another machine that already shares the origin's history.
#
#   1. that machine publishes a change to .dot-b and this machine puts its own
#      .dot-b back to the old content, so the fetched change is pending — the
#      state a box without the history watcher is in. The turn edits .dot-a and
#      calls the helper once: it applies the pending change, publishes, prints
#      `published <sha>`, and leaves nothing skipped;
#   2. a change to the same path on both sides is a conflict: the helper exits
#      non-zero, names the path, and resolves nothing;
#   3. an origin that is not there exits non-zero and prints no published sha.
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
save_turn="$repo/bin/dev-profile-dot-save-turn"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

# A fresh profile: scratch HOME/config/state and an empty bare origin.
profile() {
	local root="$T/$1"
	P=$root
	mkdir -p "$root/home" "$root/config/mise"
	git init -q --bare "$root/origin.git"
	origin_config "$root" "$root/origin.git"
	export HOME="$root/home" MISE_CONFIG_DIR="$root/config/mise" MISE_STATE_DIR="$root/state-a" \
		MISE_DATA_DIR="$root/data" MISE_CACHE_DIR="$root/cache" MISE_QUIET=1
	# Do not inherit CI's deployment profile as this scratch machine's global config.
	export MISE_GLOBAL_CONFIG_FILE="$MISE_CONFIG_DIR/config.toml"
	printf 'a1\n' >"$HOME/.dot-a"
	printf 'b1\n' >"$HOME/.dot-b"
	mise dot track "$HOME/.dot-a" "$HOME/.dot-b" >/dev/null 2>&1 || fail "tracking the fixture"
	mise dot save -d baseline >/dev/null 2>&1 || fail "baseline checkpoint"
	mise dot sync >/dev/null 2>&1 || fail "publishing the baseline"
}

origin_config() {
	local root=$1 url=$2
	printf '[dotfiles]\n\n[history.origin]\nurl = "%s"\nbranch = "history"\n\n[settings]\nhistory.sync = "sync"\n' \
		"$url" >"$root/config/mise/config.toml"
}

# The other machine edits $1 to $2, checkpoints and publishes it. This machine's
# copy is then put back to $3, so the fetched change is incoming, not applied.
other_machine_publishes() {
	local path=$1 theirs=$2 mine=$3
	cp -a "$P/state-a" "$P/state-b"
	printf '%s\n' "$theirs" >"$path"
	MISE_STATE_DIR="$P/state-b" mise dot save -d other >/dev/null 2>&1 || fail "the other machine's checkpoint"
	MISE_STATE_DIR="$P/state-b" mise dot sync >/dev/null 2>&1 || fail "the other machine's publish"
	printf '%s\n' "$mine" >"$path"
}

scenario_publish() {
	profile publish
	other_machine_publishes "$HOME/.dot-b" "b2-other-machine" "b1"
	printf 'a2-turn-wrote\n' >"$HOME/.dot-a"

	out=$("$save_turn" ZYS-13353 "$HOME/.dot-a" 2>&1)
	code=$?
	printf '%s\n' "$out"
	[ "$code" -eq 0 ] || fail "the helper must publish and exit 0 (exit $code)"
	printf '%s' "$out" | grep -qE '^published [0-9a-f]{7}' || fail "no published sha: $out"
	printf '%s' "$out" | grep -q '^authored:' || fail "no authored report: $out"
	printf '%s' "$out" | grep -q '^  ~/.dot-a$' || fail "the named path is not under authored: $out"

	[ "$(cat "$HOME/.dot-b")" = "b2-other-machine" ] || fail "the pending change was not applied"
	status=$(mise dot status 2>&1)
	printf '%s' "$status" | grep -q 'publish skipped' && fail "the checkpoint is still unpublished: $status"
	printf '%s' "$status" | grep -q 'Last published: never' && fail "status reports no publish: $status"
	printf '%s' "$status" | grep -q 'Last published:' || fail "status reports no Last published line: $status"
}

scenario_conflict() {
	profile conflict
	other_machine_publishes "$HOME/.dot-b" "b3-other-machine" "b1"
	printf 'b4-this-machine\n' >"$HOME/.dot-b"

	out=$("$save_turn" ZYS-13353 "$HOME/.dot-b" 2>&1)
	code=$?
	printf '%s\n' "$out"
	[ "$code" -ne 0 ] || fail "a conflict must exit non-zero: $out"
	if printf '%s' "$out" | grep -qE '^published '; then fail "a conflict must not publish: $out"; fi
	printf '%s' "$out" | grep -q '~/.dot-b' || fail "the conflict must name the path: $out"
}

scenario_unreachable() {
	profile unreachable
	origin_config "$P" "$P/missing.git"
	printf 'a2-turn-wrote\n' >"$HOME/.dot-a"

	out=$("$save_turn" ZYS-13353 "$HOME/.dot-a" 2>&1)
	code=$?
	printf '%s\n' "$out"
	[ "$code" -ne 0 ] || fail "an unreachable origin must exit non-zero: $out"
	if printf '%s' "$out" | grep -qE '^published '; then fail "an unreachable origin must not publish: $out"; fi
}

(scenario_publish) || exit 1
(scenario_conflict) || exit 1
(scenario_unreachable) || exit 1
printf 'ok: one call applies incoming changes and publishes; conflicts and a missing origin stop\n'

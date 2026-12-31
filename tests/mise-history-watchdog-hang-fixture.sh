#!/usr/bin/env bash
# A `mise dot status` that never returns must not hold the watchdog tick forever: launchd
# starts no second tick while one runs, so a hung read stops every later restart of a dead
# watcher (measured 2026-12-01: one tick stuck for 1h22m). Stubs stand in for mise and
# launchctl; no live service is touched.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
watchdog="${WATCHDOG:-$root/bin/dev-profile-mise-history-watchdog}"
fail() {
	echo "FAIL: $*" >&2
	exit 1
}
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
unset MISE_HISTORY_LOG_DIR
mkdir -p "$HOME/Library/Logs" "$HOME/.local/state/mise/history" "$work/bin"
export MISE_HISTORY_LOG_DIR="$HOME/Library/Logs"

printf '%s\n' '#!/usr/bin/env bash' 'case "$1" in list) printf "12345\t0\tdev.mise.mise-history\n" ;; esac' 'exit 0' >"$work/bin/launchctl"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$work/bin/pgrep"
# `exec sleep` so the stub is the sleeping process and the limit's kill reaches it.
cat >"$work/bin/mise" <<'S'
#!/usr/bin/env bash
case "$*" in
'dot status') exec sleep 60 ;;
esac
exit 0
S
chmod +x "$work/bin/"*

export MISE_HISTORY_WATCHDOG_OS=Darwin MISE_HISTORY_WATCHDOG_PATH_PREFIX="$work/bin"
export MISE_HISTORY_WATCHDOG_PGREP="$work/bin/pgrep"
export MISE_HISTORY_WATCHDOG_MISE="$work/bin/mise"
export MISE_HISTORY_WATCHDOG_HEAL=/usr/bin/true MISE_HISTORY_WATCHDOG_REPAIR=/usr/bin/true
export MISE_HISTORY_WATCHDOG_READ_LIMIT_S=1

start=$SECONDS
# The outer limit only keeps an unfixed watchdog from stalling the suite for the stub's full minute.
timeout 40 bash "$watchdog" || fail "tick did not finish cleanly (a hung mise dot status held it)"
elapsed=$((SECONDS - start))
[ "$elapsed" -lt 30 ] || fail "tick took ${elapsed}s; a hung mise call was not bounded"
echo 'mise history watchdog hang: ok'

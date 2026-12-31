#!/usr/bin/env bash
# A history operation whose process tree stops making progress holds the `operation` lock
# for every other history command (2026-12-30: `mise bootstrap` waiting on a hung
# `mas list --json` for 45 minutes). The watchdog kills such a tree, and nothing else:
# not one that is still using CPU or spawning children, not one at a terminal, not a
# reused pid, not a process that is not mise. Stubs stand in for ps, lsof and launchctl;
# throwaway sleep processes are what gets killed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
watchdog="${WATCHDOG:-$root/bin/dev-profile-mise-history-watchdog}"
fail() {
	echo "FAIL: $*" >&2
	exit 1
}
work="$(mktemp -d)"
pids=()
cleanup() {
	for p in ${pids[@]+"${pids[@]}"}; do kill "$p" 2>/dev/null || true; done
	rm -rf "$work"
}
trap cleanup EXIT
export HOME="$work/home"
unset MISE_HISTORY_LOG_DIR MISE_HISTORY_REPAIR_STATE
mkdir -p "$HOME/Library/Logs" "$HOME/.local/state/mise/history" "$work/bin"
: >"$HOME/.local/state/mise/history/operation"
export MISE_HISTORY_LOG_DIR="$HOME/Library/Logs"
log="$MISE_HISTORY_LOG_DIR/mise-history-watchdog.log"

# $TABLE holds "pid ppid tty cputime lstart(5 words) command" lines; $HOLDERS the lock's openers.
cat >"$work/bin/ps" <<'S'
#!/usr/bin/env bash
case "$*" in
'-o ppid= -p '*) awk -v p="$4" '$1 == p {print $2}' "$TABLE" ;;
*) cat "$TABLE" ;;
esac
S
cat >"$work/bin/lsof" <<'S'
#!/usr/bin/env bash
cat "$HOLDERS"
S
cat >"$work/bin/launchctl" <<'S'
#!/usr/bin/env bash
case "$1" in
list) printf '%s\t0\tdev.mise.mise-history\n' "$SERVICE_PID" ;;
kickstart) echo "$*" >>"$CALLS" ;;
esac
exit 0
S
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$work/bin/pgrep"
cat >"$work/bin/date" <<'S'
#!/usr/bin/env bash
if [ "$*" = '+%s' ] && [ -n "${FAKE_NOW:-}" ]; then echo "$FAKE_NOW"; else exec /bin/date "$@"; fi
S
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$work/bin/mise"
chmod +x "$work/bin"/*
export TABLE="$work/table" HOLDERS="$work/holders" CALLS="$work/calls" SERVICE_PID=999999
# Named outright, not only on PATH: a shell with a builtin pgrep would hand the duplicate sweep real watchers.
export MISE_HISTORY_WATCHDOG_PGREP="$work/bin/pgrep"

born='Wed Dec 30 10:00:00 2026'
# Sets SPAWNED; runs in this shell so no command substitution waits on the child's pipe.
spawn() {
	sleep 60 >/dev/null 2>&1 &
	SPAWNED=$!
	pids+=("$SPAWNED")
}
row() { printf '%s %s %s %s %s %s\n' "$1" "$2" "$3" "$4" "${6:-$born}" "$5"; } # pid ppid tty cpu command [lstart]
alive() { kill -0 "$1" 2>/dev/null; }
tick() { # [stall seconds]
	MISE_HISTORY_WATCHDOG_OS=Darwin MISE_HISTORY_WATCHDOG_PATH_PREFIX="$work/bin" \
		MISE_HISTORY_WATCHDOG_MISE="$work/bin/mise" MISE_HISTORY_WATCHDOG_LSOF="$work/bin/lsof" \
		MISE_HISTORY_WATCHDOG_HEAL=/usr/bin/true MISE_HISTORY_WATCHDOG_REPAIR=/usr/bin/true \
		MISE_HISTORY_WATCHDOG_STALL_S="${1:-0}" bash "$watchdog" >/dev/null 2>&1 || true
}
reset() {
	rm -rf "$HOME/.local/state/mise-history-watchdog"
	: >"$log"
	: >"$CALLS"
}

# (a) a holder and its hung child, idle across two ticks (a timer's few centiseconds are not progress):
# both die, and one tick is not enough
reset
spawn
holder=$SPAWNED
spawn
child=$SPAWNED
echo "$holder" >"$HOLDERS"
{
	row "$holder" 1 '??' 0:20.66 'mise bootstrap --yes'
	row "$child" "$holder" '??' 0:00.10 'mas list --json'
} >"$TABLE"
tick
alive "$holder" || fail "(a) killed on the first observation"
{
	row "$holder" 1 '??' 0:20.86 'mise bootstrap --yes'
	row "$child" "$holder" '??' 0:00.10 'mas list --json'
} >"$TABLE"
tick
if alive "$holder"; then fail "(a) stalled holder survived"; fi
if alive "$child"; then fail "(a) hung child survived"; fi
grep -q "killed stalled history lock holder pid $holder" "$log" || fail "(a) kill not logged"

# (b) still inside the stall window: left alone
reset
spawn
holder=$SPAWNED
echo "$holder" >"$HOLDERS"
row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes' >"$TABLE"
tick 3600
tick 3600
alive "$holder" || fail "(b) killed before the stall window passed"

# (c) CPU advancing, then a new child: both are progress
reset
spawn
holder=$SPAWNED
spawn
child=$SPAWNED
echo "$holder" >"$HOLDERS"
row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes' >"$TABLE"
tick
row "$holder" 1 '??' 0:09.00 'mise bootstrap --yes' >"$TABLE"
tick
alive "$holder" || fail "(c) killed while using CPU"
{
	row "$holder" 1 '??' 0:09.00 'mise bootstrap --yes'
	row "$child" "$holder" '??' 0:00.00 'brew list'
} >"$TABLE"
tick
alive "$holder" || fail "(c) killed after starting a child"

# (d) a terminal, another program, and a reused pid are never killed
for case in 'ttys001|mise bootstrap --yes' '??|vim operation'; do
	reset
	spawn
	holder=$SPAWNED
	echo "$holder" >"$HOLDERS"
	row "$holder" 1 "${case%%|*}" 0:05.00 "${case#*|}" >"$TABLE"
	tick
	tick
	alive "$holder" || fail "(d) killed: $case"
done
reset
spawn
holder=$SPAWNED
echo "$holder" >"$HOLDERS"
row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes' >"$TABLE"
tick
row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes' 'Wed Dec 30 11:00:00 2026' >"$TABLE"
tick
alive "$holder" || fail "(d) killed a reused pid"

# (e) a stalled watcher is killed and the service restarted
reset
spawn
holder=$SPAWNED
echo "$holder" >"$HOLDERS"
row "$holder" 1 '??' 1-02:03:04 '/Users/x/.local/share/mise/shims/mise dot watch' >"$TABLE"
SERVICE_PID=$holder tick
SERVICE_PID=$holder tick
if alive "$holder"; then fail "(e) stalled watcher survived"; fi
grep -q '^kickstart -k ' "$CALLS" || fail "(e) service not restarted"

# (f) a sleeping machine: an hour between two ticks is not an hour of idleness
reset
spawn
holder=$SPAWNED
echo "$holder" >"$HOLDERS"
row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes' >"$TABLE"
FAKE_NOW=1000 tick 900
FAKE_NOW=4600 tick 900
alive "$holder" || fail "(f) time asleep counted as idle time"
FAKE_NOW=4900 tick 900
FAKE_NOW=5200 tick 900
if alive "$holder"; then fail "(f) holder idle across later ticks survived"; fi

# (g) `mas install` and `mas upgrade` only wait: the App Store daemon does the download outside the tree
for verb in install upgrade; do
	reset
	spawn
	holder=$SPAWNED
	spawn
	child=$SPAWNED
	echo "$holder" >"$HOLDERS"
	{
		row "$holder" 1 '??' 0:05.00 'mise bootstrap --yes'
		row "$child" "$holder" '??' 0:00.10 "/opt/homebrew/bin/mas $verb 497799835"
	} >"$TABLE"
	tick
	tick
	alive "$holder" || fail "(g) killed during mas $verb"
	alive "$child" || fail "(g) killed the mas $verb"
	MISE_HISTORY_WATCHDOG_INSTALL_STALL_S=0 tick
	if alive "$holder"; then fail "(g) mas $verb idle past the install limit survived"; fi
done

echo 'mise history watchdog stall: ok'

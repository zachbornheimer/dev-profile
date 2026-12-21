#!/usr/bin/env bash
# The watchdog must hand a failure it cannot heal to one atask objective and one
# worker run on it, and must reach a person only when no worker could be started
# or every attempt has failed.
#
# Everything the watchdog shells out to is a stub, and the atask engine runs
# against a throwaway database, so the fixture drives every branch without
# touching the live history service, the live board, or the user's notifications.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
watchdog="$root/bin/dev-profile-mise-history-watchdog"
repair="$root/bin/dev-profile-mise-history-repair"

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# atask is a mise shim here, and mise finds its tools under the real HOME, so
# the fixture calls it through a wrapper that restores HOME for that one call.
# Both lookups are checked: a tool missing from PATH used to end the fixture
# silently, and doctor could only report that the fixture failed.
real_home="$HOME"
atask_bin="$(command -v atask)" || fail 'atask is not on PATH; the profile pins it, so run mise install'
python3_bin="$(command -v python3)" || fail 'python3 is not on PATH'
pgrep_bin="$(type -P pgrep)" || fail 'pgrep is not on PATH'
python_dir="$(dirname "$python3_bin")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Checkpoints are disposable test data, independent of profile credentials.
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
git init --quiet --bare "$work/history.git"
tree="$(git --git-dir="$work/history.git" mktree </dev/null)"
tip="$(printf 'fixture\n' | GIT_CONFIG_GLOBAL=/dev/null git --git-dir="$work/history.git" commit-tree "$tree")"
git --git-dir="$work/history.git" update-ref refs/heads/main "$tip"
git --git-dir="$work/history.git" symbolic-ref HEAD refs/heads/main
git clone --quiet --bare "$work/history.git" "$work/remote.git"
export FIXTURE_HISTORY="$work/history.git" FIXTURE_REMOTE="$work/remote.git"
export HOME="$work/home"
# The watchdog honours an inherited log dir; a login shell exports the real one,
# which would send every tick's log outside this fixture's HOME.
unset MISE_HISTORY_LOG_DIR
mkdir -p "$HOME/Library/Logs" "$work/bin" "$HOME/.local/bin"
printf '%s\n' '#!/usr/bin/env bash' "export HOME=\"$real_home\"" "exec \"$atask_bin\" \"\$@\"" >"$work/bin/atask"
chmod +x "$work/bin/atask"
atask="$work/bin/atask"
# The stub directory first, then the real python3 and the system tools; launchctl
# and pgrep are stubbed so no tick can touch a real process on this machine.
export PATH="$work/bin:$python_dir:/usr/bin:/bin"
export ATASK_DB="$work/atask.db"
export ATASK_OUTPUT=json

# --- stubs ------------------------------------------------------------------
cat >"$work/bin/status-json" <<'PY'
#!/usr/bin/env python3
import json, os, re
from pathlib import Path
text = Path(os.environ['MISE_STATUS']).read_text()
match = re.search(r'last error: (.*)', text)
error = match.group(1) if match else None
print(json.dumps({'history': {
    'enabled': True, 'history_repo': os.environ['FIXTURE_HISTORY'],
    'checkpoints': 1, 'unsaved': [], 'pending_operations': 0, 'unavailable': None,
    'sync': {'origin': os.environ['FIXTURE_REMOTE'], 'branch': 'main', 'mode': 'sync',
             'last_publish': None, 'last_fetch': None, 'last_apply': None,
             'pending_applications': [], 'conflicts': [], 'declarations_changed': False,
             'last_error': error, 'failing_since': None, 'consecutive_failures': 0,
             'application_failure': None, 'validation_error': None}}}))
PY
cat >"$work/bin/mise" <<'EOF'
#!/usr/bin/env bash
case "$*" in
"dot status --json") exec status-json ;;
"dot status") cat "$MISE_STATUS" ;;
"dot conflicts") [ -f "${MISE_CONFLICTS:-}" ] && cat "$MISE_CONFLICTS" || echo "No sync conflicts" ;;
"dot sync")
	printf '%s\n' "$*" >>"$MISE_SYNC_CALLS"
	if [ -n "${FAKE_SYNC_FAIL:-}" ]; then
		[ -z "${FAKE_SYNC_STDERR:-}" ] || printf '%s\n' "$FAKE_SYNC_STDERR" >&2
		exit 1
	fi
	[ -z "${SYNC_CLEARS_STALL:-}" ] || cp "$SYNC_CLEARS_STALL" "$MISE_STATUS"
	;;
"dot pull")
	printf '%s\n' "$*" >>"$MISE_SYNC_CALLS"
	if [ -z "${FAKE_PULL_FAIL:-}" ]; then
		printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  ✓ 908 checkpoints · latest 1147 (baseline, 2026-11-04 16:54)' '  watcher health (updated 13s ago): last capture 2026-11-04 18:00' >"$MISE_STATUS"
	else
		exit 1
	fi
	;;
"dot apply --dry-run")
	if [ -n "${FAKE_APPLY_SLEEP_S:-}" ]; then
		sleep "$FAKE_APPLY_SLEEP_S"
	fi
	if [ "${FAKE_APPLY_ERR+x}" = x ]; then
		printf '%s\n' "$FAKE_APPLY_ERR" >&2
		exit "${FAKE_APPLY_STATUS:-1}"
	fi
	;;
"dot paths") printf "%s\n" "~/.zshrc    track  default      1  ~/.config/mise/config.toml" "~/.gitconfig  track  manual-save  1  ~/.config/mise/config.toml" ;;
"dot save "*) printf "%s\n" "$*" >>"$MISE_SAVE_CALLS"; [ -z "${FAKE_SAVE_FAIL:-}" ] || exit 1 ;;
esac
exit 0
EOF
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\\n" "$*" >>"$NOTIFY_CALLS"' >"$work/bin/notify"
# Repair scenarios assume a running watcher; missing-service recovery has its own fixture.
printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != list ] || printf "12345\\t0\\tdev.mise.mise-history\\n"' 'exit 0' >"$work/bin/launchctl"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$work/bin/pgrep"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >"$work/bin/heal-ok"
printf '%s\n' '#!/usr/bin/env bash' 'echo "heal: multi-line entry needs a hand edit: ~/.config/x.toml" >&2' 'exit 1' >"$work/bin/heal-fail"
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$work/bin/heal-empty"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\\n" "$*" >>"$SPAWN_CALLS"' 'exec sleep 30' >"$work/bin/capability-ok"
# A real binary that exits at once: a bash stub's interpreter startup can outlast
# the startup grace, which would turn this immediate failure into a slow one.
cp /usr/bin/false "$work/bin/capability-fail"
# Records the working directory a spawned worker inherits, then lives past the
# startup grace like a real run.
cat >"$work/bin/capability-cwd" <<'EOF'
#!/usr/bin/env bash
pwd >>"$SPAWN_CWD_CALLS"
exec sleep 30
EOF
cat >"$work/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SYSTEMCTL_CALLS"
case "$*" in
*"show -p MainPID"*) echo "${FAKE_MAINPID:-0}" ;;
esac
exit 0
EOF
cat >"$work/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$SYSTEMD_RUN_CALLS"
[ -z "${FAKE_SYSTEMD_RUN_FAIL:-}" ] || exit 1
exit 0
EOF
chmod +x "$work/bin/"*
# The watchdog rebuilds PATH from $HOME, so a stub only counts if it sits where
# that PATH looks; the fixture's own PATH is not enough. Without this a Linux
# runner finds no launchctl at all and the tick exits non-zero under pipefail.
ln -sf "$work/bin/launchctl" "$work/bin/pgrep" "$HOME/.local/bin/"

cd "$work"
"$atask" project add probe >/dev/null

unset MISE_HISTORY_REPAIR_STATE MISE_HISTORY_REPAIR_MAX_ATTEMPTS MISE_HISTORY_REPAIR_COOLDOWN_S
export MISE_HISTORY_WATCHDOG_MISE="$work/bin/mise"
export MISE_HISTORY_WATCHDOG_HEAL="$work/bin/heal-ok"
export MISE_HISTORY_WATCHDOG_REPAIR="$repair"
export MISE_HISTORY_WATCHDOG_NOTIFY="$work/bin/notify"
export MISE_HISTORY_REPAIR_SPAWN="$work/bin/capability-ok"
# pgrep is a builtin in the shell the harness uses, so a PATH stub cannot replace
# it; the repair script takes the command from here instead.
export MISE_HISTORY_REPAIR_PGREP="$work/bin/pgrep"
export MISE_HISTORY_REPAIR_ATASK="$atask"
export MISE_HISTORY_REPAIR_PROJECT=probe
export MISE_HISTORY_REPAIR_STATE="$work/state"
export SPAWN_CALLS="$work/spawn-calls"
export NOTIFY_CALLS="$work/notify-calls"
export MISE_STATUS="$work/status"
export MISE_CONFLICTS="$work/conflicts"
export MISE_SAVE_CALLS="$work/mise-save-calls"
export MISE_SYNC_CALLS="$work/mise-sync-calls"
export SYSTEMCTL_CALLS="$work/systemctl-calls"
export SYSTEMD_RUN_CALLS="$work/systemd-run-calls"
export SPAWN_CWD_CALLS="$work/spawn-cwd-calls"
# The sections below run as a Mac; the Linux section switches the OS itself.
export MISE_HISTORY_WATCHDOG_OS=Darwin
# The watchdog resets PATH to the machine's own; this keeps the stubs in front of it.
export MISE_HISTORY_WATCHDOG_PATH_PREFIX="$work/bin"
export MISE_HISTORY_WATCHDOG_PGREP="$work/bin/pgrep"
export MISE_HISTORY_REPAIR_STARTUP_GRACE_S=1
log="$HOME/Library/Logs/mise-history-watchdog.log"
spawn_log="$HOME/Library/Logs/mise-history-repair.log"

reset() {
	rm -rf "$work/state"
	mkdir -p "$work/state"
	: >"$SPAWN_CALLS"
	: >"$SPAWN_CWD_CALLS"
	: >"$NOTIFY_CALLS"
	: >"$MISE_SYNC_CALLS"
	: >"$log"
	: >"$spawn_log"
	rm -f "$MISE_CONFLICTS"
	unset FAKE_APPLY_ERR FAKE_APPLY_SLEEP_S FAKE_APPLY_STATUS FAKE_SYNC_FAIL FAKE_SYNC_STDERR FAKE_PULL_FAIL SYNC_CLEARS_STALL
}

stalled() {
	printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' 'Repository' '  ✗ last error: ~/.omp/agent/extensions/x is not a directory; resolve its type before pulling (failing since 2026-11-04 10:42, 12 attempt(s))' >"$MISE_STATUS"
}

healthy() {
	printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  ✓ 908 checkpoints · latest 1147 (baseline, 2026-11-04 16:54)' '  watcher health (updated 13s ago): last capture 2026-11-04 18:00' >"$MISE_STATUS"
}

tick() {
	# Keep the watchdog's own words: a silent non-zero exit is what made the
	# CI runner's failure take a day to place.
	if ! out="$(bash "$watchdog" 2>&1)"; then
		printf '%s\n' "--- watchdog output ($1) ---" "$out" >&2
		fail "the watchdog exited non-zero on a $1 tick"
	fi
}

spawns() { wc -l <"$SPAWN_CALLS" | tr -d ' '; }
notifications() { wc -l <"$NOTIFY_CALLS" | tr -d ' '; }
filed_id() { sed -n 's/.*for atask objective \(at-[a-z0-9]*\) (.*/\1/p' "$SPAWN_CALLS" | head -1; }

# --- an incomplete apply check never starts a repair worker ------------------
reset
healthy
printf 'attempts=1\nlast_spawn=123\n' >"$work/state/repair-apply-failed"
MISE_HISTORY_WATCHDOG_READ_LIMIT_S=1 FAKE_APPLY_SLEEP_S=2 tick 'apply check timed out'
[ "$(spawns)" = 0 ] || fail 'a timed-out apply check spawned a repair run'
grep -q 'apply check timed out (history lock held?)' "$log" || fail 'the apply timeout was not logged'
[ "$(notifications)" = 0 ] || fail 'a timed-out apply check notified the user'
[ -f "$work/state/repair-apply-failed" ] || fail 'an incomplete apply check cleared the repair ledger'
# A killed timeout may still have printed an error; neither status may escalate.
for status in 124 137; do
	reset
	healthy
	FAKE_APPLY_STATUS="$status" FAKE_APPLY_ERR='partial output before timeout' tick 'apply check killed'
	[ "$(spawns)" = 0 ] || fail "apply check exit $status spawned a repair run"
	grep -q 'apply check timed out (history lock held?)' "$log" || fail "apply check exit $status was not logged as a timeout"
done

# --- a completed failure needs real error text to justify a worker -----------
for detail in '' $'\n' $' \t\r\n '; do
	reset
	healthy
	FAKE_APPLY_ERR="$detail" tick 'apply failed without error text'
	[ "$(spawns)" = 0 ] || fail 'an apply check without error text spawned a repair run'
	[ "$(notifications)" = 0 ] || fail 'an apply check without error text notified the user'
done

# --- blank detail is a usage error, before filing or spawning ----------------
for detail in '' '  ' $'\t\r\n'; do
	reset
	status=0
	bash "$repair" --class apply-failed --detail "$detail" >"$work/blank-detail" 2>&1 || status=$?
	[ "$status" = 2 ] || fail "blank repair detail exited $status instead of 2"
	[ "$(spawns)" = 0 ] || fail 'blank repair detail spawned a worker'
	if compgen -G "$work/state/repair-*" >/dev/null; then fail 'blank repair detail wrote an attempt ledger'; fi
done

# --- other blank failure classes retry without a usage-error notification ---
reset
healthy
printf 'attempts=1\n' >"$work/state/repair-heal-failed"
MISE_HISTORY_WATCHDOG_HEAL="$work/bin/heal-empty" tick 'heal failed without error text'
[ "$(spawns)" = 0 ] || fail 'a blank heal error spawned a repair run'
[ "$(notifications)" = 0 ] || fail 'a blank heal error notified the user with a usage error'
[ -f "$work/state/repair-heal-failed" ] || fail 'a blank heal error cleared the repair ledger'
reset
printf '  ✗ last error:   \n' >"$MISE_STATUS"
tick 'publishing failed without error text'
[ "$(spawns)" = 0 ] || fail 'a blank publishing error spawned a repair run'
[ "$(notifications)" = 0 ] || fail 'a blank publishing error notified the user with a usage error'

# --- a stalled publish files one objective and spawns one direct omp run ------
reset
stalled
tick 'first escalation'
[ "$(spawns)" = 1 ] || fail "a blocked publish did not spawn exactly one run: $(cat "$SPAWN_CALLS")"
[ "$(notifications)" = 0 ] || fail "the user was notified before any worker could try: $(cat "$NOTIFY_CALLS")"
grep -q -- '--auto-approve --model @task.* -p Automatic mise dot fallback (publishing-blocked) for atask objective at-[a-z0-9]* (' "$SPAWN_CALLS" || fail "the run was not spawned directly through omp -p: $(cat "$SPAWN_CALLS")"
grep -q -- 'Reconcile differences by hand' "$SPAWN_CALLS" || fail "the prompt did not require hand reconciliation: $(cat "$SPAWN_CALLS")"
grep -q "publishing-blocked: spawned at-" "$log" || fail "the spawn was not logged: $(cat "$log")"
task="$(filed_id)"
[ -n "$task" ] || fail 'no objective id in the spawn call'
objective="$("$atask" show "$task" --json)"
grep -q '"title":"Restore mise dot history publishing"' <<<"$objective" || fail "wrong objective: $objective"
grep -q '"project":"probe"' <<<"$objective" || fail "objective filed on the wrong board: $objective"
grep -q 'is not a directory' <<<"$objective" || fail 'the objective does not carry the observed failure'
grep -q 'Do not destroy, rewrite, or discard unpublished local checkpoints' <<<"$objective" || fail "the objective lost its constraints: $objective"
grep -q 'Never resolve a conflict without the rescued copies of both versions in place first' <<<"$objective" || fail "the objective lost hand-reconciliation constraint: $objective"
[ "$(cat "$spawn_log")" ] || fail 'the spawn was not recorded for a human'

# --- a second tick inside the cooldown neither spawns nor notifies -----------
tick 'cooldown'
[ "$(spawns)" = 1 ] || fail 'a second tick inside the cooldown spawned another run'
[ "$(notifications)" = 0 ] || fail 'a tick inside the cooldown notified the user'
[ "$(wc -l <"$log" | tr -d ' ')" = 1 ] || fail "a tick inside the cooldown added log noise: $(cat "$log")"

# --- the retry reuses the objective it already filed -------------------------
export MISE_HISTORY_REPAIR_COOLDOWN_S=0
tick 'retry'
[ "$(spawns)" = 2 ] || fail 'the retry did not spawn again after its cooldown'
[ "$(filed_id)" = "$task" ] || fail 'the retry filed a second objective instead of reusing the first'

# --- a stale/missing task id in state is replaced with a fresh task ----------
printf 'task=at-deadbeef\nattempts=1\nlast_spawn=0\n' >"$work/state/repair-publishing-blocked"
"$root/bin/dev-profile-mise-history-publication" --baseline-snapshot >"$work/state/repair-publication-baseline"
: >"$SPAWN_CALLS"
tick 'stale task id'
[ "$(spawns)" = 1 ] || fail 'stale task id did not spawn a worker'
[ "$(filed_id)" = "$task" ] || fail "stale task id was not replaced by the active objective: $(filed_id) vs $task"

# --- attempts spent: the user is told once, then the tick stays quiet --------
export MISE_HISTORY_REPAIR_MAX_ATTEMPTS=2
tick 'exhausted'
[ "$(notifications)" = 1 ] || fail 'spending every attempt did not notify the user'
grep -q 'cannot fix publishing-blocked automatically' "$NOTIFY_CALLS" || fail "the notification does not say what could not be fixed: $(cat "$NOTIFY_CALLS")"
grep -q 'is not a directory' "$NOTIFY_CALLS" || fail "the notification does not carry the failure: $(cat "$NOTIFY_CALLS")"
grep -q 'publishing-blocked: needs a person' "$log" || fail "the escalation was not logged: $(cat "$log")"
tick 'after the notification'
[ "$(notifications)" = 1 ] || fail 'the user was notified again for the same incident'
# --- a run that ends without repairing it and names the decision reaches the
# --- user on the next tick, without spending another attempt -----------------
reset
export MISE_HISTORY_REPAIR_MAX_ATTEMPTS=3
stalled
tick 'first attempt'
[ "$(spawns)" = 1 ] || fail 'the first attempt did not spawn'
gave_up="$(filed_id)"
"$atask" claim "$gave_up" >/dev/null || fail 'the fixture could not claim the objective'
"$atask" log --next 'Person decision required: untrack the path here, or stop the box vendoring it.' >/dev/null || fail 'the fixture could not record the decision'
"$atask" claim release >/dev/null || fail 'the fixture could not release the objective'
tick 'the run gave up'
[ "$(spawns)" = 1 ] || fail 'a run that named a decision was retried instead of reported'
[ "$(notifications)" = 1 ] || fail 'a run that named a decision never reached the user'
grep -q 'Person decision required' "$NOTIFY_CALLS" || fail "the notification does not carry the decision: $(cat "$NOTIFY_CALLS")"
grep -q 'needs a person' "$log" || fail "the escalation was not logged: $(cat "$log")"
tick 'the run gave up, second tick'
[ "$(notifications)" = 1 ] || fail 'the user was notified again for the same incident'
# --- no worker can be started at all: the user hears about it ----------------
reset
stalled
export MISE_HISTORY_REPAIR_SPAWN="$work/bin/capability-fail"
unset MISE_HISTORY_REPAIR_MAX_ATTEMPTS
tick 'unstartable run'
[ "$(notifications)" = 1 ] || fail 'a run that never started did not notify the user'
grep -q 'blocked' "$log" || fail "the blocked escalation was not logged: $(cat "$log")"
export MISE_HISTORY_REPAIR_SPAWN="$work/bin/capability-ok"
tick 'unstartable run, second tick'
[ "$(notifications)" = 1 ] || fail 'the user was notified twice for one incident'

# --- a verifying objective is in flight, not a spent attempt -----------------
# `atask verify complete` leaves `status: verifying` with no claim while the run
# that submitted it is still alive. Matching only a held claim spawned a second
# worker inside its cooldown; the stub answers what that run's record says.
reset
cat >"$work/bin/atask-verifying" <<'EOF'
#!/usr/bin/env bash
case "$1" in
show) printf '%s\n' '{"ok":true,"result":{"status":"verifying","handoff":{"latest_next":""}}}' ;;
*) exit 1 ;;
esac
EOF
chmod +x "$work/bin/atask-verifying"
printf 'task=at-verifying\nattempts=1\nlast_spawn=%s\n' "$(($(date +%s) - 3000))" >"$work/state/repair-publishing-blocked"
"$root/bin/dev-profile-mise-history-publication" --baseline-snapshot >"$work/state/repair-publication-baseline"
verdict="$(MISE_HISTORY_REPAIR_ATASK="$work/bin/atask-verifying" bash "$repair" --class publishing-blocked --detail x)" ||
	fail 'a verifying objective made the repair script exit non-zero'
grep -q '^running at-verifying (verifying for ' <<<"$verdict" || fail "a verifying objective was not reported in flight: $verdict"
[ "$(spawns)" = 0 ] || fail "a verifying objective spawned a second worker: $(cat "$SPAWN_CALLS")"

# --- a live worker process blocks the spawn even if the board looks retryable -
# The harness's bash keeps its own job table, so the pid it prints is not the one
# the kernel has; ask the real pgrep, scoped to this fixture's marker, and let the
# process carrying the worker prompt answer for itself.
reset
export FIXTURE_REAL_PGREP="$pgrep_bin"
export FIXTURE_WORKER_MARKER="zys13212-fixture-$RANDOM$RANDOM"
(exec -a "omp --auto-approve -p Automatic mise dot fallback $FIXTURE_WORKER_MARKER" sleep 60) &
live_worker=$!
cat >"$work/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
exec "$FIXTURE_REAL_PGREP" -f "Automatic mise dot fallback ${FIXTURE_WORKER_MARKER:-fixture-absent}"
EOF
chmod +x "$work/bin/pgrep"
printf 'task=at-live\nattempts=1\nlast_spawn=0\n' >"$work/state/repair-publishing-blocked"
"$root/bin/dev-profile-mise-history-publication" --baseline-snapshot >"$work/state/repair-publication-baseline"
verdict="$(bash "$repair" --class publishing-blocked --detail x)" ||
	fail 'a live worker made the repair script exit non-zero'
grep -qE '^running [0-9]+ \(live worker\)$' <<<"$verdict" || fail "a live worker was not reported: $verdict"
[ "$(spawns)" = 0 ] || fail "a live worker did not block the spawn: $(cat "$SPAWN_CALLS")"
kill "$live_worker" 2>/dev/null || true
wait "$live_worker" 2>/dev/null || true
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' >"$work/bin/pgrep"
chmod +x "$work/bin/pgrep"

# --- transient reconcile-again planning race heals via sync + pull -----------
reset
printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' 'Repository' '  ✗ last error: local saved history changed while planning; reconcile again (failing since 2026-11-08 02:13, 2 attempt(s))' >"$MISE_STATUS"
tick 'reconcile-again self-heal'
[ "$(spawns)" = 0 ] || fail "reconcile-again race spawned a worker instead of self-healing: $(cat "$SPAWN_CALLS")"
grep -q '^dot sync$' "$MISE_SYNC_CALLS" || fail "reconcile-again did not run mise dot sync: $(cat "$MISE_SYNC_CALLS")"
grep -q '^dot pull$' "$MISE_SYNC_CALLS" || fail "reconcile-again did not run mise dot pull: $(cat "$MISE_SYNC_CALLS")"
grep -q 'cleared stale-plan reconcile race with mise dot sync && mise dot pull' "$log" || fail "reconcile-again self-heal was not logged: $(cat "$log")"

# --- a publish stall that heals on one retry needs no worker -----------------
reset
stalled
printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  ✓ 908 checkpoints · latest 1147 (baseline, 2026-11-04 16:54)' '  watcher health (updated 13s ago): last capture 2026-11-04 18:00' >"$work/healed-status"
export SYNC_CLEARS_STALL="$work/healed-status"
tick 'publish stall heals on retry'
[ "$(spawns)" = 0 ] || fail "a publish stall that cleared on retry still spawned a worker: $(cat "$SPAWN_CALLS")"
[ "$(notifications)" = 0 ] || fail "a publish stall that cleared on retry notified the user: $(cat "$NOTIFY_CALLS") | log: $(cat "$log") | status: $(cat "$MISE_STATUS")"
grep -q '^dot sync$' "$MISE_SYNC_CALLS" || fail "the publish stall was not retried with mise dot sync: $(cat "$MISE_SYNC_CALLS")"
grep -q 'cleared publish stall with mise dot sync' "$log" || fail "the retry that cleared the stall was not logged: $(cat "$log")"

# --- a retry that fails names the push's own words, not the flattened line ---
reset
stalled
export FAKE_SYNC_FAIL=1
export FAKE_SYNC_STDERR='error: failed to push some refs: remote history moved, fetch first'
tick 'publish retry fails'
[ "$(spawns)" = 1 ] || fail "a stall whose retry failed did not spawn a worker: $(cat "$SPAWN_CALLS")"
grep -q '^detail=error: failed to push some refs: remote history moved' "$work/state/repair-publishing-blocked" || fail "the detail kept the flattened status line instead of the retry's output: $(cat "$work/state/repair-publishing-blocked") | log: $(cat "$log")"

# --- mise dot apply failure escalates to omp with hand-reconciliation --------
reset
healthy
export FAKE_APPLY_ERR='mise dot apply: target ~/.config/foo.toml conflicts with existing regular file'
tick 'apply failed'
[ "$(spawns)" = 1 ] || fail "a failing apply did not spawn a repair run: $(cat "$SPAWN_CALLS")"
grep -q -- '--auto-approve --model @task.* -p Automatic mise dot fallback (apply-failed) for atask objective at-[a-z0-9]* (' "$SPAWN_CALLS" || fail "apply-failed was not spawned through omp -p: $(cat "$SPAWN_CALLS")"
apply_obj="$("$atask" show "$(filed_id)" --json)"
grep -q '"title":"Reconcile mise dot apply failure"' <<<"$apply_obj" || fail "apply failure filed the wrong objective: $apply_obj"
grep -q 'losing local edits' <<<"$apply_obj" || fail "apply objective missing local-edits protection: $apply_obj"
unset FAKE_APPLY_ERR

# --- the heal tool failing is the watchdog's own tooling, and escalates too --
reset
healthy
export MISE_HISTORY_WATCHDOG_HEAL="$work/bin/heal-fail"
tick 'heal failed'
[ "$(spawns)" = 1 ] || fail 'a failing heal did not spawn a repair run'
grep -q 'Fix the mise dot encryption heal' <<<"$("$atask" show "$(filed_id)" --json)" || fail 'the heal failure filed the wrong objective'
export MISE_HISTORY_WATCHDOG_HEAL="$work/bin/heal-ok"

# --- a healthy service stays silent and clears the ledger --------------------
healthy
# A worker's rescued copies live beside the ledger and must outlive a healthy tick.
mkdir -p "$work/state/rescued/20260101-000000/home"
printf 'kept\n' >"$work/state/rescued/20260101-000000/home/f.local"
tick 'healthy'
[ "$(spawns)" = 1 ] || fail 'a healthy status spawned a run'
[ "$(notifications)" = 0 ] || fail 'a healthy status notified the user'
if compgen -G "$work/state/repair-*" >/dev/null; then fail 'a healthy tick left the attempt ledger behind'; fi
[ -f "$work/state/rescued/20260101-000000/home/f.local" ] || fail 'a healthy tick deleted a worker rescue copy'

# --- the entry points the watchdog uses directly -----------------------------
bash "$repair" --class publishing-blocked --detail 'x' --dry-run >"$work/plan" || fail 'the dry run failed'
grep -q '^title=Restore mise dot history publishing$' "$work/plan" || fail "the dry run did not print the plan: $(cat "$work/plan")"
grep -q '^proof=run: ' "$work/plan" || fail "the plan has no proof: $(cat "$work/plan")"
bash "$repair" --class apply-failed --detail 'x' --dry-run >"$work/apply-plan" || fail 'the apply-failed dry run failed'
grep -q '^title=Reconcile mise dot apply failure$' "$work/apply-plan" || fail "the apply-failed dry run did not print the plan: $(cat "$work/apply-plan")"
if compgen -G "$work/state/repair-*" >/dev/null; then fail 'the dry run wrote state'; fi
[ "$(spawns)" = 1 ] || fail 'the dry run spawned a run'

# --- the spawned worker starts in this checkout, whatever cwd the tick had ---
# The LaunchAgent declares no WorkingDirectory, so a real tick runs the repair
# script from /. A worker that inherits / fails the search guard, resolves
# relative paths against the system root, and cannot match an atask claim.
reset
export MISE_HISTORY_REPAIR_SPAWN="$work/bin/capability-cwd"
(cd / && bash "$repair" --class apply-failed --detail x) >/dev/null || fail 'the repair run from / failed'
checkout_root="$(cd "$root" && pwd -P)"
[ "$(cat "$SPAWN_CWD_CALLS" 2>/dev/null)" = "$checkout_root" ] || fail "the worker started outside the checkout: '$(cat "$SPAWN_CWD_CALLS" 2>/dev/null)' != '$checkout_root'"
export MISE_HISTORY_REPAIR_SPAWN="$work/bin/capability-ok"
if bash "$repair" --class nonsense --detail x >/dev/null 2>&1; then
	fail 'an unknown failure class was accepted'
fi
if MISE_HISTORY_REPAIR_STATE=/ bash "$repair" --clear >/dev/null 2>&1; then
	fail 'a state dir outside the tool was accepted'
fi

mkdir -p "$work/state/rescued/t" && : >"$work/state/repair-publishing-blocked" && : >"$work/state/rescued/t/x.local"
MISE_HISTORY_REPAIR_STATE="$work/state" bash "$repair" --clear || fail 'the clear failed'
[ ! -e "$work/state/repair-publishing-blocked" ] || fail 'the clear left the ledger behind'
[ -f "$work/state/rescued/t/x.local" ] || fail 'the clear deleted a worker rescue copy'

# --- history lock files are never unlinked: native mise holds kernel locks on them
reset
healthy
mkdir -p "$HOME/.local/state/mise/history"
touch -t 202001010000 "$HOME/.local/state/mise/history/sync.lock"
touch -t 202001010000 "$HOME/.local/state/mise/history/operation"
tick 'old lock files'
[ -e "$HOME/.local/state/mise/history/sync.lock" ] || fail 'the watchdog unlinked sync.lock, which breaks native lock exclusion'
[ -e "$HOME/.local/state/mise/history/operation" ] || fail 'the watchdog unlinked operation, which breaks native lock exclusion'
if grep -q 'removed stale' "$log"; then fail "a lock removal was logged: $(cat "$log")"; fi
rm -f "$HOME/.local/state/mise/history/operation" "$HOME/.local/state/mise/history/sync.lock"
rm -f "$HOME/.local/state/mise/history/operation"

# --- a live long operation is neither restarted nor stripped of its lock -----
reset
printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  watcher health (updated 900s ago): last capture 2026-11-04 18:00' >"$MISE_STATUS"
touch -t 202001010000 "$HOME/.local/state/mise/history/operation"
touch "$HOME/.local/state/mise/history/operation.json"
: >"$log"
tick 'live operation'
[ -e "$HOME/.local/state/mise/history/operation" ] || fail 'the lock of a live operation was removed'
if grep -q 'watcher health frozen' "$log"; then fail "a live operation's watcher was restarted: $(cat "$log")"; fi
touch -t 202001010000 "$HOME/.local/state/mise/history/operation.json"
tick 'abandoned operation'
[ -e "$HOME/.local/state/mise/history/operation" ] || fail 'the lock file of an abandoned operation was unlinked'
grep -q 'watcher health frozen 900s' "$log" || fail 'an abandoned operation did not get its watcher restarted'
rm -f "$HOME/.local/state/mise/history/operation.json"

# --- a Linux fleet box: the same script, systemd for the service and the run --
reset
: >"$SYSTEMCTL_CALLS"
: >"$SYSTEMD_RUN_CALLS"
export MISE_HISTORY_WATCHDOG_OS=Linux
export XDG_STATE_HOME="$work/xdg"
unset MISE_HISTORY_LOG_DIR
linux_log="$XDG_STATE_HOME/mise-history-watchdog/mise-history-watchdog.log"
linux_spawn_log="$XDG_STATE_HOME/mise-history-watchdog/mise-history-repair.log"
stalled
tick 'linux first escalation'
[ "$(wc -l <"$SYSTEMD_RUN_CALLS" | tr -d ' ')" = 1 ] || fail "a blocked publish did not start exactly one transient unit: $(cat "$SYSTEMD_RUN_CALLS")"
[ "$(spawns)" = 0 ] || fail 'the run was started in the tick cgroup, where systemd would kill it when the tick ends'
grep -q -- '--unit=mise-history-repair-at-' "$SYSTEMD_RUN_CALLS" || fail "the run is not a named transient unit: $(cat "$SYSTEMD_RUN_CALLS")"
grep -q "StandardOutput=append:$linux_spawn_log" "$SYSTEMD_RUN_CALLS" || fail "the run does not log to the Linux state dir: $(cat "$SYSTEMD_RUN_CALLS")"
grep -q -- '--auto-approve --model @task.* -p Automatic mise dot fallback (publishing-blocked) for atask objective at-[a-z0-9]* (' "$SYSTEMD_RUN_CALLS" || fail "the Linux run is not direct omp -p: $(cat "$SYSTEMD_RUN_CALLS")"
grep -q 'publishing-blocked: spawned at-' "$linux_log" || fail "the Linux spawn was not logged under the state dir: $(cat "$linux_log" 2>&1)"
[ "$(notifications)" = 0 ] || fail 'the user was notified before any worker could try on Linux'

# The Linux worker starts in the checkout too, not in the tick's cwd.
: >"$SYSTEMD_RUN_CALLS"
(cd / && bash "$repair" --class apply-failed --detail x) >/dev/null || fail 'the Linux repair run from / failed'
grep -q -- "--working-directory=$root" "$SYSTEMD_RUN_CALLS" || fail "the Linux worker is not started in the checkout: $(cat "$SYSTEMD_RUN_CALLS")"

# A frozen watcher is restarted through systemctl, not launchctl.
printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  watcher health (updated 900s ago): last capture 2026-11-04 18:00' >"$MISE_STATUS"
: >"$SYSTEMCTL_CALLS"
tick 'linux frozen watcher'
grep -q -- '--user restart dev.mise.mise-history.service' "$SYSTEMCTL_CALLS" || fail "a frozen watcher was not restarted through systemd: $(cat "$SYSTEMCTL_CALLS")"
grep -q 'watcher health frozen 900s' "$linux_log" || fail 'the restart was not logged'

# mise reports a long freeze in minutes ("54m ago"); that must read as 3240s, not as no reading.
printf '%s\n' '✓ 100 entries up to date (`--verbose` lists them all)' '  watcher health (updated 54m ago): last capture 2026-11-04 18:00' >"$MISE_STATUS"
: >"$SYSTEMCTL_CALLS"
tick 'linux watcher frozen for minutes'
grep -q 'watcher health frozen 3240s' "$linux_log" || fail "a watcher frozen for 54m was not restarted: $(cat "$linux_log")"

# A transient unit that cannot be created reaches the user as a plain notification.
reset
rm -rf "$XDG_STATE_HOME"
stalled
FAKE_SYSTEMD_RUN_FAIL=1 tick 'linux unstartable run'
[ "$(notifications)" = 1 ] || fail 'a run that could not be started on Linux did not notify'
if grep -q -- '^-e ' "$NOTIFY_CALLS"; then
	fail "the Linux notification used the AppleScript form: $(cat "$NOTIFY_CALLS")"
fi
grep -q 'mise history watchdog' "$NOTIFY_CALLS" || fail "the Linux notification has no title: $(cat "$NOTIFY_CALLS")"
export MISE_HISTORY_WATCHDOG_OS=Darwin
unset XDG_STATE_HOME

# --- manual-save files are saved once a day, and only those ------------------
reset
healthy
stamp="$HOME/Library/Logs/manual-save.stamp"
rm -f "$stamp"
: >"$MISE_SAVE_CALLS"
tick 'first daily save'
[ "$(cat "$MISE_SAVE_CALLS")" = 'dot save ~/.gitconfig' ] || fail "only the manual-save file should be saved, got: $(cat "$MISE_SAVE_CALLS")"
[ -e "$stamp" ] || fail 'a successful daily save left no stamp'
: >"$MISE_SAVE_CALLS"
tick 'second tick within a day'
[ ! -s "$MISE_SAVE_CALLS" ] || fail "a save ran again inside 24h: $(cat "$MISE_SAVE_CALLS")"
touch -t 202001010000 "$stamp"
tick 'a day later'
[ "$(cat "$MISE_SAVE_CALLS")" = 'dot save ~/.gitconfig' ] || fail "a stale stamp did not trigger the save: $(cat "$MISE_SAVE_CALLS")"
# A failed save keeps the stamp stale so the next tick retries it.
touch -t 202001010000 "$stamp"
: >"$MISE_SAVE_CALLS"
FAKE_SAVE_FAIL=1 tick 'failing daily save'
grep -q 'daily save of ~/.gitconfig failed' "$log" || fail "the failed save was not logged: $(cat "$log")"
[ "$(date -r "$stamp" +%Y)" = 2020 ] || fail 'a failed save renewed the stamp, so it would not be retried'

echo 'mise history watchdog repair: ok'

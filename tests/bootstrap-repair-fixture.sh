#!/usr/bin/env bash
# Prove bootstrap starts one repair session and applies only after doctor passes.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'if [[ -f "$work/live.pid" ]]; then kill "$(cat "$work/live.pid")" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
bindir="$work/bin"
mkdir -p "$bindir" "$work/repair"
cat >"$bindir/mise" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$RECORD"
case "$1 $2" in
"run doctor")
	if [[ "$MODE" == fail ]]; then
		echo doctor-fail >>"$EVENTS"
		exit 1
	fi
	if [[ "$MODE" == fail-once ]]; then
		if [[ -f "$COUNT" ]]; then
			echo doctor-pass >>"$EVENTS"
			exit 0
		fi
		echo 1 >"$COUNT"
		echo doctor-fail >>"$EVENTS"
		exit 1
	fi
	echo doctor-pass >>"$EVENTS"
	exit 0
	;;
"dot apply")
	echo apply >>"$EVENTS"
	exit 0
	;;
*)
	echo "unexpected mise $*" >&2
	exit 2
	;;
esac
EOF
cat >"$bindir/omp" <<'EOF'
#!/bin/bash
echo omp >>"$EVENTS"
printf '%s\n' "$*" >"$SEEN"
exit 0
EOF
chmod +x "$bindir/mise" "$bindir/omp"
export RECORD="$work/record" EVENTS="$work/events" COUNT="$work/count" SEEN="$work/seen" MODE
: >"$EVENTS"
run() {
	local want="$1" name="$2" status
	set +e
	PATH="$bindir:$PATH" BOOTSTRAP_REPAIR_DIR="$work/repair" "$root/mise-tasks/bootstrap" >/tmp/bootstrap-repair-fixture.out 2>&1
	status=$?
	set -e
	[[ "$status" == "$want" ]] || {
		echo "FAIL ${name}: status ${status}, want ${want}" >&2
		cat /tmp/bootstrap-repair-fixture.out >&2
		exit 1
	}
}
reset() {
	rm -f "$work/repair/session.pid" "$COUNT" "$SEEN"
	: >"$EVENTS"
	: >"$RECORD"
}
reset
MODE=pass
run 0 "doctor already green"
[[ "$(cat "$EVENTS")" == $'doctor-pass\napply' ]] || {
	echo "FAIL green path: $(cat "$EVENTS")" >&2
	exit 1
}
[[ ! -s "$SEEN" ]] || {
	echo "FAIL green path started omp" >&2
	exit 1
}
reset
(exit 0) &
dead=$!
wait "$dead"
echo "$dead" >"$work/repair/session.pid"
MODE=fail-once
run 0 "stale lock then one repair"
[[ "$(cat "$EVENTS")" == $'doctor-fail\nomp\ndoctor-pass\napply' ]] || {
	echo "FAIL repair path: $(cat "$EVENTS")" >&2
	exit 1
}
grep -q "Do not run mise bootstrap." "$SEEN" || {
	echo "FAIL repair prompt did not forbid bootstrap" >&2
	exit 1
}
grep -q "$work/repair/doctor.log" "$SEEN" || {
	echo "FAIL repair prompt omitted the log path" >&2
	exit 1
}
reset
MODE=fail
run 1 "repair did not fix doctor"
[[ "$(cat "$EVENTS")" == $'doctor-fail\nomp\ndoctor-fail' ]] || {
	echo "FAIL unrepaired path: $(cat "$EVENTS")" >&2
	exit 1
}
reset
sleep 30 &
echo $! >"$work/live.pid"
echo $! >"$work/repair/session.pid"
MODE=pass
run 1 "repair already running"
[[ ! -s "$EVENTS" ]] || {
	echo "FAIL live lock ran work: $(cat "$EVENTS")" >&2
	exit 1
}
echo "bootstrap repair fixture ok"

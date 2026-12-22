#!/usr/bin/env bash
# Exercise scheduled recovery, contribution sync, and per-repo failure reporting.
set -euo pipefail
root="${1:?usage: fork-sync-fixture.sh <repo>}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
fail() {
	echo "FAIL fork sync fixture: $*" >&2
	exit 1
}
mkdir -p "${work}/bin" "${work}/home"
cat >"${work}/bin/fork" <<'SHIM'
#!/usr/bin/env bash
case "$1" in
 sync) printf '%s\n' "$SYNC_OUT" ;;
 status) printf '%s\n' "$STATUS_OUT" ;;
 doctor) printf '%s\n' "$DOCTOR_OUT"; [[ -z ${DOCTOR_FAIL:-} ]] || exit 4 ;;
 update)
  echo "update $2" >>"$CALL_LOG"
  echo "session ${PI_SESSION_ID:-none}" >>"$CALL_LOG"
  if [[ $2 == oh-my-pi ]]; then
   [[ ${SESSIONS_DB_URL:-} == fixture-db && ${AUTH_GATEWAY_TOKEN:-} == fixture-gateway && ${OMP_BACKGROUND:-} == 1 ]] || exit 7
  fi
  printf '%s\n' "$UPDATE_OUT"; exit "${UPDATE_EXIT:-0}" ;;
 install) echo "$*" >>"$CALL_LOG" ;;
 report) echo 'repo mirror' ;;
 *) echo "unexpected operation $1" >&2; exit 1 ;;
esac
SHIM
cat >"${work}/bin/gh" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$CALL_LOG"
[[ ${SESSIONS_DB_URL:-} != fixture-db ]] || exit 8
case "$1 $2" in
 'run watch') [[ $3 == 123 && $* == *--exit-status* ]] || exit 9; [[ $SCENARIO == success || ( $SCENARIO == capacity && -e $CALL_LOG.retry ) ]]; exit ;;
 'run view') [[ $SCENARIO == checks ]] || echo 456 ;;
 'api repos/zachbornheimer/oh-my-pi/check-runs/456/annotations') [[ $SCENARIO == cancelled ]] && echo false || echo true ;;
 'run list') [[ $SCENARIO == superseded ]] && echo 124 || echo 123 ;;
 'run rerun') [[ $* == *'--job 456' ]] || exit 9; touch "$CALL_LOG.retry" ;;
 'release view') echo build-fixture ;;
esac
exit "${DISPATCH_EXIT:-0}"
SHIM
chmod +x "${work}/bin/fork" "${work}/bin/gh"
unset PI_SESSION_ID # launchd has no omp session; the job must supply its own
export FORK_SYNC_PATH="${work}/bin" HOME="${work}/home" CALL_LOG="${work}/calls"
export SYNC_OUT='[{"repo":"hexyl","action":"none"}]'
export STATUS_OUT='[{"repo":"hexyl","managed":true},{"repo":"hk","managed":false},{"repo":"cli","managed":false},{"repo":"worktrunk","managed":false}]'
export DOCTOR_OUT='[{"repo":"hexyl","findings":[]}]'
export UPDATE_OUT='{"repo":"hexyl","dispatched":true}'
run() {
	: >"$CALL_LOG"
	set +e
	bash "${root}/bin/dev-profile-fork-sync" >"${work}/$1.out" 2>"${work}/$1.err"
	rc=$?
	set -e
}
run clean
[[ $rc == 0 ]] || fail "clean update exited $rc"
grep -Fxq 'update hexyl' "$CALL_LOG" || fail 'managed fork must use delegated update'
grep -Fxq 'session fork-daily-sync' "$CALL_LOG" || fail 'scheduled update has no session, so legacy resolution recovery cannot start'
if grep -Fq 'workflow run fork.yml' "$CALL_LOG"; then fail 'managed fork bypassed recovery'; fi
if grep -Fq 'workflow run' "$CALL_LOG"; then fail 'contribution-only fork dispatched a workflow'; fi
grep -Fq 'fork sync: cli is a synced contribution fork' "${work}/clean.out" || fail 'contribution fork not reported as synced'

export SYNC_OUT='[{"repo":"hexyl","action":"fast_forward","base":"abc","detail":"72h upstream quarantine: eligible base abc; mirror def (fast_forward); never rewound"}]'
run quarantined-fast-forward
[[ $rc == 0 ]] || fail "quarantined fast-forward exited $rc"

export SYNC_OUT='[{"repo":"hexyl","action":"refuse","detail":"mirror diverged"}]'
run sync-refused
[[ $rc == 1 ]] || fail "refused sync exited $rc"

export SYNC_OUT='[{"repo":"hexyl","action":"none"}]'

export UPDATE_EXIT=1 UPDATE_OUT='{"error":"worker failed; resolution preserved"}'
run failed
[[ $rc == 1 ]] || fail "failed update exited $rc"
if grep -Fq 'workflow run' "$CALL_LOG"; then fail 'failed update caused a workflow dispatch'; fi
grep -Fq 'hexyl' "${work}/failed.err" || fail 'failed repository not reported'

export UPDATE_EXIT=0 UPDATE_OUT='{"repo":"hexyl","dispatched":false}'
run refused
[[ $rc == 1 ]] || fail "refused update exited $rc"

export UPDATE_OUT='{"repo":"hexyl","dispatched":true}' DISPATCH_EXIT=1
run dispatch-failed
[[ $rc == 0 ]] || fail "unmanaged forks must not depend on dispatch; exited $rc"
if grep -Fq 'workflow run' "$CALL_LOG"; then fail 'contribution-only fork dispatched a workflow'; fi
grep -Fxq 'update hexyl' "$CALL_LOG" || fail 'managed update skipped'

export DISPATCH_EXIT=0 DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"hook","detail":"missing mirror hook"}]}]'
run finding
[[ $rc == 3 ]] || fail "doctor finding exited $rc"
grep -Fq 'missing mirror hook' "${work}/finding.err" || fail 'doctor evidence lost'

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"hook","severity":"blocking","detail":"explicit blocker"}]}]'
run blocking-finding
[[ $rc == 3 ]] || fail "explicit blocking finding exited $rc"
grep -Fq 'explicit blocker' "${work}/blocking-finding.err" || fail 'blocking evidence lost'

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"toolchain","severity":"advisory","detail":"upstream drift advice"}]}]'
run advisory-finding
[[ $rc == 0 ]] || fail "advisory-only finding exited $rc"
grep -Fq 'upstream drift advice' "${work}/advisory-finding.err" || fail 'advisory warning not visible'
grep -Fq 'upstream drift advice' "${work}/advisory-finding.out" || fail 'advisory finding missing from doctor output'

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"toolchain","severity":"advisory","detail":"advice"},{"check":"hook","detail":"unclassified blocker"}]},{"repo":"hk","findings":[]}]'
run mixed-finding
[[ $rc == 3 ]] || fail "advisory plus omitted-severity finding exited $rc"
grep -Fq 'advice' "${work}/mixed-finding.err" || fail 'mixed advisory warning lost'
grep -Fq 'unclassified blocker' "${work}/mixed-finding.err" || fail 'mixed blocker lost'

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"toolchain","severity":"advisory","detail":"advice"},{"check":"hook","severity":"blocking","detail":"real blocker"}]}]'
run mixed-explicit-finding
[[ $rc == 3 ]] || fail "advisory plus explicit blocking finding exited $rc"

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"toolchain","severity":"surprise","detail":"unknown severity"}]}]'
run unknown-severity-finding
[[ $rc == 3 ]] || fail "unknown severity finding exited $rc"

export DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"toolchain","severity":"advisory","detail":"advice"}]}]' UPDATE_EXIT=1 UPDATE_OUT='{"error":"worker failed; resolution preserved"}'
run advisory-update-failed
[[ $rc == 1 ]] || fail "advisory finding masked failed update with exit $rc"
export UPDATE_EXIT=0 UPDATE_OUT='{"repo":"hexyl","dispatched":false}'
run advisory-undispatched
[[ $rc == 1 ]] || fail "advisory finding masked undispatched assembly with exit $rc"
export UPDATE_OUT='{"repo":"hexyl","dispatched":true}'

DOCTOR_FAIL=1 run doctor-failed
[[ $rc == 2 ]] || fail "doctor execution failure exited $rc"

export DOCTOR_OUT='[{"repo":"hexyl","findings":[]}]'

unset SESSIONS_DB_URL AUTH_GATEWAY_TOKEN OMP_BACKGROUND
mkdir -p "$HOME/.config/agent-state"
printf '%s\n' SESSIONS_DB_URL=fixture-db AUTH_GATEWAY_TOKEN=fixture-gateway >"$HOME/.config/agent-state/env"
printf '%s\n' '#!/bin/sh' 'echo fixture' >"$work/bin/mise"
printf '%s\n' '#!/bin/sh' 'printf "omp\\nbuild-fixture\\n"' >"$work/bin/omp"
chmod +x "$work/bin/mise" "$work/bin/omp"
export OMP_ENTRYPOINT="$work/bin/omp" DOCTOR_OUT='[]' STATUS_OUT='[{"repo":"oh-my-pi","managed":true}]'
export SCENARIO=success UPDATE_OUT='{"dispatched":true}'
run missing-run
[[ $rc == 1 ]] || fail 'unidentified dispatch passed'
export UPDATE_OUT='{"dispatched":true,"runUrl":"https://github.com/zachbornheimer/oh-my-pi/actions/runs/123"}'
for SCENARIO in success capacity exhausted checks cancelled superseded; do
	rm -f "$CALL_LOG.retry"
	run "$SCENARIO"
	case $SCENARIO in
	success | capacity)
		[[ $rc == 0 ]] || fail "$SCENARIO exited $rc"
		grep -Fxq 'omp sync: build-fixture' "$work/$SCENARIO.out" || fail "$SCENARIO did not install the promoted binary"
		;;
	*)
		[[ $rc == 1 ]] || fail "$SCENARIO accepted a failed run"
		if grep -q '^install ' "$CALL_LOG"; then fail "$SCENARIO installed after failure"; fi
		;;
	esac
	case $SCENARIO in
	capacity | exhausted) [[ $(grep -c '^run rerun ' "$CALL_LOG") == 1 ]] || fail "$SCENARIO retry count" ;;
	*) [[ ! -e $CALL_LOG.retry ]] || fail "$SCENARIO retried" ;;
	esac
done
echo 'fork sync fixture ok'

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
 doctor) printf '%s\n' "$DOCTOR_OUT" ;;
 update) echo "update $2" >>"$CALL_LOG"; echo "session ${PI_SESSION_ID:-none}" >>"$CALL_LOG"; printf '%s\n' "$UPDATE_OUT"; exit "${UPDATE_EXIT:-0}" ;;
 report) echo 'repo mirror' ;;
 *) echo "unexpected operation $1" >&2; exit 1 ;;
esac
SHIM
cat >"${work}/bin/gh" <<'SHIM'
#!/usr/bin/env bash
echo "$*" >>"$CALL_LOG"
exit "${DISPATCH_EXIT:-0}"
SHIM
chmod +x "${work}/bin/fork" "${work}/bin/gh"
unset PI_SESSION_ID # launchd has no omp session; the job must supply its own
export FORK_SYNC_PATH="${work}/bin" HOME="${work}/home" CALL_LOG="${work}/calls"
export SYNC_OUT='[{"repo":"hexyl","action":"none"}]'
export STATUS_OUT='[{"repo":"hexyl","managed":true},{"repo":"hk","managed":false}]'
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
grep -Fq 'workflow run fork-sync.yml -R zachbornheimer/hk --ref fork' "$CALL_LOG" || fail 'contribution fork must sync'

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
grep -Fq 'workflow run fork-sync.yml' "$CALL_LOG" || fail 'failed managed fork prevented remaining syncs'
grep -Fq 'hexyl' "${work}/failed.err" || fail 'failed repository not reported'

export UPDATE_EXIT=0 UPDATE_OUT='{"repo":"hexyl","dispatched":false}'
run refused
[[ $rc == 1 ]] || fail "refused update exited $rc"

export UPDATE_OUT='{"repo":"hexyl","dispatched":true}' DISPATCH_EXIT=1
run dispatch-failed
[[ $rc == 1 ]] || fail "contribution dispatch failure exited $rc"

export DISPATCH_EXIT=0 DOCTOR_OUT='[{"repo":"hexyl","findings":[{"check":"hook","detail":"missing mirror hook"}]}]'
run finding
[[ $rc == 3 ]] || fail "doctor finding exited $rc"
grep -Fq 'missing mirror hook' "${work}/finding.err" || fail 'doctor evidence lost'

echo 'fork sync fixture ok'

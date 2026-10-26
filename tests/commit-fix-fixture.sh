#!/usr/bin/env bash
# dev-profile-commit-fix runs `wt step commit` and, when it fails, says so in zsh and hands the
# errors to omp. A successful commit never does. Stub wt and omp stand in for the real tools.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${work}"' EXIT

fail() {
	echo "FAIL commit-fix fixture: $*" >&2
	exit 1
}

mkdir -p "${work}/bin"
cat >"${work}/bin/wt" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"${FAKE_WT_LOG}"
exit "${FAKE_WT_STATUS:-0}"
EOF
cat >"${work}/bin/omp" <<'EOF'
#!/bin/bash
printf '%s\n' "$1" >>"${FAKE_OMP_LOG}"
printf '%s\n' "$2" >>"${FAKE_OMP_LOG}"
exit 0
EOF
chmod +x "${work}/bin/wt" "${work}/bin/omp"
export PATH="${work}/bin:${PATH}"
export FAKE_WT_LOG="${work}/wt.log"
export FAKE_OMP_LOG="${work}/omp.log"

task='We were unable to run wt step commit due to errors. please fix, and then commit with wt step commit.'
notice="wt step commit failed. Running: omp @task '${task}'"

run_fix() { # <wt status> <args...>
	: >"${FAKE_WT_LOG}"
	: >"${FAKE_OMP_LOG}"
	export FAKE_WT_STATUS=$1
	shift
	set +e
	"${root}/bin/dev-profile-commit-fix" "$@" >"${work}/stdout" 2>"${work}/stderr"
	status=$?
	set -e
	stderr=$(cat "${work}/stderr")
}

run_fix 1 step commit
[ "${status}" -eq 0 ] || fail "handoff should return omp's status, got ${status}"
grep -qxF "step commit" "${FAKE_WT_LOG}" || fail "wt got '$(cat "${FAKE_WT_LOG}")'"
grep -qxF "${notice}" <<<"${stderr}" || fail "missing zsh notice in: ${stderr}"
grep -qxF '@task' "${FAKE_OMP_LOG}" || fail "omp was not invoked"
grep -qxF "${task}" "${FAKE_OMP_LOG}" || fail "omp task text mismatch: $(cat "${FAKE_OMP_LOG}")"

run_fix 0 step commit --stage=tracked
[ "${status}" -eq 0 ] || fail "a successful commit should exit 0, got ${status}"
grep -qxF "step commit --stage=tracked" "${FAKE_WT_LOG}" || fail "arguments were not passed to wt: $(cat "${FAKE_WT_LOG}")"
[ ! -s "${FAKE_OMP_LOG}" ] || fail "omp ran after a successful commit"
[ -z "${stderr}" ] || fail "a notice printed after success: ${stderr}"

echo "commit-fix fixture ok"

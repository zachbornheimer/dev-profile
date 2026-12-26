#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture="${repo}/tests/pre-push-empty-file-list-fixture.sh"
source "${repo}/tests/support/local-push-trace.sh"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT

characterization_failed() {
	echo "FAIL pre-push-empty-file-list characterization: $*" >&2
	dump_run_logs "${run}"
	exit 1
}

expect_empty_file_list_push_verdicts() {
	local verdicts row feature_ref feature_code clean_ref clean_code leak_ref leak_code
	local -a rows=()
	verdicts="$(push_verdict_rows "$1")" || return
	while IFS= read -r row; do rows+=("${row}"); done <<<"${verdicts}"
	[[ ${#rows[@]} -eq 6 ]] || return 1
	[[ ${rows[0]} == $'main\t0' && ${rows[1]} == $'main:copy\t0' && ${rows[2]} == $'main:archive\t0' ]] || return 1
	feature_ref=${rows[3]%%$'\t'*} feature_code=${rows[3]#*$'\t'}
	clean_ref=${rows[4]%%$'\t'*} clean_code=${rows[4]#*$'\t'}
	leak_ref=${rows[5]%%$'\t'*} leak_code=${rows[5]#*$'\t'}
	[[ ${feature_ref} == feature && -n ${feature_code} && ${feature_code} != 0 ]] || return 1
	[[ ${clean_ref} =~ ^[0-9a-f]{40,64}:refs/heads/mise-history$ && ${clean_code} == 0 ]] || return 1
	[[ ${leak_ref} =~ ^[0-9a-f]{40,64}:refs/heads/mise-history$ && -n ${leak_code} && ${leak_code} != 0 ]] || return 1
	[[ ${clean_ref} != "${leak_ref}" ]]
}

install_invalid_hook_profile() {
	local dest="$1"
	mkdir -p "${dest}/tests" "${dest}/hk"
	cp "${fixture}" "${dest}/tests/pre-push-empty-file-list-fixture.sh"
	ln -s "${repo}/bin" "${dest}/bin"
	printf '%s\n' 'this is not valid Pkl {' >"${dest}/hk/hk.pkl"
}

run="${scratch}/run tmp"
run_fixture_isolated "${run}" "${fixture}" ||
	characterization_failed "the unchanged fixture must accept its clean pushes and reject its secret pushes"
[[ "$(cat "${run}/stdout")" == 'ok pre-push-empty-file-list' ]] || characterization_failed "unexpected success output"
expect_empty_file_list_push_verdicts "${run}/git-events.jsonl" || characterization_failed "the six local push verdicts changed"
if scratch_remote_left "${run}"; then
	characterization_failed "successful fixture left its scratch repositories behind"
fi

install_invalid_hook_profile "${scratch}/broken"
run="${scratch}/failure tmp"
status=0
run_fixture_isolated "${run}" "${scratch}/broken/tests/pre-push-empty-file-list-fixture.sh" || status=$?
[[ "${status}" -eq 1 ]] || characterization_failed "an invalid hook configuration must exit 1"
grep -Fxq 'FAIL pre-push-empty-file-list: the first push of a file must pass' "${run}/stderr" ||
	characterization_failed "the first failing scenario was not identified"
grep -Eq '^  \| .+' "${run}/stderr" || characterization_failed "the failed push diagnostic was not included"
[[ ! -s "${run}/stdout" ]] || characterization_failed "a failed fixture printed success output"
if scratch_remote_left "${run}"; then
	characterization_failed "failed fixture left its scratch repositories behind"
fi

echo 'ok pre-push-empty-file-list characterization'

#!/usr/bin/env bash
# gitleaks at pre-push: a repo with no .gitleaks.toml is normal, not fatal. The
# old check passed `--config .gitleaks.toml` unconditionally, so gitleaks FTLed
# on the missing file and vetoed every push out of a repo that never had one —
# including a repo with nothing to find. The check now passes --config only when
# the repo ships one, and gitleaks scans with its own embedded default rules
# otherwise, so:
#   1. a clean repo with no .gitleaks.toml pushes (was: FTL veto),
#   2. a pushed secret still blocks (the fallback did not silence the scan),
#   3. a repo .gitleaks.toml is still the rules that run (a custom rule fires).
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "${scratch}"' EXIT

fail() {
	echo "FAIL gitleaks-fallback: $*" >&2
	[[ ! -f "${scratch}/push.txt" ]] || sed 's/^/  | /' "${scratch}/push.txt" >&2
	exit 1
}

# The profile's hk config, active the way bootstrap links it, run by git's
# pre-push hook, with only the gitleaks step selected: another step's verdict
# on the fixture's files cannot decide this one.
mkdir -p "${scratch}/hk-config"
ln -s "${repo}/hk/hk.pkl" "${scratch}/hk-config/config.pkl"
steps="-S gitleaks"
# The profile's bin directory on PATH, as home/gitconfig's hook command puts it.
# The scratch gitconfig defines only the pre-push hook, so fixture setup commits
# run no hooks; the pushes under test run the real one.
printf '[hook "hk-pre-push"]\n\tevent = pre-push\n\tcommand = PATH="${PATH}:%s/bin" hk run pre-push %s\n' \
	"${repo}" "${steps}" >"${scratch}/gitconfig"
export HK_CONFIG_DIR="${scratch}/hk-config" GIT_CONFIG_GLOBAL="${scratch}/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
# Unset, not set to 0: the pushes under test must run the hook.
unset HK HK_FILE

commit() { # <message>
	git -C "${scratch}/work" add -A
	git -C "${scratch}/work" -c commit.gpgsign=false commit -qm "$1"
}
push() { # <cwd> <git args...>
	local cwd="$1"
	shift
	(cd "${cwd}" && git "$@") >"${scratch}/push.txt" 2>&1
}
command -v gitleaks >/dev/null || fail "gitleaks is not installed; mise install pins it"

new_work() { # <label>
	rm -rf "${scratch}/remote.git" "${scratch}/work"
	git init -q --bare "${scratch}/remote.git"
	git init -q -b main "${scratch}/work"
	git -C "${scratch}/work" remote add origin "${scratch}/remote.git"
}

# 1. A clean repo without .gitleaks.toml pushes: no FTL, no finding.
new_work
printf 'hello\n' >"${scratch}/work/a.txt"
commit "feat: first file"
push "${scratch}/work" push -q origin main || fail "a clean repo without .gitleaks.toml must push"
grep -qi 'FTL' "${scratch}/push.txt" && fail "gitleaks must not FTL on a missing repo config"

# 2. A pushed secret still blocks without a repo config: the default-rules
#    fallback is a scan, not a skip. The token is the fake AWS key from
#    gitleaks' own test data, assembled at run time so this fixture never
#    carries a complete credential literal itself.
new_work
printf 'awsToken = AKIA%s\n' 'LALEMEL33243OLIA' >"${scratch}/work/creds.txt"
commit "feat: add a token"
if push "${scratch}/work" push -q origin main; then fail "a pushed secret must block without a repo config"; fi

# 3. A repo .gitleaks.toml is still the rules that run: a custom rule flags a
#    marker only it knows (3a), and the same marker in a repo with no
#    .gitleaks.toml stays clean (3b) — the pair proves --config was applied,
#    because the default rules do not know the marker.
new_work
cat >"${scratch}/work/.gitleaks.toml" <<'TOML'
title = "fixture rules"

[[rules]]
id = "fixture-marker"
description = "fixture-only marker"
regex = 'ZZFIXTUREZZ-[0-9]+'
TOML
printf 'ZZFIXTUREZZ-123\n' >"${scratch}/work/note.txt"
commit "feat: add a fixture marker"
if push "${scratch}/work" push -q origin main; then fail "3a: the repo custom rule must block the marker"; fi

new_work
printf 'ZZFIXTUREZZ-123\n' >"${scratch}/work/note.txt"
commit "feat: add a fixture marker"
push "${scratch}/work" push -q origin main ||
	fail "3b: the default rules alone must let the marker through; if they flag it, 3a proved nothing"

echo "ok gitleaks-fallback"
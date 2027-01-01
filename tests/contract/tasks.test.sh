#!/usr/bin/env bash
# Characterize tests/contract/tasks.sh: its task render check must dry-run every
# task in the overlay and fail when any does not render, and its formatter check
# must require dprint-rustfmt to leave a 2024-edition crate unchanged in both
# stdin and file modes.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fixture="$here/tasks.sh"
wrapper="$(cd "$here/../.." && pwd)/bin/dprint-rustfmt"
workDir="$(mktemp -d)"
callLogPath="$workDir/calls.log"
export DWRAP_LOG="$callLogPath"
trap 'rm -rf "$workDir"' EXIT

valid_overlay='[tasks.alpha]
run = "echo alpha"

[tasks.beta]
run = "echo beta"
'

# ${#array[@]} reads as an unterminated Tera comment when mise renders the task.
broken_render_overlay='[tasks.alpha]
run = "echo alpha"

[tasks.zbroken]
run = "echo ${#array[@]}"
'

empty_overlay='[env]
FIXTURE = "empty"
'

fail() { # <message>
	printf 'FAIL tasks.test.sh: %s\n' "$*" >&2
	exit 1
}

writeOverlay() { # <name> <path>
	case "$1" in
	valid_overlay) printf '%s' "$valid_overlay" >"$2" ;;
	broken_render_overlay) printf '%s' "$broken_render_overlay" >"$2" ;;
	empty_overlay) printf '%s' "$empty_overlay" >"$2" ;;
	*) fail "unknown overlay: $1" ;;
	esac
}

# A generated world as world.sh expects it: the overlay, the active hk config
# placeholder, and the installed dprint-rustfmt wrapper under bin.
buildWorld() { # <dir> <overlay-name> <wrapper>
	local dir="$1" overlay="$2" tool="$3"
	mkdir -p "$dir/bin"
	writeOverlay "$overlay" "$dir/personal-overlay.toml"
	touch "$dir/hk-config.pkl"
	cp "$tool" "$dir/bin/dprint-rustfmt"
	chmod +x "$dir/bin/dprint-rustfmt"
}

# One parameterized fake formatter for the four behaviors; each script logs its
# arguments, then reformats or fails only in the mode its behavior names.
fakeFormatter() { # <behavior> -> script path
	local behavior="$1" script="$workDir/wrapper-$1"
	if [[ ! -f "$workDir/fake-formatter.template" ]]; then
		cat >"$workDir/fake-formatter.template" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DWRAP_LOG"
case "__BEHAVIOR__" in
	stdin-changes) [[ "${1:-}" == "--stdin-path" ]] || exit 0; cat >/dev/null; printf 'use std::collections::{hash_map, HashMap};\n\nfn main() {}\n' ;;
	file-changes) [[ "${1:-}" == "--stdin-path" ]] && { cat; exit 0; }; for file in "$@"; do printf 'use std::collections::{hash_map, HashMap};\n\nfn main() {}\n' >"$file"; done ;;
	stdin-fails) [[ "${1:-}" == "--stdin-path" ]] || exit 0; cat >/dev/null; exit 3 ;;
	file-fails) [[ "${1:-}" == "--stdin-path" ]] && { cat; exit 0; }; exit 4 ;;
esac
EOF
	fi
	sed "s/__BEHAVIOR__/$behavior/" "$workDir/fake-formatter.template" >"$script"
	chmod +x "$script"
	printf '%s' "$script"
}

assertFixturePasses() { # <name> <log> <status>
	local name="$1" logPath="$2" status="$3"
	if [[ "$status" -ne 0 ]]; then
		sed 's/^/  | /' "$logPath" >&2
		fail "$name: expected the fixture to pass"
	fi
	grep -qF 'contract task fixtures ok' "$logPath" ||
		fail "$name: missing success line"
}

assertFixtureFails() { # <name> <log> <status> [must-mention]
	local name="$1" logPath="$2" status="$3" mention="${4:-}"
	if [[ "$status" -eq 0 ]]; then
		sed 's/^/  | /' "$logPath" >&2
		fail "$name: expected the fixture to fail"
	fi
	if grep -qF 'contract task fixtures ok' "$logPath"; then
		fail "$name: reported success after a failure"
	fi
	if [[ -n "$mention" ]]; then
		grep -qF -- "$mention" "$logPath" ||
			fail "$name: failure does not name $mention"
	fi
}

assertFormatterCalled() { # <name> <stdin|file>
	local name="$1" mode="$2"
	awk -v mode="$mode" '
		mode == "stdin" && /--stdin-path .*src\/main\.rs/ { found = 1 }
		mode == "file" && /src\/main\.rs/ && !/--stdin-path/ { found = 1 }
		END { exit found ? 0 : 1 }
	' "$callLogPath" ||
		fail "$name: wrapper was not called in $mode mode on src/main.rs"
}

runCase() { # <name> <expect> <overlay> <behavior> <mode>
	local name="$1" expect="$2" overlay="$3" behavior="$4" mode="$5"
	local worldDir="$workDir/$name" logPath="$workDir/$name.log" status=0 tool="$wrapper"
	if [[ -n "$behavior" ]]; then
		tool="$(fakeFormatter "$behavior")"
	fi
	buildWorld "$worldDir" "$overlay" "$tool"
	: >"$callLogPath"
	(cd "$here" && bash "$fixture" "$worldDir") >"$logPath" 2>&1 || status=$?
	case "$expect" in
	pass) assertFixturePasses "$name" "$logPath" "$status" ;;
	fail) assertFixtureFails "$name" "$logPath" "$status" ;;
	fail:*) assertFixtureFails "$name" "$logPath" "$status" "${expect#fail:}" ;;
	*) fail "$name: unknown expectation $expect" ;;
	esac
	if [[ -n "$mode" ]]; then
		assertFormatterCalled "$name" "$mode"
	fi
}

# Case rows: name | expectation (pass, fail, fail:<mentioned>) | overlay variable | fake formatter behavior | expected call mode.
cases=(
	"renders-every-task|pass|valid_overlay||"
	"task-render-fails|fail:zbroken|broken_render_overlay||"
	"empty-task-list-rejected|fail|empty_overlay||"
	"rustfmt-stdin-reformats|fail|valid_overlay|stdin-changes|stdin"
	"rustfmt-file-reformats|fail|valid_overlay|file-changes|file"
	"rustfmt-stdin-exit|fail|valid_overlay|stdin-fails|stdin"
	"rustfmt-file-exit|fail|valid_overlay|file-fails|file"
)
for row in "${cases[@]}"; do
	IFS='|' read -r name expect overlay behavior mode <<<"$row"
	runCase "$name" "$expect" "$overlay" "$behavior" "$mode"
done

echo "tasks.test.sh ok"

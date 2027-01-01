#!/usr/bin/env bash
# Characterize tests/contract/tasks.sh: its task render check must dry-run every
# task in the overlay and fail when any does not render, and its formatter check
# must require dprint-rustfmt to leave a 2024-edition crate unchanged in both
# stdin and file modes.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fixture="$here/tasks.sh"
wrapper="$repo/bin/dprint-rustfmt"
work="$(mktemp -d)"
calls="$work/calls.log"
export DWRAP_LOG="$calls"
trap 'rm -rf "$work"' EXIT

fail() {
	echo "FAIL tasks.test.sh: $*" >&2
	exit 1
}

# A generated world as world.sh expects it: the overlay, the active hk config
# placeholder, and the installed dprint-rustfmt wrapper under bin.
make_world() { # <name> <overlay> [wrapper]
	local dir="$work/$1" overlay="$2" tool="${3:-}"
	mkdir -p "$dir/bin"
	printf '%s' "$overlay" >"$dir/personal-overlay.toml"
	touch "$dir/hk-config.pkl"
	if [[ -n "$tool" ]]; then
		cp "$tool" "$dir/bin/dprint-rustfmt"
	else
		cp "$wrapper" "$dir/bin/dprint-rustfmt"
	fi
	chmod +x "$dir/bin/dprint-rustfmt"
	printf '%s' "$dir"
}

run_fixture() { # <world> <log>
	(cd "$here" && bash "$fixture" "$1") >"$2" 2>&1
}

expect_success() { # <name> <world>
	local log="$work/$1.log"
	if ! run_fixture "$2" "$log"; then
		sed 's/^/  | /' "$log" >&2
		fail "$1: expected the fixture to pass"
	fi
	grep -qF 'contract task fixtures ok' "$log" ||
		fail "$1: missing success line"
}

expect_failure() { # <name> <world>
	local log="$work/$1.log"
	if run_fixture "$2" "$log"; then
		sed 's/^/  | /' "$log" >&2
		fail "$1: expected the fixture to fail"
	fi
	if grep -qF 'contract task fixtures ok' "$log"; then
		fail "$1: reported success after a failure"
	fi
}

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

cat >"$work/wrapper-stdin-changes" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DWRAP_LOG"
if [[ "${1:-}" == "--stdin-path" ]]; then
	cat >/dev/null
	printf 'use std::collections::{hash_map, HashMap};\n\nfn main() {}\n'
fi
EOF

cat >"$work/wrapper-file-changes" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DWRAP_LOG"
if [[ "${1:-}" == "--stdin-path" ]]; then
	cat
else
	for file in "$@"; do
		printf 'use std::collections::{hash_map, HashMap};\n\nfn main() {}\n' >"$file"
	done
fi
EOF

cat >"$work/wrapper-stdin-fails" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DWRAP_LOG"
if [[ "${1:-}" == "--stdin-path" ]]; then
	cat >/dev/null
	exit 3
fi
EOF

cat >"$work/wrapper-file-fails" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$DWRAP_LOG"
if [[ "${1:-}" == "--stdin-path" ]]; then
	cat
	exit 0
fi
exit 4
EOF
chmod +x "$work"/wrapper-*

# The real wrapper and rustfmt agree on the 2024 edition for the fixture crate;
# every listed task dry-runs cleanly.
valid_world="$(make_world valid "$valid_overlay")"
expect_success renders-every-task "$valid_world"

# A later task that Tera rejects must fail the whole fixture, after the earlier
# task's dry run, and the failure must name it.
broken_render_world="$(make_world broken-render "$broken_render_overlay")"
expect_failure task-render-fails "$broken_render_world"
grep -qF 'zbroken' "$work/task-render-fails.log" ||
	fail "task-render-fails: failure does not name the unrenderable task"

# An overlay with no tasks cannot prove rendering and must fail.
empty_world="$(make_world empty-tasks "$empty_overlay")"
expect_failure empty-task-list-rejected "$empty_world"

# A formatter that emits 2015-ordered imports on stdin reformats the 2024 file.
: >"$calls"
stdin_changes_world="$(make_world rustfmt-stdin-changes "$valid_overlay" "$work/wrapper-stdin-changes")"
expect_failure rustfmt-stdin-reformats "$stdin_changes_world"
grep -qE -- '--stdin-path .*src/main\.rs' "$calls" ||
	fail "rustfmt-stdin-reformats: wrapper was not called in stdin mode on src/main.rs"

# A formatter that rewrites the file in place reformats the 2024 file.
: >"$calls"
file_changes_world="$(make_world rustfmt-file-changes "$valid_overlay" "$work/wrapper-file-changes")"
expect_failure rustfmt-file-reformats "$file_changes_world"
if ! grep -q -- 'src/main.rs' <(grep -v -- '--stdin-path' "$calls"); then
	fail "rustfmt-file-reformats: wrapper was not called in file mode on src/main.rs"
fi

# A failing wrapper invocation is fatal in each mode, even when its output and
# the file are left unchanged.
: >"$calls"
stdin_fails_world="$(make_world rustfmt-stdin-fails "$valid_overlay" "$work/wrapper-stdin-fails")"
expect_failure rustfmt-stdin-exit "$stdin_fails_world"
grep -qE -- '--stdin-path .*src/main\.rs' "$calls" ||
	fail "rustfmt-stdin-exit: wrapper was not called in stdin mode on src/main.rs"

: >"$calls"
file_fails_world="$(make_world rustfmt-file-fails "$valid_overlay" "$work/wrapper-file-fails")"
expect_failure rustfmt-file-exit "$file_fails_world"
if ! grep -q -- 'src/main.rs' <(grep -v -- '--stdin-path' "$calls"); then
	fail "rustfmt-file-exit: wrapper was not called in file mode on src/main.rs"
fi

echo "tasks.test.sh ok"

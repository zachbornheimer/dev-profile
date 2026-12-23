#!/usr/bin/env bash
set -euo pipefail

bin=$(cd "$(dirname "$0")" && pwd)/dev-profile-worktree-builds
root=$(mktemp -d)
fake_bin=$(mktemp -d)
holder_pid=

cleanup() {
	[[ -n $holder_pid ]] && kill "$holder_pid" 2>/dev/null || true
	rm -rf "$root" "$fake_bin"
}
trap cleanup EXIT

shadow_birth_epoch() {
	cat >"$fake_bin/stat" <<'EOF'
#!/usr/bin/env bash
path=${*: -1}
case $path in
*/old/.git | */old/.git/* | */busy/.git | */busy/.git/* | */dry/.git | */dry/.git/*)
	printf '1000\n'
	;;
*/mid/.git | */mid/.git/*)
	# Six hours old: past the pressure gate (4h), inside the normal gate (24h).
	printf '%s\n' "$(($(date +%s) - 21600))"
	;;
*) exec /usr/bin/stat "$@" ;;
esac
EOF
	chmod +x "$fake_bin/stat"
}

write_worktree() {
	local name=$1
	local dir=$root/$name
	mkdir -p "$dir/node_modules/pkg" "$dir/target" "$dir/apps/web/node_modules" "$dir/vendor"
	git -C "$dir" init -q
	git -C "$dir" config user.email t@example.com
	git -C "$dir" config user.name t
	printf 'node_modules/\n.next/\n.venv/\nvendor/\n!target/\n!target/**\n' >"$dir/.gitignore"
	printf 'tracked\n' >"$dir/keep.txt"
	printf 'force-added\n' >"$dir/target/keep.o"
	printf 'dep\n' >"$dir/node_modules/pkg/index.js"
	printf 'nested\n' >"$dir/apps/web/node_modules/x"
	printf 'php\n' >"$dir/vendor/autoload.php"
	git -C "$dir" add .gitignore keep.txt target/keep.o
	git -C "$dir" commit -qm 'chore: init'
}

hold_cwd() {
	local dir=$1
	local ready
	coproc holder { cd "$dir" && printf 'ready\n' && exec sleep 120; }
	IFS= read -r ready <&"${holder[0]}"
	# shellcheck disable=SC2154  # coproc defines holder_PID
	holder_pid=$holder_PID
	[[ $ready == ready ]]
}

report_has() {
	local report=$1
	local needle=$2
	grep -q -- "$needle" <<<"$report"
}

report_lacks() {
	local report=$1
	local needle=$2
	local why=$3
	if grep -q -- "$needle" <<<"$report"; then
		printf '%s\n' "$why" >&2
		exit 1
	fi
}

usage_status() {
	set +e
	"$bin" "$@" >/dev/null
	local status=$?
	set -e
	printf '%s\n' "$status"
}

shadow_birth_epoch
write_worktree old
write_worktree young
write_worktree busy
write_worktree dry
write_worktree mid
mkdir -p "$root/not-a-worktree/node_modules"
printf 'leave\n' >"$root/not-a-worktree/node_modules/x"
hold_cwd "$root/busy"
export PATH="$fake_bin:$PATH"

# Pressure mode is pinned off here so the host's real free space cannot change
# these assertions.
dry=$("$bin" --root "$root" --min-age=24h --pressure-free-pct=0 --dry-run)
printf '%s\n' "$dry"
report_has "$dry" "WOULD rm $root/old/node_modules"
report_has "$dry" "WOULD rm $root/dry/node_modules"
report_has "$dry" "skip busy $root/busy"
report_lacks "$dry" "WOULD rm $root/young" "young worktree was selected"
report_lacks "$dry" "WOULD rm $root/old/target" "tracked target was selected"
[[ -f $root/old/node_modules/pkg/index.js ]]

report_lacks "$dry" "WOULD rm $root/mid" "six-hour-old worktree was selected without pressure"
report_has "$dry" "pressure=0"

live=$("$bin" --root "$root" --min-age=24h --pressure-free-pct=0)
printf '%s\n' "$live"
[[ ! -e $root/old/node_modules ]]
[[ ! -e $root/old/apps/web/node_modules ]]
[[ ! -e $root/old/vendor ]]
[[ -f $root/old/keep.txt ]]
[[ -f $root/old/target/keep.o ]]
[[ -f $root/young/node_modules/pkg/index.js ]]
[[ -f $root/busy/node_modules/pkg/index.js ]]
[[ ! -e $root/dry/node_modules ]]
[[ -f $root/dry/keep.txt ]]
[[ -f $root/dry/target/keep.o ]]
[[ -f $root/not-a-worktree/node_modules/x ]]
[[ -f $root/mid/node_modules/pkg/index.js ]]
report_has "$live" "young=2"
report_has "$live" "busy=1"
report_has "$live" "failed=0"

# Under pressure (free space below the threshold; 101 always qualifies) the age
# gate drops to --pressure-min-age: the six-hour-old tree is swept, the fresh
# one and the one a process holds are not.
pressured=$("$bin" --root "$root" --min-age=24h --pressure-min-age=4h --pressure-free-pct=101)
printf '%s\n' "$pressured"
report_has "$pressured" "disk pressure"
report_has "$pressured" "pressure=1"
[[ ! -e $root/mid/node_modules ]]
[[ -f $root/mid/keep.txt ]]
[[ -f $root/young/node_modules/pkg/index.js ]]
[[ -f $root/busy/node_modules/pkg/index.js ]]
report_has "$pressured" "young=1"
[[ $(usage_status --pressure-free-pct=abc) -eq 2 ]]

# --if-pressure with ample free space must exit before touching any worktree.
write_worktree calm
idle=$("$bin" --root "$root" --min-age=1 --pressure-free-pct=0 --if-pressure)
printf '%s\n' "$idle"
report_has "$idle" "no disk pressure"
[[ -f $root/calm/node_modules/pkg/index.js ]]
[[ -f $root/young/node_modules/pkg/index.js ]]
[[ $(usage_status --min-age=nope) -eq 2 ]]

printf 'dev-profile-worktree-builds.test.sh: ok\n'

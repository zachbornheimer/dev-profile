#!/usr/bin/env bash
# Exercise mise's actual parser, unit renderer and apply against a user-manager seam.
set -euo pipefail
root="${1:?usage: fork-scheduling-fixture.sh <repo>}"
mise_bin="$(command -v mise)"
work="$(mktemp -d)"
trap 'rc=$?; if (( rc != 0 )); then cat "$work/unsupported" "$work/apply" "$work/reapply" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/bin" "$work/runtime" "$work/state"
python3 - "$root/config/mise.toml" "$work/config.toml" <<'PY'
import pathlib
import sys
import tomllib

source = pathlib.Path(sys.argv[1]).read_text()
config = tomllib.loads(source)
units = config['bootstrap']['linux']['systemd']['units']
names = ('omp-daily-sync', 'fork-daily-sync')
selected = {name + suffix for name in names for suffix in ('', '-timer')}
assert selected <= units.keys(), 'missing canonical Linux omp/fork schedules'
for name in names:
    service, timer = units[name], units[name + '-timer']
    assert service['type'] == 'oneshot'
    assert service['start'] is False and service['wanted_by'] == []
    assert service['working_directory'] == '%h'
    assert service['timeout_start_sec'] not in ('0', 'infinity', '')
    assert service['standard_output'] == service['standard_error'] == 'journal'
    assert timer['persistent'] is True and timer['unit'] == name
assert units['omp-daily-sync-timer']['on_calendar'] == '*-*-* 05,17:00:00'
assert units['fork-daily-sync-timer']['on_calendar'] == '*-*-* 04,16:00:00'
mac = config['bootstrap']['macos']['launchd']['agents']['omp-daily-sync']
assert mac['start_calendar_interval'] == [{'hour': 5, 'minute': 0}, {'hour': 17, 'minute': 0}]
assert 'exec fork install oh-my-pi' in mac['args'][-1]
# Keep each selected declaration verbatim; mise owns parsing and rendering.
blocks = source.split('\n[')
pathlib.Path(sys.argv[2]).write_text(''.join(
    '\n[' + block for block in blocks[1:]
    if block.split(']', 1)[0] in {'bootstrap.linux.systemd.units.' + name for name in selected}
))
# Render only the canonical child-file declarations for a track-only bin directory.
import json
root = pathlib.Path(sys.argv[1]).parent.parent
deploy = pathlib.Path(sys.argv[2]).parent / 'deploy'
deploy.mkdir()
entries = []
for name in ('omp', 'fork'):
    target = f'~/.local/share/dev-profile/bin/dev-profile-{name}-sync'
    entry = config['dotfile_groups']['dev-profile']['entries'][target]
    assert entry['mode'] == 'copy' and entry['permissions'] == '755'
    entries.append(f'[dotfiles.{json.dumps(target)}]\nsource = {json.dumps(str(root / entry["source"]))}\nmode = "copy"\npermissions = "755"\n')
(deploy / 'mise.toml').write_text('\n'.join(entries))
PY
cat >"$work/bin/systemctl" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$CALL_LOG"
[[ "$1" == --user ]] || exit 9
shift
unit="${*: -1}"
case "$1" in
is-active) [[ -f "$MANAGER_STATE/$unit.active" ]] ;;
is-enabled) if [[ -f "$MANAGER_STATE/$unit.enabled" ]]; then echo enabled; else echo disabled; exit 1; fi ;;
enable) touch "$MANAGER_STATE/$unit.enabled" ;;
disable) rm -f "$MANAGER_STATE/$unit.enabled" ;;
restart|start) touch "$MANAGER_STATE/$unit.active" ;;
stop) rm -f "$MANAGER_STATE/$unit.active" ;;
daemon-reload) ;;
*) echo "unexpected systemctl $*" >&2; exit 9 ;;
esac
SHIM
chmod +x "$work/bin/systemctl"
export HOME="$work/home" XDG_CONFIG_HOME="$work/home/.config"
export MISE_CONFIG_DIR="$XDG_CONFIG_HOME/mise" MISE_GLOBAL_CONFIG_FILE="$work/config.toml"
export MISE_SYSTEM_CONFIG_FILE="$work/system.toml" MISE_DATA_DIR="$work/home/data" MISE_STATE_DIR="$work/home/state"
export MISE_CACHE_DIR="$work/home/cache" MISE_TRUSTED_CONFIG_PATHS="$work"
export CALL_LOG="$work/calls" MANAGER_STATE="$work/state" PATH="$work/bin:$PATH"
unset SUDO_USER DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR
cd "$work"
"$mise_bin" bootstrap linux systemd-units status >"$work/unsupported" 2>&1
"$mise_bin" bootstrap linux systemd-units apply --yes >>"$work/unsupported" 2>&1
grep -Fq 'systemd user manager not available' "$work/unsupported"
[[ ! -e "$CALL_LOG" ]] # no attempted activation when no manager exists
[[ ! -d "$XDG_CONFIG_HOME/systemd/user" ]]
export XDG_RUNTIME_DIR="$work/runtime" DBUS_SESSION_BUS_ADDRESS="unix:path=$work/runtime/bus"
"$mise_bin" bootstrap linux systemd-units apply --yes >"$work/apply" 2>&1
python3 - "$XDG_CONFIG_HOME/systemd/user" "$work/state" <<'PY'
import configparser
import pathlib
import sys

units, state = map(pathlib.Path, sys.argv[1:])
assert len(list(units.iterdir())) == 4
for name, hours in [('omp-daily-sync', '05,17'), ('fork-daily-sync', '04,16')]:
    service_name = f'dev.mise.{name}.service'
    timer_name = f'dev.mise.{name}-timer.timer'
    service = configparser.ConfigParser(interpolation=None, strict=False)
    service.read(units / service_name)
    assert service['Service']['Type'] == 'oneshot'
    assert service['Service']['ExecStart'] == f'%h/.local/share/dev-profile/bin/dev-profile-{name.removesuffix("-daily-sync")}-sync'
    environment = '\n'.join(line for line in (units / service_name).read_text().splitlines() if line.startswith('Environment='))
    assert '%h/.local/bin' in environment
    assert '%h/.local/share/mise/shims' in environment
    assert not (state / (service_name + '.active')).exists()
    assert not (state / (service_name + '.enabled')).exists()
    timer = configparser.ConfigParser(interpolation=None)
    timer.read(units / timer_name)
    assert timer['Timer']['OnCalendar'] == f'*-*-* {hours}:00:00'
    assert timer.getboolean('Timer', 'Persistent')
    assert timer['Timer']['Unit'] == service_name
    assert timer['Install']['WantedBy'] == 'timers.target'
    assert (state / (timer_name + '.active')).exists()
    assert (state / (timer_name + '.enabled')).exists()
PY
cp "$CALL_LOG" "$work/first-calls"
"$mise_bin" bootstrap linux systemd-units apply --yes >"$work/reapply" 2>&1
# An already-converged setup may observe, but must not mutate the manager.
tail -n +"$(($(wc -l <"$work/first-calls") + 1))" "$CALL_LOG" >"$work/reapply-calls"
if grep -Eq -- '--user (enable|disable|restart|start|stop|daemon-reload)' "$work/reapply-calls"; then
	echo 'FAIL fork scheduling fixture: reapply mutated converged schedules' >&2
	exit 1
fi
"$mise_bin" -C "$work/deploy" dot apply --yes >"$work/deploy.out" 2>&1
for name in omp fork; do
	cmp "$root/bin/dev-profile-$name-sync" "$HOME/.local/share/dev-profile/bin/dev-profile-$name-sync"
	[[ -x "$HOME/.local/share/dev-profile/bin/dev-profile-$name-sync" ]]
done
"$mise_bin" -C "$work/deploy" dot apply --dry-run >"$work/deploy-again" 2>&1
if grep -Eq '^(cp|ln|chmod) ' "$work/deploy-again"; then
	echo 'FAIL fork scheduling fixture: entrypoint reapply did not converge' >&2
	exit 1
fi
# Exercise the command the generated omp unit actually invokes, without installing.
cat >"$work/bin/fork" <<'SHIM'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALL_LOG"
[[ "$*" == 'install oh-my-pi' ]] || exit 9
exit "${INSTALL_EXIT:-0}"
SHIM
cat >"$work/bin/mise" <<'SHIM'
#!/usr/bin/env bash
[[ "$*" == 'current github:zachbornheimer/oh-my-pi' ]] || exit 9
printf '%s\n' "$ACTIVE_VERSION"
SHIM
cat >"$work/bin/omp" <<'SHIM'
#!/usr/bin/env bash
[[ "$*" == --version ]] || exit 9
printf 'omp\n%s\n' "$INSTALLED_IDENTITY"
SHIM
chmod +x "$work/bin/fork" "$work/bin/mise" "$work/bin/omp"
export OMP_ENTRYPOINT="$work/bin/omp" ACTIVE_VERSION=fixture-release
export INSTALLED_IDENTITY=build-fixture-release
bash "$root/bin/dev-profile-omp-sync" >"$work/install"
grep -Fxq 'install oh-my-pi' "$CALL_LOG"
grep -Fxq "omp sync: $INSTALLED_IDENTITY" "$work/install"
# The real scheduler does not require setup:personal's optional ~/.local/bin link.
mkdir -p "$MISE_DATA_DIR/shims"
ln -s "$work/bin/omp" "$MISE_DATA_DIR/shims/omp"
unset OMP_ENTRYPOINT
bash "$root/bin/dev-profile-omp-sync" >"$work/shim-install"
grep -Fxq "omp sync: $INSTALLED_IDENTITY" "$work/shim-install"
export INSTALLED_IDENTITY=build-stale
if bash "$root/bin/dev-profile-omp-sync" >"$work/mismatch" 2>&1; then
	echo 'FAIL fork scheduling fixture: stale installed identity accepted' >&2
	exit 1
fi
grep -Fq "but mise has 'build-fixture-release'" "$work/mismatch"
export INSTALL_EXIT=7
if bash "$root/bin/dev-profile-omp-sync" >"$work/install-failed" 2>&1; then
	echo 'FAIL fork scheduling fixture: install failure accepted' >&2
	exit 1
fi
echo 'fork scheduling fixture ok'

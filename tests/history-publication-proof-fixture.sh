#!/usr/bin/env bash
# Isolated consumer regressions: no live history, service, board or publisher.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$root" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = []
with tempfile.TemporaryDirectory() as directory:
    work = Path(directory)
    home = work / "home"
    tools = work / "bin"
    home.mkdir()
    tools.mkdir()
    env = dict(os.environ, HOME=str(home), PATH=f"{tools}:" + os.environ["PATH"],
               MISE_HISTORY_AGENT_ENV=str(work / "absent"),
               MISE_HISTORY_REPAIR_STATE=str(work / "state"),
               MISE_HISTORY_LOG_DIR=str(work / "logs"),
               MISE_HISTORY_WATCHDOG_PATH_PREFIX=str(tools),
               MISE_HISTORY_WATCHDOG_OS="Linux")
    def stub(name, body):
        path = tools / name
        path.write_text("#!/usr/bin/env bash\n" + body + "\n")
        path.chmod(0o755)
        return str(path)
    def run(args, **kwargs):
        return subprocess.run(args, env=env, text=True, capture_output=True, timeout=15, **kwargs)
    stub("mise", 'case "$*" in "dot status"*) exit 9 ;; *) exit 0 ;; esac')
    env["MISE_HISTORY_WATCHDOG_MISE"] = str(tools / "mise")
    plan = run(["bash", str(root / "bin/dev-profile-mise-history-repair"),
                "--class", "publishing-blocked", "--detail", "fixture", "--dry-run"])
    proof = next(line.removeprefix("proof=run: ").removesuffix(" size=medium")
                 for line in plan.stdout.splitlines() if line.startswith("proof=run: "))
    if run(["bash", "-c", proof]).returncode == 0:
        failures.append("generated proof certified failed producer with empty stdout")
    env["MISE_HISTORY_WATCHDOG_PGREP"] = stub("pgrep", "exit 1")
    env["MISE_HISTORY_WATCHDOG_HEAL"] = stub("heal", "exit 0")
    env["MISE_HISTORY_WATCHDOG_REPAIR"] = stub("repair", f'printf "%s\\n" "$*" >>"{work}/calls"')
    stub("systemctl", "echo 12345")
    stub("notify-send", "exit 0")
    state = work / "state"
    state.mkdir()
    ledger = state / "repair-publishing-blocked"
    ledger.write_text("attempts=1\n")
    tick = run(["bash", str(root / "bin/dev-profile-mise-history-watchdog")])
    calls = (work / "calls").read_text() if (work / "calls").exists() else ""
    if "--clear" in calls:
        failures.append("watchdog cleared ledger after failed publication observation")
    if tick.returncode:
        failures.append(f"watchdog crashed: {tick.stderr}")

    # Reuse signed commits for a three-checkpoint backlog and remote advances.
    def git(*args):
        result = run(["git", *map(str, args)])
        assert result.returncode == 0, result.stderr
        return result.stdout.strip()
    repo = work / "history.git"
    remote = work / "remote.git"
    git("init", "--quiet", "--bare", repo)
    tree = git("--git-dir", repo, "mktree")
    tips = []
    for number in range(3):
        args = ['git', '--git-dir', str(repo), 'commit-tree', tree]
        if tips:
            args += ['-p', tips[-1]]
        # Use the real profile's normal identity and signing configuration.
        result = subprocess.run(args, env=os.environ, input=f'fixture {number}\n',
                                text=True, capture_output=True, timeout=15)
        assert result.returncode == 0, result.stderr
        tips.append(result.stdout.strip())
    oldest, middle, newest = tips
    git('--git-dir', repo, 'update-ref', 'refs/heads/fixture', newest)
    git("clone", "--quiet", "--bare", repo, remote)
    def refs(local=middle, upstream=middle):
        git("--git-dir", repo, "update-ref", "refs/heads/fixture", local)
        git("--git-dir", repo, "symbolic-ref", "HEAD", "refs/heads/fixture")
        git("--git-dir", remote, "update-ref", "refs/heads/fixture", upstream)
    refs()
    document = {'history': {
        'enabled': True, 'history_repo': str(repo), 'checkpoints': 3,
        'unsaved': [], 'pending_operations': 0, 'unavailable': None,
        'sync': {'origin': str(remote), 'branch': 'fixture', 'mode': 'sync',
                 'last_publish': None, 'last_fetch': None, 'last_apply': None,
                 'last_error': None, 'failing_since': None, 'consecutive_failures': 0,
                 'application_failure': None, 'validation_error': None,
                 'pending_applications': [], 'conflicts': [], 'declarations_changed': False}}}
    status_path = work / "status.json"
    control = work / "control.json"
    count = work / "reads"
    status_path.write_text(json.dumps(document))
    control.write_text('{}')
    producer = tools / "mise"
    producer.write_text('''#!/usr/bin/env python3
import json, subprocess, sys, time
from pathlib import Path
base = Path(__file__).parent.parent
control = json.loads((base / 'control.json').read_text())
if sys.argv[1:4] != ['dot', 'status', '--json']:
    sys.exit(0)
count = base / 'reads'
n = int(count.read_text()) + 1 if count.exists() else 1
count.write_text(str(n))
if control.get('sleep'): time.sleep(control['sleep'])
if n > 1 and control.get('concurrent'):
    subprocess.run(['git', '--git-dir', control['repo'], 'update-ref',
                    'refs/heads/fixture', control['concurrent']], check=True)
if n > 1 and control.get('remote_change'):
    subprocess.run(['git', '--git-dir', control['remote'], 'update-ref',
                    'refs/heads/fixture', control['remote_change']], check=True)
if n > 1 and control.get('after_error'):
    sys.exit(9)
print(control.get('raw', (base / 'status.json').read_text()), end='')
sys.exit(control.get('exit', 0))
''')
    producer.chmod(0o755)
    env['MISE_HISTORY_WATCHDOG_READ_LIMIT_S'] = '1'
    def reset_status():
        status_path.write_text(json.dumps(document))
        control.write_text('{}')
        count.unlink(missing_ok=True)
    def observe(options=None, changed=None, command=None):
        reset_status()
        if options:
            control.write_text(json.dumps(options))
        if changed:
            value = json.loads(json.dumps(document))
            changed(value['history'])
            status_path.write_text(json.dumps(value))
        return run(command or [str(root / 'bin/dev-profile-mise-history-publication')])
    def check(label, result, expected):
        if result.returncode != expected:
            failures.append(f'{label}: expected exit {expected}, got {result.returncode}: {result.stdout} {result.stderr}')
    plan = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                '--class', 'publishing-blocked', '--detail', 'fixture', '--dry-run'])
    proof = next(line.removeprefix('proof=run: ').removesuffix(' size=medium')
                 for line in plan.stdout.splitlines() if line.startswith('proof=run: '))
    proof_cmd = ['bash', '-c', proof]
    check('equal tips, supported nullable fields', observe(command=proof_cmd), 0)
    refs(upstream=newest)
    check('remote descendant', observe(command=proof_cmd), 0)
    refs()
    for label, options in [
        ('failed empty producer', {'exit': 9, 'raw': ''}),
        ('failed valid producer', {'exit': 9}), ('timeout', {'sleep': 2}),
        ('empty JSON', {'raw': ''}), ('invalid JSON', {'raw': '{'}),
        ('null error alone', {'raw': '{"history":{"sync":{"last_error":null}}}'})]:
        check(label, observe(options, command=proof_cmd), 2)
    for key, value in [('unsaved', None), ('unsaved', 'wrong'), ('enabled', 1),
                       ('pending_operations', '0'), ('history_repo', None)]:
        check('typed ' + key, observe(changed=lambda h, k=key, v=value: h.update({k: v}), command=proof_cmd), 2)
    for key in document['history']['sync']:
        check('missing sync ' + key, observe(changed=lambda h, k=key: h['sync'].pop(k), command=proof_cmd), 2)
    refs(local=newest)
    check('entire saved backlog unpublished', observe(command=proof_cmd), 1)
    refs(local=oldest, upstream=oldest)
    check('original baseline lost despite equal tips', observe(command=proof_cmd), 1)
    refs()
    check('missing baseline', observe(command=[str(root / 'bin/dev-profile-mise-history-publication'), '--proof']), 2)
    check('missing remote', observe(changed=lambda h: h['sync'].update(origin=str(work / 'absent.git')), command=proof_cmd), 2)
    git('--git-dir', remote, 'update-ref', '-d', 'refs/heads/fixture')
    check('missing branch despite cached tracking ref', observe(command=proof_cmd), 2)
    refs()
    # A fabricated baseline references an object that does not exist anywhere.
    import base64
    baseline = dict(repo=str(repo), origin=str(remote), branch='fixture', tip='f' * 40)
    encoded = base64.urlsafe_b64encode(json.dumps(baseline).encode()).decode()
    check('required commit unavailable', observe(command=[str(root / 'bin/dev-profile-mise-history-publication'), '--proof', '--baseline', encoded]), 2)
    for key, value in [('unsaved', ['unrelated/file']), ('pending_operations', 1), ('enabled', False)]:
        result = observe(changed=lambda h, k=key, v=value: h.update({k: v}), command=proof_cmd)
        check('capture unresolved ' + key, result, 1)
        assert json.loads(result.stdout)['published'] is True
    for key, value in [('pending_applications', ['x']), ('conflicts', [['x', 'conflict']]), ('mode', 'fetch')]:
        result = observe(changed=lambda h, k=key, v=value: h['sync'].update({k: v}), command=proof_cmd)
        check('incident unresolved ' + key, result, 1)
        assert json.loads(result.stdout)['published'] is True
        if key == 'pending_applications':
            assert json.loads(result.stdout)['classification'] == 'unresolved'
    check('concurrent checkpoint', observe({'concurrent': newest, 'repo': str(repo)}, command=proof_cmd), 2)
    refs()
    check('concurrent remote', observe({'remote_change': oldest, 'remote': str(remote)}, command=proof_cmd), 2)
    refs()
    check('second producer failure', observe({'after_error': True}, command=proof_cmd), 2)

    # Watchdog uses the actual verifier, retaining incident state and rescue copies.
    import shutil
    shutil.rmtree(state)
    state.mkdir()
    reset_status()
    baseline_result = run([str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-snapshot'])
    (state / 'repair-publication-baseline').write_text(baseline_result.stdout.strip())
    ledger.write_text('attempts=1\n')
    rescue = state / 'rescued' / 'both.local'
    rescue.parent.mkdir()
    rescue.write_text('preserved')
    calls_path = work / 'calls'
    calls_path.write_text('')
    observe({'exit': 9, 'raw': ''})
    check('inconclusive watchdog', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert not calls_path.read_text(), 'unknown publication spawned or cleared repair'
    assert ledger.exists() and rescue.read_text() == 'preserved'
    assert 'publication check unknown' in (work / 'logs/mise-history-watchdog.log').read_text()
    # Retry succeeds but its subsequent status read fails: no recovery or clear.
    reset_status()
    broken = json.loads(json.dumps(document))
    broken['history']['sync']['last_error'] = 'push failed'
    status_path.write_text(json.dumps(broken))
    control.write_text(json.dumps({'after_error': True}))
    check('inconclusive after successful retry', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert not calls_path.read_text(), 'retry failure spawned or cleared repair'
    assert 'cleared publish stall' not in (work / 'logs/mise-history-watchdog.log').read_text()
    reset_status()
    check('healthy later watchdog', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert '--clear' in calls_path.read_text()
    # Exercise the real clear operation, which must retain rescued copies.
    check('eligible ledger clear', run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--clear']), 0)
    assert not ledger.exists() and rescue.read_text() == 'preserved'
for failure in failures:
    print("FAIL:", failure, file=sys.stderr)
if failures:
    sys.exit(1)
print("history publication proof: ok")
PY

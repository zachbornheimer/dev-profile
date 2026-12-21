#!/usr/bin/env bash
# Isolated consumer regressions: no live history, service, board or publisher.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$root" <<'PY'
import base64
import json
import os
from pathlib import Path
import shlex
import shutil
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
    def proof_of(plan):
        line = next((l for l in plan.stdout.splitlines() if l.startswith('proof=run: ')), None)
        assert line, f'repair script produced no proof=run line: {plan.stdout!r}'
        assert line.endswith(' size=medium'), f'unexpected proof size token: {line!r}'
        return line.removeprefix('proof=run: ').removesuffix(' size=medium')
    def baseline_token(plan):
        proof = proof_of(plan)
        try:
            tokens = shlex.split(proof)
            return tokens[tokens.index('--baseline') + 1]
        except (ValueError, IndexError) as error:
            failures.append(f'proof has no parseable --baseline argument: {error}: {proof!r}')
            return None

    def baseline_of(plan):
        token = baseline_token(plan)
        if token is None:
            return None
        try:
            return json.loads(base64.urlsafe_b64decode(token))
        except ValueError as error:
            failures.append(f'proof baseline is not decodable: {error}')
            return None
    stub("mise", 'case "$*" in "dot status"*) exit 9 ;; *) exit 0 ;; esac')
    env["MISE_HISTORY_WATCHDOG_MISE"] = str(tools / "mise")
    plan = run(["bash", str(root / "bin/dev-profile-mise-history-repair"),
                "--class", "publishing-blocked", "--detail", "fixture", "--dry-run"])
    proof = proof_of(plan)
    if run(["bash", "-c", proof]).returncode == 0:
        failures.append("generated proof certified failed producer with empty stdout")
    env["MISE_HISTORY_WATCHDOG_PGREP"] = stub("pgrep", "exit 1")
    env["MISE_HISTORY_WATCHDOG_HEAL"] = stub("heal", "exit 0")
    env["MISE_HISTORY_WATCHDOG_REPAIR"] = stub("repair", f'printf "%s\\n" "$*" >>"{work}/calls"')
    stub("systemctl", "echo 12345")
    stub("notify-send", f'printf "%s\\n" "$*" >>"{work}/notifications"')
    state = work / "state"
    state.mkdir()
    ledger = state / "repair-publishing-blocked"
    unavailable = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                       '--class', 'publishing-blocked', '--detail', 'fixture'])
    assert unavailable.returncode == 2
    assert not (state / 'repair-publication-baseline').exists()
    ledger.write_text("attempts=1\n")
    tick = run(["bash", str(root / "bin/dev-profile-mise-history-watchdog")])
    calls = (work / "calls").read_text() if (work / "calls").exists() else ""
    if "--clear" in calls:
        failures.append("watchdog cleared ledger after failed publication observation")
    if tick.returncode:
        failures.append(f"watchdog crashed: {tick.stderr}")
    ledger.unlink(missing_ok=True)

    # Disposable objects need no developer identity or signing service.
    env.update(GIT_AUTHOR_NAME='fixture', GIT_COMMITTER_NAME='fixture',
               GIT_AUTHOR_EMAIL='fixture@example.invalid',
               GIT_COMMITTER_EMAIL='fixture@example.invalid', GIT_CONFIG_GLOBAL='/dev/null')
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
        result = run(args, input=f'fixture {number}\n')
        assert result.returncode == 0, result.stderr
        tips.append(result.stdout.strip())
    oldest, middle, newest = tips
    git('--git-dir', repo, 'update-ref', 'refs/heads/main', newest)
    git("clone", "--quiet", "--bare", repo, remote)
    def refs(local=middle, upstream=middle):
        git("--git-dir", repo, "update-ref", "refs/heads/main", local)
        git("--git-dir", repo, "symbolic-ref", "HEAD", "refs/heads/main")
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
import json, os, subprocess, sys, time
from pathlib import Path
base = Path(__file__).parent.parent
control = json.loads((base / 'control.json').read_text())
if sys.argv[1:4] != ['dot', 'status', '--json']:
    sys.exit(0)
if control.get('require_clean_git'):
    for key in control['require_clean_git']:
        if key in os.environ:
            if key == 'GIT_INDEX_FILE': Path(os.environ[key]).write_text('redirected index')
            sys.exit(23)
count = base / 'reads'
n = int(count.read_text()) + 1 if count.exists() else 1
count.write_text(str(n))
if control.get('sleep'): time.sleep(control['sleep'])
if n >= control.get('change_at', 2) and control.get('concurrent'):
    subprocess.run(['git', '--git-dir', control['repo'], 'update-ref',
                    'refs/heads/main', control['concurrent']], check=True)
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
    proof = proof_of(plan)
    proof_cmd = ['bash', '-c', proof]
    check('equal tips, supported nullable fields', observe(command=proof_cmd), 0)
    # The configured remote branch is not the local saved-history branch.
    refs(local=newest)
    git('--git-dir', repo, 'update-ref', '--no-deref', 'HEAD', middle)
    check('detached HEAD must not hide saved main backlog', observe(command=proof_cmd), 1)
    refs()
    git('--git-dir', repo, 'update-ref', '-d', 'refs/heads/main')
    git('--git-dir', repo, 'update-ref', '--no-deref', 'HEAD', middle)
    check('missing canonical saved branch', observe(command=proof_cmd), 2)
    refs()
    # A pre-existing incident without a baseline cannot acquire today's tip.
    ledger.write_text('task=existing\nattempts=1\n')
    reset_status()
    legacy_plan = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                       '--class', 'publishing-blocked', '--detail', 'fixture', '--dry-run'])
    legacy_proof = proof_of(legacy_plan)
    check('legacy repair proof cannot recapture baseline', run(['bash', '-c', legacy_proof]), 2)
    env['MISE_HISTORY_REPAIR_ATASK'] = stub('atask', 'exit 1')
    env['MISE_HISTORY_REPAIR_PGREP'] = env['MISE_HISTORY_WATCHDOG_PGREP']
    env['MISE_HISTORY_REPAIR_SPAWN'] = stub('omp', 'exit 1')
    legacy_attempt = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                          '--class', 'publishing-blocked', '--detail', 'fixture'])
    check('legacy repair cannot start without original baseline', legacy_attempt, 2)
    check('legacy incident alerts once then stays quiet', run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                                                               '--class', 'publishing-blocked', '--detail', 'fixture']), 0)
    if (state / 'repair-publication-baseline').exists():
        failures.append('legacy repair persisted a replacement baseline')
        (state / 'repair-publication-baseline').unlink()
    ledger.unlink(missing_ok=True)
    # A corrupt stored baseline blocks a real repair but still previews.
    (state / 'repair-publication-baseline').write_text('not-a-baseline')
    ledger.write_text('task=existing\nattempts=1\n')
    check('corrupt baseline blocks repair', run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                                                 '--class', 'publishing-blocked', '--detail', 'fixture']), 2)
    check('corrupt baseline alerts once then stays quiet', run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                                                                '--class', 'publishing-blocked', '--detail', 'fixture']), 0)
    corrupt_plan = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                        '--class', 'publishing-blocked', '--detail', 'fixture', '--dry-run'])
    check('corrupt baseline still previews under dry-run', corrupt_plan, 0)
    if baseline_token(corrupt_plan) != 'missing':
        failures.append('corrupt baseline preview did not degrade to a missing baseline')
    (state / 'repair-publication-baseline').unlink(missing_ok=True)
    ledger.unlink(missing_ok=True)
    # Synthetic URL credentials must not be copied into the proof or state.
    credential_plan = observe(changed=lambda h: h['sync'].update(origin='https://fixture:synthetic-password@example.invalid/history'),
                              command=['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                                       '--class', 'publishing-blocked', '--detail', 'fixture', '--dry-run'])
    credential_proof = proof_of(credential_plan)
    credential_baseline = baseline_of(credential_plan)
    assert credential_baseline is not None, 'credential proof baseline is not decodable'
    if 'synthetic-password' in json.dumps(credential_baseline) or 'origin' in credential_baseline or 'synthetic-password' in credential_proof:
        failures.append('emitted proof baseline retains reversible URL credentials')
    # A transport exception must not copy a credential-bearing argv to JSON.
    real_git = shutil.which('git', path=env.get('PATH'))
    assert real_git, 'git executable not found on PATH'
    fake_git = tools / 'git'
    fake_git.write_text('''#!/usr/bin/env python3
import os, sys, time
if 'ls-remote' in sys.argv:
    time.sleep(3)
else:
    os.execv(''' + repr(real_git) + ''', ['git', *sys.argv[1:]])
''')
    fake_git.chmod(0o755)
    timeout_origin = 'https://fixture:synthetic@password@example.invalid/history'
    timeout_result = observe(changed=lambda h: h['sync'].update(origin=timeout_origin))
    check('credential-bearing remote timeout stays inconclusive', timeout_result, 2)
    assert 'synthetic' not in timeout_result.stdout and 'password' not in timeout_result.stdout
    fake_git.unlink()
    # A credential in a non-URL (scp-style) spelling is rejected, not hashed.
    scp_result = observe(command=[str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-snapshot'],
                         changed=lambda h: h['sync'].update(origin='fixture:synthetic-secret@example.invalid:history'))
    check('scp-style credential origin stays inconclusive', scp_result, 2)
    assert 'synthetic-secret' not in scp_result.stdout + scp_result.stderr
    # Closed stdin is inconclusive rather than a conclusive fault or traceback.
    closed_stdin = run([str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-stdin'],
                       preexec_fn=lambda: os.close(0))
    check('closed baseline stdin stays inconclusive', closed_stdin, 2)
    assert 'Traceback' not in closed_stdin.stderr
    reset_status()
    # Existing evidence is normalized without replacing its incident checkpoint.
    # Normal execution persists safe evidence before any task or worker starts.
    credential_origin = 'https://fixture:synthetic-password@example.invalid/history'
    status_path.write_text(json.dumps(dict(history=dict(document['history'], sync=dict(document['history']['sync'], origin=credential_origin)))))
    witness = work / 'before-worker'
    env['MISE_HISTORY_REPAIR_ATASK'] = stub('atask-witness', f'''test -s "{state}/repair-publication-baseline" || exit 23
cp "{state}/repair-publication-baseline" "{witness}"
exit 1''')
    fresh_attempt = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture'])
    assert fresh_attempt.returncode == 1, fresh_attempt.stderr
    persisted = (state / 'repair-publication-baseline').read_text()
    assert witness.read_text() == persisted
    decoded = json.loads(base64.urlsafe_b64decode(persisted))
    assert 'origin' not in decoded and 'origin_digest' in decoded
    assert 'synthetic-password' not in json.dumps(decoded)
    assert decoded['tip'] == middle
    # Normalized evidence needs no status read: a failing producer must not
    # stop a repair whose baseline is already safe.
    control.write_text(json.dumps({'exit': 9, 'raw': ''}))
    ledger.unlink(missing_ok=True)
    steady = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture'])
    assert steady.returncode == 1, f'normalized baseline must reach the worker attempt without a status read: {steady.returncode} {steady.stderr}'
    control.write_text('{}')
    # Legacy credential-bearing baselines normalize through stdin, retaining tip.
    legacy = dict(repo=str(repo), origin=credential_origin, branch='fixture', tip=oldest)
    (state / 'repair-publication-baseline').write_text(base64.urlsafe_b64encode(json.dumps(legacy).encode()).decode())
    ledger.unlink(missing_ok=True)
    control.write_text(json.dumps({'exit': 9, 'raw': ''}))
    legacy_before = (state / 'repair-publication-baseline').read_text()
    transient = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture'])
    check('legacy normalization transient stays quiet', transient, 0)
    assert (state / 'repair-publication-baseline').read_text() == legacy_before
    assert not ledger.exists(), 'transient read must not persist a permanent alert'
    # An interrupted atomic replace must leave the original checkpoint intact.
    control.write_text('{}')
    stub('mv', 'exit 19')
    interrupted = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture'])
    assert interrupted.returncode != 0, interrupted.stdout
    assert (state / 'repair-publication-baseline').read_text() == legacy_before
    assert not list(state.glob('repair-publication-baseline.*'))
    (tools / 'mv').unlink()
    control.write_text('{}')
    legacy_normalized = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture'])
    assert legacy_normalized.returncode == 1, legacy_normalized.stderr
    normalized_legacy = json.loads(base64.urlsafe_b64decode((state / 'repair-publication-baseline').read_text()))
    assert normalized_legacy['tip'] == oldest and 'origin' not in normalized_legacy
    assert normalized_legacy['origin_digest'] == decoded['origin_digest']
    # Credential rotation preserves destination identity, a changed path does not.
    status_path.write_text(json.dumps(dict(history=dict(document['history'], sync=dict(document['history']['sync'], origin='https://fixture:rotated@example.invalid/history')))))
    rotation = run([str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-snapshot', '--baseline-stdin'], input=persisted)
    check('credential rotation keeps destination', rotation, 0)
    assert rotation.stdout.strip() == persisted.strip()
    status_path.write_text(json.dumps(dict(history=dict(document['history'], sync=dict(document['history']['sync'], origin='https://fixture:rotated@example.invalid/other')))))
    check('changed destination remains inconclusive', run([str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-snapshot', '--baseline-stdin'], input=persisted), 2)
    # A legacy baseline that can never match the live destination alerts once.
    reset_status()
    ledger.unlink(missing_ok=True)
    control.write_text('{}')
    mismatched = dict(repo=str(repo), origin=credential_origin, branch='moved', tip=oldest)
    (state / 'repair-publication-baseline').write_text(base64.urlsafe_b64encode(json.dumps(mismatched).encode()).decode())
    repair_cmd = ['bash', str(root / 'bin/dev-profile-mise-history-repair'), '--class', 'publishing-blocked', '--detail', 'fixture']
    check('permanent legacy mismatch alerts', run(repair_cmd), 2)
    assert 'alerted=1' in ledger.read_text()
    check('permanent legacy mismatch deduplicated', run(repair_cmd), 0)
    assert ledger.read_text().count('alerted=1') == 1
    local_path = observe(command=[str(root / 'bin/dev-profile-mise-history-publication'), '--baseline-snapshot'],
                         changed=lambda h: h['sync'].update(origin='/srv/a:b@c/repo'))
    assert 'non-URL spelling' not in local_path.stdout, 'a local path was mistaken for an scp credential'
    (state / 'repair-publication-baseline').unlink()
    reset_status()
    original_baseline = dict(repo=str(repo), origin=str(remote), branch='fixture', tip=middle)
    baseline_path = state / 'repair-publication-baseline'
    baseline_path.write_text(base64.urlsafe_b64encode(json.dumps(original_baseline).encode()).decode())
    refs(local=newest, upstream=newest)
    reset_status()
    preserved_plan = run(['bash', str(root / 'bin/dev-profile-mise-history-repair'),
                          '--class', 'publishing-blocked', '--detail', 'fixture', '--dry-run'])
    preserved_proof = proof_of(preserved_plan)
    normalized = baseline_of(preserved_plan)
    assert normalized is not None, 'preserved proof baseline is not decodable'
    assert normalized['tip'] == middle, 'normalization replaced original checkpoint with current tip'
    assert 'origin' not in normalized and 'origin_digest' in normalized
    check('normalized existing baseline proof', run(['bash', '-c', preserved_proof]), 0)
    baseline_path.unlink()
    for key in ('MISE_HISTORY_REPAIR_ATASK', 'MISE_HISTORY_REPAIR_PGREP', 'MISE_HISTORY_REPAIR_SPAWN'):
        env.pop(key, None)
    refs()
    reset_status()
    # Git repository environment must not redirect scratch objects or grafts.
    foreign = work / 'foreign-objects'
    foreign.mkdir()
    poisoned_index = work / 'foreign-index'
    poisoned = dict(GIT_OBJECT_DIRECTORY=str(foreign), GIT_DIR=str(repo),
                    GIT_WORK_TREE=str(home), GIT_INDEX_FILE=str(poisoned_index),
                    GIT_SHALLOW_FILE=str(work / 'missing-shallow'), GIT_NAMESPACE='foreign',
                    GIT_ALTERNATE_OBJECT_DIRECTORIES=str(foreign),
                    GIT_CONFIG_GLOBAL=str(work / 'foreign-global-config'),
                    GIT_CONFIG_SYSTEM=str(work / 'foreign-system-config'),
                    GIT_TRACE=str(work / 'trace-out'), GIT_TRACE2_EVENT=str(work / 'trace2-out'),
                    GIT_EXEC_PATH=str(work / 'no-such-exec-path'))
    env.update(poisoned)
    check('repository environment isolation', observe(options={'require_clean_git': list(poisoned)}, command=proof_cmd), 0)
    if any(p.is_file() for p in foreign.rglob('*')) or poisoned_index.exists() \
            or (work / 'trace-out').exists() or (work / 'trace2-out').exists():
        failures.append('verifier wrote outside its scratch object store')
    for key in poisoned:
        env.pop(key)
    env['GIT_CONFIG_GLOBAL'] = '/dev/null'
    refs()
    refs(upstream=newest)
    check('remote descendant', observe(command=proof_cmd), 0)
    remote_tree = git('--git-dir', remote, 'mktree')
    remote_only = run(['git', '--git-dir', str(remote), 'commit-tree', remote_tree, '-p', newest], input='remote only\n').stdout.strip()
    assert remote_only
    assert run(['git', '--git-dir', str(repo), 'cat-file', '-e', remote_only]).returncode != 0
    refs(upstream=remote_only)
    check('remote-only descendant requires scratch fetch', observe(command=proof_cmd), 0)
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
    # base64 is imported at the top of the fixture.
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
    for key, value in [('last_error', 'push failed'), ('failing_since', 'yesterday'),
                       ('application_failure', 'failed'), ('validation_error', 'invalid'),
                       ('consecutive_failures', 1), ('declarations_changed', True)]:
        result = observe(changed=lambda h, k=key, v=value: h['sync'].update({k: v}), command=proof_cmd)
        check('sync fault ' + key, result, 1)
        assert json.loads(result.stdout)['classification'] == ('blocked' if key == 'last_error' else 'unresolved'), f'{key}: {result.stdout!r}'
    for key in ('not_applied', 'omitted'):
        result = observe(changed=lambda h, k=key: h.update({k: ['path']}), command=proof_cmd)
        check('capture fault ' + key, result, 1)
        assert json.loads(result.stdout)['classification'] == 'unresolved'
    for limit in ('abc', '', 'nan', 'inf', '0', '-1'):
        env['MISE_HISTORY_WATCHDOG_READ_LIMIT_S'] = limit
        result = observe(command=proof_cmd)
        check('invalid limit ' + limit, result, 2)
        assert json.loads(result.stdout)['classification'] == 'unknown'
    env['MISE_HISTORY_WATCHDOG_READ_LIMIT_S'] = '1'
    check('empty baseline', observe(command=[str(root / 'bin/dev-profile-mise-history-publication'), '--baseline', '']), 2)
    result = observe(changed=lambda h: h['sync'].update(last_error='https://user:credential@example.invalid/repo'), command=proof_cmd)
    assert 'credential' not in result.stdout
    check('disabled executable remote helper', observe(changed=lambda h: h['sync'].update(origin='ext::false'), command=proof_cmd), 2)
    check('concurrent checkpoint', observe({'concurrent': newest, 'repo': str(repo)}, command=proof_cmd), 2)
    refs()
    check('concurrent remote', observe({'remote_change': oldest, 'remote': str(remote)}, command=proof_cmd), 2)
    refs()
    check('second producer failure', observe({'after_error': True}, command=proof_cmd), 2)

    # No incident: the empty baseline argument list must work on a healthy tick.
    import shutil
    shutil.rmtree(state)
    state.mkdir()
    reset_status()
    calls_path = work / 'calls'
    calls_path.write_text('')
    check('healthy watchdog without baseline', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert '--clear' in calls_path.read_text()
    # The final observation sees a checkpoint created by the daily save. It must
    # retain state without creating a new repair just for the publication window.
    reset_status()
    control.write_text(json.dumps({'concurrent': newest, 'repo': str(repo), 'change_at': 3}))
    calls_path.write_text('')
    check('checkpoint after daily checks', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert not calls_path.read_text()
    refs()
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
    assert 'alerted=1' not in ledger.read_text(), 'inconclusive read with valid evidence must not alert'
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
    (state / 'repair-publication-baseline').unlink()
    notifications = work / 'notifications'
    notifications.write_text('')
    for label, token in [('legacy missing baseline', None), ('empty baseline', ''), ('corrupt baseline', 'not-a-baseline')]:
        ledger.write_text('attempts=1\n')
        if token is None:
            (state / 'repair-publication-baseline').unlink(missing_ok=True)
        else:
            (state / 'repair-publication-baseline').write_text(token)
        before_notifications = notifications.read_text()
        check(label + ' watchdog', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
        after_notifications = notifications.read_text()
        assert after_notifications == before_notifications + 'Mise history evidence unavailable Original incident baseline missing or corrupt; no repair started.\n'
        check(label + ' watchdog deduplicated', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
        assert notifications.read_text() == after_notifications
        assert not calls_path.read_text() and ledger.read_text() == 'attempts=1\nalerted=1\n'
        if token is not None:
            assert (state / 'repair-publication-baseline').read_text() == token
        assert rescue.read_text() == 'preserved'
    (state / 'repair-publication-baseline').write_text(baseline_result.stdout.strip())
    refs(local=newest)
    reset_status()
    check('unpublished watchdog backlog', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert '--class publishing-blocked' in calls_path.read_text() and '--clear' not in calls_path.read_text()
    assert (state / 'repair-publication-baseline').read_text() == baseline_result.stdout.strip()
    refs(local=oldest, upstream=oldest)
    calls_path.write_text('')
    reset_status()
    check('lost baseline watchdog', run(['bash', str(root / 'bin/dev-profile-mise-history-watchdog')]), 0)
    assert not calls_path.read_text() and ledger.exists()
    refs()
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

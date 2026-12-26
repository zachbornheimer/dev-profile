---
name: capability-model-step-failure
description: 'Diagnose a capability that dies at its first model step: tool needs naming tools the omp build lacks, a scheduled clone nobody updates, exhausted judge credits, and a lock held by an idle session.'
---

# A capability dies at its model step

Three causes, checked in this order. Each has a distinct symptom, so two minutes of reading the run log tells you which one you have.

## 1. Symptom: `Built-in tools unavailable in this session: <a>, <b>`

The capability declares tools this omp build does not expose. The allowlist for every capability model step comes from a `Needs` object; omp has `Read`, `Glob`, `WebFetch` and no `Grep` or `WebSearch`.

Find every declaration, not just the obvious one:

```sh
rg -n "needs: \{ tools:|Needs = \{ tools:" <repo>/mastra/src
```

Two places matter, and the second is the one people miss because it fails late in the run:

- capability-level: `mastra/src/capability/<name>/<name>.ts` — fails at the first step, right after the gate.
- step-level: e.g. `mastra/src/depupgrade/step_sources.ts` → `SOURCES_NEEDS` — used by the changelog/sources step, so the run passes qualification and dies minutes later.

Fix the declaration, then update the assertion that pins it (grep the test for the old tool list). Never rebuild: `mastra/bin/capability` runs `src` through Bun, so `dist/capability.mjs` is not in the path.

Verify by running the capability against a real input with output to a file, never through a pipe:

```sh
bun bin/capability run <name> --text <input> > /tmp/run.log 2>&1
rg -v '^\s*$|^Working' /tmp/run.log | tail -5
```

Piping to `grep`/`tail` kills the child session with `EPIPE: broken pipe` and you will misread that as a model failure.

## 2. Symptom: hand-run ticks pass, scheduled ticks fail with the same error

The scheduled job runs a different, stale clone. Check what the LaunchAgent actually executes:

```sh
launchctl print gui/$(id -u)/<label> | rg "program|state"
git -C <that checkout> log --oneline -1 && git -C <that checkout> branch --show-current
```

A checkout parked on a merged branch keeps every bug the repository already fixed. `com.zysys.upgrade-bot-prs` did exactly this for weeks. Since capabilities#146 its `scripts/upgrade-bot-prs/tick.sh` fast-forwards a clean tree onto `origin/main` before running (dirty or diverged trees run as they stand and say so; `UPGRADE_BOT_PRS_NO_UPDATE=1` opts out). Any other scheduled job pointed at a clone nobody pulls needs the same guard.

## 3. Symptom: `model step was killed after 300 s` / `450 s`, no tool error

Read the newest omp log before touching code:

```sh
rg -i "402|quota|judgment candidate" "$(ls -t ~/.omp/logs/omp.*.log | head -1)" | tail -5
```

`judgment candidate failed … status 402` plus `judgment: every candidate failed` means credits, not code: the decision models (`openrouter/~typesafe/jev-latest`, `typesafe/jev-1.14`) have no balance, and the runtime retries them until the step cap. The free decision routes need a local Ollama with `jev`, which is usually absent. This is a billing action for the user, not a repair.

## Locks

A tick lock refuses while its recorded pid is alive. An interactive `omp` session that once ran a tick keeps that pid alive for the life of the session, so the schedule can sit blocked for a day. Check the holder before concluding the job is broken:

```sh
cat ~/.config/webmaster/registry-upgrade_dependency.lock   # pid, startedAt, token
ps -p <pid> -o pid,etime,command
```

A lock whose holder is a long-lived interactive session — not a running tick — is stale; remove it before the next calendar slot.
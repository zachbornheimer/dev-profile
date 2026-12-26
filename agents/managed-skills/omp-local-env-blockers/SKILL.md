---
name: omp-local-env-blockers
description: 'Diagnose omp checkout failures caused by the local environment: pushes blocked by a missing origin remote, and session tests failing because SESSIONS_DB_URL puts sessions on SqlSessionStorage.'
---

# omp local environment blockers

Two failures in `~/Developer/Personal/oh-my-pi` come from this machine, not from the diff. Check both before treating a red result as a regression.

## 1. Push blocked: "target origin/main is not a commit here"

The clone has only `fork` (zachbornheimer/oh-my-pi) and `upstream` (can1357/oh-my-pi) remotes. The pre-push hook `foxguard-typescript` diffs against `origin/main` and fails on every push.

Fix without bypassing the hook:

```sh
git remote add origin https://github.com/zachbornheimer/oh-my-pi.git
git fetch origin main:refs/remotes/origin/main
```

Never push with `--no-verify` to get past it.

## 2. Session tests fail only on this machine

The login shell exports `SESSIONS_DB_URL` from `~/.config/dev-env/runtime/omp-session-db-url` (a Neon URL). Every local `bun test` therefore resolves sessions on `SqlSessionStorage`, not `FileSessionStorage`.

`SqlSessionStorage` warms an in-memory index at construction and its `statSync` answers only for paths already indexed, so a session file written after warm-up reads as `ENOENT`. Code that reads a caller-supplied session path through that storage fails locally with "Unable to read the selected session" while passing in CI, where `SESSIONS_DB_URL` is unset.

The fix pattern for that code: try the injected storage, and on `isEnoent` fall back to `new FileSessionStorage()` for that path, so real files and SQL-only rows both read.

## Control test

To decide whether a failing session test is a regression or this environment, swap the suspect source file back to `fork/main`'s version and re-run:

```sh
git checkout fork/main -- path/to/suspect.ts
HK=0 bun test ./path/to/test.ts
git checkout HEAD -- path/to/suspect.ts
```

A pass/fail flip between the two versions is the control: flip = the branch's code is the cause; no flip = environment.

## Related

- Native addon mismatch: a checked-in `pi_natives.darwin-arm64.node` older than `packages/natives` makes `RunTrace`-dependent tests fail until `bun run build:native`. Verify with `bun -e 'console.log(Object.keys(require("./packages/natives/native/pi_natives.darwin-arm64.node")).filter(k=>/RunTrace/.test(k)))'` — an empty list means the rebuild did not land.
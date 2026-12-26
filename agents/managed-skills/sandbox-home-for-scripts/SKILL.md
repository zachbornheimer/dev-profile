---
name: sandbox-home-for-scripts
description: Exercise a script that reads under the home directory against a throwaway tree instead of real user data.
---

# Sandbox HOME for scripts

Use when a script resolves its input from the home directory (`getSessionsDir()`, `~/.omp/...`, `~/.config/...`) and you need to prove behaviour on synthetic inputs — especially refusals and edge cases — without writing into real user data.

## Steps

1. Find the real interpreter, not the mise shim:

   ```bash
   BUN=$(ls ~/.local/share/mise/installs/bun/*/bin/bun | tail -1)
   ```

   `HOME=/tmp/fakehome bun …` fails with mise errors, because the `bun` on PATH is a mise shim that needs the real HOME. Call the installed binary by absolute path.

2. Build the throwaway tree the script expects:

   ```bash
   rm -rf /tmp/guardhome
   mkdir -p /tmp/guardhome/.omp/agent/sessions/proj-a
   printf '%s\n' '{"type":"session","version":3,"id":"s1","timestamp":"2026-11-01T00:00:00.000Z","cwd":"/tmp"}' \
     > /tmp/guardhome/.omp/agent/sessions/proj-a/good.jsonl
   ```

3. Run the real script with `HOME` overridden, using its safe mode first (`--dry-run`) so a passing case proves the walk works before you add the hostile input:

   ```bash
   cd <repo> && HOME=/tmp/guardhome "$BUN" scripts/<name>.ts --dry-run
   ```

4. Add one hostile input, one at a time, and re-run:
   - escaping symlink: `ln -s /etc/passwd /tmp/guardhome/.omp/agent/sessions/proj-a/escape.jsonl`
   - in-bucket symlink (must still pass): `ln -s good.jsonl /tmp/guardhome/.omp/agent/sessions/proj-a/inside-link.jsonl`
   - path traversal name, NUL byte, oversized file.

5. Clean up: `rm -rf /tmp/guardhome`.

## Pitfalls

- **A lexical containment check does not stop a followed symlink.** If the walk uses `followSymlinks: true` (Bun.Glob) the link's own path reads as contained; only `fs.realpath` of the candidate compared against `fs.realpath` of the root catches it. Prove it: if `escape.jsonl` imports a payload measured in `~/.ssh/id_rsa` bytes, the guard is fake.
- `HOME` override also moves `.gitconfig`, caches, and tool state; keep the run read-only (`--dry-run`) so a missing config cannot trigger a write into the sandbox.
- Reported byte counts are a fast tell: a 93-byte session vs a 9.1 KiB "session" is the difference between a real file and `/etc/passwd`.

## Acceptance

Both directions observed in one run pair: the hostile input is refused with a message naming the resolved target, and the benign in-bucket symlink still imports.
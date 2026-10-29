#!/usr/bin/env python3
"""Turn Grok's standalone clones (~/.grok/worktrees/<slug>/subagent-*) into linked
worktrees of their source repo, in place, so `wt step relocate` can move them.

Per clone (metadata only, no checkout, no file copies):
  1. fetch the clone's HEAD, stash, and commits the source lacks into the source repo
     (stash and unique branches land under refs/grok/<id>/...);
  2. create branch grok/<id>/<branch> at the clone's HEAD in the source repo;
  3. `git worktree add --no-checkout` a throwaway worktree, then graft its `.git` file
     onto the clone and `git worktree repair` it, so git owns the admin dir format;
  4. carry the clone's index over (dirty state preserved byte for byte);
  5. move the clone's old `.git` dir to ~/.grok/worktree-gits/<slug>/<name> (never deleted).

Skips and reports: stale/missing source, nested linked worktrees, submodules, in-progress
rebase/merge/cherry-pick/bisect, split index, recently active clones, already linked.

Default is a dry run. Pass --apply to change anything.
"""

import argparse
import glob
import json
import os
import pathlib
import shutil
import subprocess
import sys
import time

# Apple git: the mise git shim adds seconds per call, which dominates over 780 clones.
GIT = "/usr/bin/git"
ROOT = os.path.expanduser("~/.grok/worktrees")
BACKUP = os.path.expanduser("~/.grok/worktree-gits")
BUSY_FILES = (
    "rebase-merge",
    "rebase-apply",
    "MERGE_HEAD",
    "CHERRY_PICK_HEAD",
    "REVERT_HEAD",
    "BISECT_LOG",
)


def git(path, *a, check=False):
    r = subprocess.run(
        [GIT, "-C", path, *a], capture_output=True, text=True, check=False
    )
    if check and r.returncode:
        raise RuntimeError(f"git -C {path} {' '.join(a)}: {r.stderr.strip()}")
    return r.returncode, r.stdout.strip()


def short_id(name):
    u = name.removeprefix("subagent-")
    return u[:8] + "-" + u[-4:]


def plan(d, min_idle):
    name = os.path.basename(d)
    gd = d + "/.git"
    if not os.path.isdir(gd):
        return None, "already linked or not a clone"
    try:
        src = pathlib.Path(gd + "/grok-worktree-source").read_text().strip()
    except OSError:
        return None, "no grok-worktree-source"
    if not os.path.exists(src + "/.git"):
        return None, f"source missing: {src}"
    if os.path.isdir(gd + "/worktrees") and os.listdir(gd + "/worktrees"):
        return None, "has nested linked worktrees"
    # A submodule's git dir lives in .git/modules; adopting the clone would move it out
    # from under the submodule's own .git pointer, so those clones are left alone until
    # modules/ is carried into the worktree admin dir and the pointers are repointed.
    mods = gd + "/modules"
    if os.path.isdir(mods) and os.listdir(mods):
        return None, "has populated submodules"
    if any(os.path.exists(f"{gd}/{f}") for f in BUSY_FILES):
        return None, "operation in progress"
    if glob.glob(gd + "/sharedindex.*"):
        return None, "split index"
    try:
        idle = time.time() - os.path.getmtime(gd + "/index")
    except OSError:
        return None, "no index"
    if idle < min_idle:
        return None, f"active {int(idle)}s ago"
    rc, head = git(d, "rev-parse", "HEAD")
    if rc:
        return None, "no HEAD"
    _, branch = git(d, "branch", "--show-current")
    return {
        "dir": d,
        "name": name,
        "slug": os.path.basename(os.path.dirname(d)),
        "src": src,
        "head": head,
        "branch": branch or "detached",
        "id": short_id(name),
    }, None


def apply(p):
    d, src, id_, name = p["dir"], p["src"], p["id"], p["name"]
    new_branch = f"grok/{id_}/{p['branch']}"
    # 1. objects + stash + unique branches into the source repo
    specs = ["HEAD"]
    if git(d, "rev-parse", "--verify", "--quiet", "refs/stash")[0] == 0:
        specs.append(f"+refs/stash:refs/grok/{id_}/stash")
    _, refs = git(
        d, "for-each-ref", "--format=%(objectname) %(refname:short)", "refs/heads"
    )
    unique = []
    if refs:
        pairs = [l.split(" ", 1) for l in refs.splitlines()]
        chk = subprocess.run(
            [GIT, "-C", src, "cat-file", "--batch-check"],
            input="".join(f"{s}^{{commit}}\n" for s, _ in pairs),
            capture_output=True,
            text=True,
            check=False,
        ).stdout.splitlines()
        unique = [r for (s, r), out in zip(pairs, chk) if out.endswith("missing")]
    specs.extend(f"+refs/heads/{ref}:refs/grok/{id_}/heads/{ref}" for ref in unique)
    git(src, "fetch", "--no-tags", "--quiet", d, *specs, check=True)
    # 2+3. branch + throwaway worktree, graft its .git onto the clone
    if git(src, "show-ref", "--verify", "--quiet", f"refs/heads/{new_branch}")[0] == 0:
        raise RuntimeError(f"branch {new_branch} already exists in {src}")
    tmp = f"/tmp/grok-link-{id_}"
    git(
        src,
        "worktree",
        "add",
        "--no-checkout",
        "-b",
        new_branch,
        tmp,
        p["head"],
        check=True,
    )
    bk = f"{BACKUP}/{p['slug']}"
    os.makedirs(bk, exist_ok=True)
    old = f"{bk}/{name}"
    os.rename(d + "/.git", old)
    try:
        shutil.copy(tmp + "/.git", d + "/.git")
        git(src, "worktree", "repair", d, check=True)
        # 4. carry the index (dirty/staged state) into the new admin dir
        _, admin = git(d, "rev-parse", "--absolute-git-dir", check=True)
        shutil.copy(f"{old}/index", f"{admin}/index")
    except Exception:
        # roll back: restore the original clone .git, drop the half-made worktree
        if os.path.exists(d + "/.git"):
            os.remove(d + "/.git")
        os.rename(old, d + "/.git")
        git(src, "worktree", "remove", "--force", tmp)
        git(src, "worktree", "prune")
        git(src, "branch", "-D", new_branch)
        raise
    shutil.rmtree(tmp, ignore_errors=True)
    return new_branch


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--only", help="substring of clone path; repeatable via comma")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument(
        "--min-idle",
        type=int,
        default=1800,
        help="skip clones whose index changed within N seconds",
    )
    a = ap.parse_args()
    only = a.only.split(",") if a.only else None
    done = skipped = failed = 0
    for d in sorted(glob.glob(ROOT + "/*/subagent-*")):
        if only and not any(o in d for o in only):
            continue
        p, why = plan(d, a.min_idle)
        if not p:
            skipped += 1
            print(json.dumps({"dir": d, "skip": why}), flush=True)
            continue
        if a.limit and done >= a.limit:
            break
        try:
            br = apply(p) if a.apply else f"grok/{p['id']}/{p['branch']}"
            done += 1
            print(
                json.dumps(
                    {"dir": d, "src": p["src"], "branch": br, "applied": a.apply}
                ),
                flush=True,
            )
        except (OSError, RuntimeError, ValueError, KeyError) as e:
            # One clone failing must not abort the sweep; it is reported and counted.
            failed += 1
            print(json.dumps({"dir": d, "error": str(e)}), flush=True)
    print(
        json.dumps(
            {
                "summary": {
                    "converted" if a.apply else "would_convert": done,
                    "skipped": skipped,
                    "failed": failed,
                }
            }
        ),
        flush=True,
    )
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

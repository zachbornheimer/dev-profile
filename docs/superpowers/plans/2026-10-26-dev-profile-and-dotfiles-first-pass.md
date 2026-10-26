# Dev profile and dotfiles first pass Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split the mixed `dev-profile` repo into a public dev profile and a private dotfiles repo, each installed by mise through a `~/.config/mise/conf.d` folder fragment, covering only the obvious items.

**Architecture:** `dev-profile` keeps everything that changes how Zach develops and installs through `conf.d/dev-profile` → `dev-profile/profile/`. The existing private repo `~/Developer/Personal/dotfiles` (today a chezmoi source) is rebuilt as the mise dotfiles repo and installed through `conf.d/dotfiles`. A fresh Mac runs: clone dotfiles, link its fragment, `mise bootstrap`. That bootstrap clones `dev-profile` via `[bootstrap.repos]`. (`mise bootstrap --adopt` is not used in the first pass: without a `.mise-history` marker it treats a repo as a global-config repo and clones it into `~/.config/mise`. It belongs with the sync work in the second pass.) `~/.agents` becomes a real directory whose children are deployed by both fragments with `symlink-each`. Online skills install from source and are pinned in `.skill-lock.json`.

**Tech Stack:** mise 2026.10.19 (`[dotfiles]`, `[bootstrap.*]`, `include`, `task_config.includes`), hk 2.5.0 (Pkl), bash test scripts, git.

**Spec:** `docs/superpowers/specs/2026-10-26-dev-profile-and-dotfiles-design.md`

## Global Constraints

- Every deployed path and every config path names the main checkout `~/Developer/Personal/dev-profile` or `~/Developer/Personal/dotfiles`, never a worktree. Any path containing `.worktrees` is a test failure.
- Tools receive configs explicitly (`--config`, `GITLEAKS_CONFIG`, `HK_CONFIG_DIR`); nothing depends on parent-folder search.
- `include` carries tool pins only. Tasks live in the root config or in file tasks loaded by `task_config.includes`.
- No secret, SSH config, `known_hosts`, agent state, transcript, or test fixture with real paths enters either repo. Secrets come from 1Password at use time.
- Third-party skill folders and vendored files are excluded from every fixer and formatter.
- The live Mac changes only in Task 7, after a timestamped backup under `~/.local/state/dev-profile/backups/`.
- Tasks 1-6 commit only to feature branches: `feat/split-first-pass` in dev-profile and `feat/mise-dotfiles` in dotfiles. Neither `main` changes before Task 7, because every live link on this Mac points at the two main checkouts. Task 7 merges both branches and applies both fragments in one step, after the backup.
- Every command runs through `run_command`. Commits are conventional; stage by path, never `-A`.

## Review Focus

1. A fresh Mac after cloning dotfiles and before `mise bootstrap` clones dev-profile: the dangling `conf.d/dev-profile` link must not break mise commands (Task 1 pins this).
2. A worktree checkout of either repo running `mise dot apply`: live links must still point at the main checkout (Task 2 test).
3. A repo outside `~/Developer/Personal`: no profile tasks, hooks, or env reach it (Task 3 test).
4. A personal file left in `dev-profile` after the split: the public repo must hold none (Task 5 test).
5. A skill reinstall over a locally edited folder: reinstall only folders whose tree hash equals upstream (Task 6 test). An untracked file left in the public repo's working tree counts as a leak (Task 5 test).

---

### Task 1: Prove the fragment mechanism in a scratch home

**Files:**

- Create: `tests/conf-d-fragment.sh`

**Interfaces:**

- Produces: the facts later tasks rely on: deploy entries in a symlinked folder fragment resolve relative sources inside the checkout; behavior when the fragment link dangles.

- [ ] **Step 1: Write the test.** In a `mktemp -d` HOME with `XDG_CONFIG_HOME`, `MISE_DATA_DIR`, `MISE_STATE_DIR` isolated: create a fake checkout with `profile/mise.toml` declaring `"~/.probe" = { source = "../files/probe", mode = "symlink" }`, link it as `~/.config/mise/conf.d/dev-profile`, run `mise dot apply --yes`. Assert `readlink ~/.probe` ends in `files/probe`. Then point the link at a missing path and assert `mise --version` and `mise ls` still exit 0.
- [ ] **Step 2: Run `bash tests/conf-d-fragment.sh`.** Expected: PASS, or a recorded failure that changes the layout (if `../` sources fail, deployed trees move under `profile/`).
- [ ] **Step 3: Commit** `test(profile): prove conf.d folder fragment deploys`.

### Task 2: Dev profile layout: code-root config, languages, hooks

**Files:**

- Create: `profile/mise.toml`, `root/mise.toml`, `languages/<lang>/tools.toml` and `languages/<lang>/hk.pkl` for common, go, python, js, rust, docker, terraform, php, swift, perl; `languages/<lang>/tasks/*` file tasks where a language needs its own.
- Modify: `hk/hk.pkl` (becomes the root that imports `languages/*/hk.pkl`), `config/tools.toml` (removed; pins move into `languages/`).
- Test: `tests/profile-layout.sh`, `tests/no-worktree-paths.sh`

**Interfaces:**

- Produces: `root/mise.toml` linked to `~/Developer/Personal/mise.toml`, with `include = ["~/Developer/Personal/dev-profile/languages/<lang>/tools.toml", …]`, `[env] HK_CONFIG_DIR`, `GITLEAKS_CONFIG`, and the `profile:{setup,fmt,lint,test,build,scan,doctor,ci}` tasks.

- [ ] **Step 1: Write `tests/profile-layout.sh`.** In a scratch HOME with this checkout linked as the fragment and a sample repo under `$HOME/Developer/Personal/sample`: assert `mise tasks ls` lists all eight `profile:*` tasks; `mise ls` shows the go, hk, dprint and gitleaks pins; `HK_FILE=$HK_CONFIG_DIR/config.pkl hk validate` exits 0 with no "does nothing" warning. In `$HOME/elsewhere`: assert no `profile:*` task and no `HK_CONFIG_DIR`.
- [ ] **Step 2: Write `tests/no-worktree-paths.sh`.** Fails if any file under `profile/`, `root/`, `languages/`, `hk/` contains `.worktrees`.
- [ ] **Step 3: Run both; expect FAIL.**
- [ ] **Step 4: Build the layout.** Move pins from `config/tools.toml` into `languages/*/tools.toml` (drop Ruby, .NET, protobuf, kube-linter, kubeconform). Split `hk/hk.pkl` steps by language into `languages/*/hk.pkl`; every step passes its config path explicitly. `profile/mise.toml` holds only `[dotfiles]` entries for the dev pieces below.
- [ ] **Step 5: Run both tests; expect PASS. Run `bash tests/doctor.sh`.**
- [ ] **Step 6: Commit** `feat(profile): code-root config, per-language pins and hooks`.

### Task 3: Dev profile deploys the dev environment

**Files:**

- Modify: `profile/mise.toml`
- Create: `gitconfig` (hook keys only), `nvim/conform.lua` (moved), `shell/wt.zsh` (the `wt switch` cd hook only)
- Test: `tests/profile-deploy.sh`

**Interfaces:**

- Consumes: Task 2 `root/mise.toml`.
- Produces: links for `~/Developer/Personal/mise.toml`, `~/.config/hk/config.pkl`, `~/.config/worktrunk/config.toml`, `~/.config/nvim/lua/zach/plugins/coding/conform.lua`, `~/.local/share/dev-profile/wt.zsh`, `~/.config/git/dev-profile.gitconfig`; `symlink-each` entries under `~/.agents` for the coding rules, enforcement hooks, and the five workflow skills; `[bootstrap.packages] "brew:portless"`; pins for worktrunk, wt-sync, workz. Removes the old single-file `~/.config/mise/conf.d/dev-profile.toml` entry, whose source `config/tools.toml` Task 2 deletes.

- [ ] **Step 1: Write `tests/profile-deploy.sh`.** Scratch HOME, fragment linked, `mise dot apply --yes`; assert every link above resolves into the main checkout path; assert `git -C $HOME/Developer/Personal/sample config --get hook.hk-pre-commit.command` is set and `git -C $HOME/elsewhere config --get hook.hk-pre-commit.command` is empty.
- [ ] **Step 2: Run; expect FAIL.**
- [ ] **Step 3: Add the entries; make `gitconfig` hold only `hook.*` keys.**
- [ ] **Step 4: Run; expect PASS.**
- [ ] **Step 5: Commit** `feat(profile): deploy worktree workflow, conform and hook keys`.

### Task 4: Dotfiles repo on mise

**Files (in `~/Developer/Personal/dotfiles`, new branch via `wt switch --create mise-dotfiles`):**

- Create: `mise.toml` (fragment root), `[bootstrap.repos]` for `dev-profile`, `[bootstrap.packages]` from the non-dev Brewfile, `[bootstrap.macos.launchd.agents]` for each LaunchAgent, `[dotfiles]` for shell, nvim (minus conform), kitty, app configs, home rc files, and `symlink-each` entries under `~/.agents` for personal agent setup and skills.
- Create: `agents/` holding the personal agent tree moved from `dev-profile/agents/`, including `available-skills/` (all skills except the five dev workflow skills) and `.skill-lock.json`. Agent state stays out (gitignored).
- Delete: chezmoi source layout once every entry has a mise equivalent.
- Test: `tests/bootstrap.sh`

**Interfaces:**

- Consumes: Task 3 link targets (dotfiles must not declare any of them).
- Produces: `conf.d/dotfiles` fragment; clone + link + `mise bootstrap` restores this Mac.

- [ ] **Step 1: Write `tests/bootstrap.sh`.** Scratch HOME; clone the dotfiles branch to `$HOME/Developer/Personal/dotfiles`, link it as `~/.config/mise/conf.d/dotfiles`, run `mise bootstrap --yes`; assert `~/.zshrc`, `~/.gitconfig`, `~/.config/kitty`, `~/.config/zed` resolve into the dotfiles checkout; assert `~/Developer/Personal/dev-profile` was cloned; assert `~/.agents` and `~/.agents/skills` are real directories (do not carry the `skills -> available-skills` link) and `~/.agents/skills/mise` resolves into dev-profile while `~/.agents/skills/atask` resolves into dotfiles; assert `~/.gitconfig` includes `~/.config/git/dev-profile.gitconfig` for `gitdir:~/Developer/Personal/`; assert no target is declared by both fragments.
- [ ] **Step 2: Run; expect FAIL.**
- [ ] **Step 3: Build the config; move files from `dev-profile` `home/`, `apps/`, `kitty/`, `vim/`, `nvim/` (minus conform), `shell/zsh` (minus `wt.zsh`), personal `bin/` scripts, the personal `agents/` tree with `.skill-lock.json`, and the LaunchAgent plists from the chezmoi tree.**
- [ ] **Step 3b: Keep fixers off vendored files in this repo too.** The dotfiles repo's hook run reformats whatever it commits (on 2026-10-26 it rewrote 86 markdown and 20 dprint files, including vendored skill docs). Exclude `agents/available-skills/**` and every other vendored tree from fixers here, and add a `tests/bootstrap.sh` assertion that a vendored skill folder's git tree hash still equals its lock hash after a commit.
- [ ] **Step 3c: Handoffs from Tasks 2-3.** The dotfiles bootstrap installs and initialises `rustup` before `mise install` (wt-sync builds with cargo). The dotfiles `~/.zshrc` sources `~/.local/share/dev-profile/wt.zsh`; remove both direct `wt config shell init zsh` evals (`home/zshrc:16` and `shell/shell.zsh:47`). Dotfiles deploys `~/.config/nvim` and `~/.config/git` as real directories with `symlink-each` (or per-item links), never as one directory link, because the dev profile places `conform.lua` and `dev-profile.gitconfig` inside them.
- [ ] **Step 4: Run; expect PASS. Run `gitleaks git` on the branch; expect no findings.**
- [ ] **Step 5: Commit** `feat(dotfiles): restore this Mac with clone, link and mise bootstrap`.

### Task 5: Remove personal files from the public repo

**Files:**

- Move dev-tool configs out of `apps/` before deleting it: `apps/php-cs-fixer`, `apps/ast-grep` and `apps/agent-hooks` go to `config/<name>/`, deployed from `profile/mise.toml` to `~/.config/<name>`, plus every `apps/` or `home/` item Task 4's report classifies as "dev". Formatter, linter and dev-tool configs are dev environment (Zach, 2026-10-26).
- From Task 4's report (`24128e1`): `apps/yamllint` is dev (keep, and replace its tracked `.worktrees` symlink with the real file); bring `config/phpcs.xml` from dotfiles and `home/gdbinit` (debugger config) into dev-profile; classify `apps/zab_ai` by reading it. Dotfiles already took colima, `learn:doctor` and the `~/.agents/bin` PATH; `gofumpt`, `shims.exclude` and `weekly-wt-prune` go to `profile/mise.toml`.
- Delete from `dev-profile`: `home/`, `apps/`, `kitty/`, `vim/`, `more/`, everything in `nvim/` but `conform.lua`, everything in `shell/` but `wt.zsh` (dotfiles holds them), `config/editorconfig` and its `[dotfiles]` entries, personal `agents/` content (keep coding rules, enforcement hooks, `mise`, `worktrunk-index`, `prune-repo-devops`, `testing-practices`, `code-construction`). Untrack `agents/.DS_Store`.
- Retire `config/mise.toml`: move the lint-config links (`~/.config/dprint/dprint.jsonc`, `~/.config/yamllint/config`, `~/.markdownlintrc`, `~/Developer/Personal/{dprint.jsonc,.golangci.yml,deny.toml}`) into `profile/mise.toml`; give each remaining piece (the `colima`/`gofumpt` pins, `shims.exclude` for the git fork-loop, `~/.agents/bin` on PATH, `learn:doctor`, the launchd agent) a home in `profile/mise.toml` or the dotfiles fragment, and list where each went in the commit body.
- `agents/rules/` came from `~/.claude/rules` and names the employer, its internal Perl namespace and its product. Replace those with generic examples (Decision 7, 2026-10-26). `docs/` ships in the public repo, so this plan and the spec follow the same rule: they refer to "the employer's repos", "the work layer" and "an internal Perl namespace". `tests/public-only.sh` fails on the employer's acronym as a whole word, its company and product names, its GitHub organisation and its Perl namespace anywhere in the tracked tree, `docs/` included, with no exemption.
- Modify: `.gitignore`, `README.md`.
- Test: `tests/public-only.sh`

- [ ] **Step 1: Write `tests/public-only.sh`.** Fails if any file exists in the working tree, tracked or untracked (`git ls-files` plus `git ls-files --others`), under `home/`, `apps/`, `kitty/`, `vim/`, `more/`, `agents/hooks/state/`, or is a skill outside the keep list; fails if `config/php-cs-fixer`, `config/ast-grep` or `config/agent-hooks` is missing; fails if `git ls-files` contains any `.DS_Store`; fails on the employer names above; runs `gitleaks dir .` and `betterleaks` and fails on any finding.
- [ ] **Step 2: Run; expect FAIL.**
- [ ] **Step 3: Delete; update README to describe the two repos and the bootstrap order.**
- [ ] **Step 4: Run; expect PASS. Run Tasks 1-3 tests again.**
- [ ] **Step 5: Commit** `refactor(profile): keep only the dev environment`.

### Task 6: Skills from source

**Files:**

- Modify: `agents/available-skills/.skill-lock.json` in the dotfiles checkout (moved there by Task 4). This task works on the checkout only; the live `~/.agents` changes in Task 7.
- Test: `tests/skills-pinned.sh`

- [ ] **Step 1: Write `tests/skills-pinned.sh`.** Asserts the lock lists `frontend-design`, `theme-factory`, `xlsx`, `mastra-factory` and the 11 trailofbits skills; asserts each folder's git tree hash equals its `skillFolderHash`; asserts no lock entry's source is a temp path. claude-seo is out of scope (second pass).
- [ ] **Step 2: Run; expect FAIL.**
- [ ] **Step 3: Install the four from source with the skills installer, only where the current folder's tree hash equals upstream; remove the `clarify-unknown-tool` lock entry. Do not touch any `seo*` folder.**
- [ ] **Step 4: Run; expect PASS.**
- [ ] **Step 5: Commit** `feat(skills): install online skills from source`.

### Task 7: Live cutover on this Mac

- [ ] **Step 0: Preconditions.** Both main checkouts are clean, or each uncommitted change has a decision from Zach. Dotfiles main was committed as `d2842d4` on 2026-10-26. The dev-profile main checkout's edits were carried onto the branch as `ac120b5` (and its later hook edits onto the dotfiles branch); discard them in the main checkout right before the merge, after Step 1 backs them up. Commits made on dev-profile main after the branch point (`96287a9` twin of `5e4d919`; `c4885e2`, whose files the branch deleted and dotfiles `1b75120` carries) conflict as modify/delete: keep the deletion. Check `git diff --name-only $(git merge-base main feat/split-first-pass) main` for any other main-only change to a pruned path.
- [ ] **Step 1: Back up** to `~/.local/state/dev-profile/backups/split-<timestamp>/`: every live target of both fragments (the regular files and real directories listed in dotfiles `docs/cutover-preexisting.md` included), plus everything Step 2 removes or replaces: `~/.editorconfig`, `~/Developer/Personal/.editorconfig`, `~/.config/mise/conf.d/dev-profile.toml`, `~/.config/mise/config.toml` (contents, not just the link), every directory link Step 2 removes, `~/Library/LaunchAgents/*.plist`, `launchctl print-disabled gui/$(id -u)`, and the dev-profile main checkout's `git status --short`, `git diff`, and a tar of its untracked files (`git ls-files --others --exclude-standard -z | tar --null -T - -czf untracked.tgz`). Write a manifest of the backed-up paths; verify every path in it exists in the backup before Step 2 runs.
- [ ] **Step 2: Link** `~/.config/mise/conf.d/dev-profile` and `conf.d/dotfiles`; remove the old single-file `~/.config/mise/conf.d/dev-profile.toml`; remove `~/.editorconfig` and `~/Developer/Personal/.editorconfig`; restore `~/.config/mise/config.toml` to a plain machine-only file before any apply (loading the old one makes apply fail with `conflicting dotfile declarations`); remove every live directory link into the dev-profile main checkout that either fragment now fills per file, at least `~/.config/nvim`, `~/.config/git`, `~/.config/ast-grep` and `~/.config/agent-hooks` (otherwise apply writes into the main checkout; list candidates by resolving each link under `~` and `~/.config` and keeping those into `dev-profile/`); replace the `~/.agents` symlink with a real directory (keeping `hooks/state/`); replace each pre-existing target from `docs/cutover-preexisting.md` (backed up in Step 1); run `mise dot apply --yes`. Then run `mise bootstrap macos launchd-agents apply --yes && mise run dotfiles:launch-agents` back to back, so old and new LaunchAgent labels never run side by side through a long `mise install`.
- [ ] **Step 3: Verify.** `mise dot status` shows every entry applied; `zsh -ic exit` prints nothing; `hk validate` passes in a repo under `~/Developer/Personal`; `readlink` of every target contains no `.worktrees`; `~/.config/opencode/service.json` and `~/.agents/hooks/state/completion-gate-judgments.jsonl` still exist. For each LaunchAgent: `launchctl print gui/$(id -u)/dev.mise.<name> | grep -E '^\s*(state|path|program|runs|last exit code) ='` (always grep: the full output prints the inherited 1Password token), the old label returns 113, its old plist is gone, and the agents disabled before cutover are still disabled. End to end, Zach's original failing command: `d=$(mktemp -d); printf '<?php\necho 1 ;\n' > $d/t.php; dprint fmt $d/t.php` must exit 0 on the live Mac. Also `env -i HOME=$HOME PATH=/usr/bin:/bin ~/.local/share/dev-profile/bin/dev-profile-php-fmt --stdin-path $d/t.php < $d/t.php` must exit 0.
- [ ] **Step 4: Open the dev-profile PR** from a new branch (after merging `origin/main`'s two commits), per the 2026-10-26 decision. The PR branch is one squashed commit on top of `origin/main`, so no intermediate commit carrying employer names is published. `git log -p origin/main..<pr-branch>` must show none of the names.

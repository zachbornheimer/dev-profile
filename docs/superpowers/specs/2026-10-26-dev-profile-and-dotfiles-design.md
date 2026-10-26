# Dev profile and dotfiles: first-pass split

Status: first pass, obvious items only. Questionable items are listed at the end for a second pass.

## Intent

Two things got mixed into one repo. Separate them:

- **Dev profile** (public, `~/Developer/Personal/dev-profile`): everything in Zach's development environment. The test is "does it change how I develop?"
- **Dotfiles** (private, its own repo): everything else that makes this Mac this Mac. Secrets stay in 1Password and are read at use time; neither repo stores them.

Losing the Mac should mean: install Homebrew and mise, run one bootstrap, and both come back.

## Mechanism (decided)

- mise is the only installer. chezmoi and the Pkl generator stay retired.
- Each repo installs through a folder fragment in `~/.config/mise/conf.d/`, symlinked into the repo. Relative `[dotfiles]` sources resolve inside the folder.
- A fresh Mac clones the dotfiles repo, links its fragment, and runs `mise bootstrap`. The dotfiles config declares the dev-profile clone in `[bootstrap.repos]`. `mise bootstrap --adopt` waits for the sync work: without a `.mise-history` marker it treats a repo as a global-config repo and clones it into `~/.config/mise`.
- No editorconfig anywhere. Both live files (`~/.editorconfig`, `~/Developer/Personal/.editorconfig`) and their sources are removed.
- Every path in config is the fixed main checkout (`~/Developer/Personal/dev-profile`), never a worktree. A test fails if any deployed path contains `.worktrees`.
- Tools get configs passed explicitly: the repo's own config wins, the profile's is the fallback. Nothing relies on a tool searching parent folders.

## Dev profile: in (obvious)

| Area                    | What                                                                                                                                                                                                                 |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Toolchain               | Pinned versions, one file per language under `languages/<lang>/`, pulled in by `include` with absolute paths. Universal pins in `languages/common/`.                                                                 |
| Task contract           | `setup`, `fmt`, `lint`, `test`, `build`, `scan`, `doctor`, `ci` as `profile:*` tasks; per-language tasks as file tasks via `task_config.includes`.                                                                   |
| Hooks                   | `hk.pkl` by hand, per-language step modules imported by the root. Always-on checks: secrets, large files, conflicts, no commit to `main`, conventional commits. Vendored third-party files are excluded from fixers. |
| Lint/format configs     | dprint, golangci, deny, yamllint, markdownlint, gitleaks.                                                                                                                                                            |
| Git hook keys           | A profile `gitconfig` holding only hook keys, included from `~/.gitconfig` by `includeIf "gitdir:~/Developer/Personal/"`.                                                                                            |
| Worktree workflow       | worktrunk config and its `wt pr`, `done`, `land` aliases; `wt-sync`; workz; portless (`brew:portless` in `[bootstrap.packages]`); the `dev:*` stack tasks.                                                           |
| Editor                  | nvim's conform (format on save).                                                                                                                                                                                     |
| Shell                   | The hook that lets `wt switch` change directory.                                                                                                                                                                     |
| Agent rules             | `code-standards`, `devops-standards`, per-language rules.                                                                                                                                                            |
| Agent enforcement hooks | Search-scope guard, worktree lifecycle guard, post-edit lint.                                                                                                                                                        |
| Agent workflow skills   | `mise`, `worktrunk-index`, `prune-repo-devops`, `testing-practices`, `code-construction`.                                                                                                                            |
| CI                      | `action.yml` uses the same files a Mac uses. `tests/` holds a sample repo per language.                                                                                                                              |
| Languages kept          | Go (21 repos), Python (10), JS/TS (7), Rust (7), Docker (5), Terraform (2), PHP, Swift, Perl (1 each). Dropped: Ruby, .NET, protobuf.                                                                                |

## Dotfiles: in (obvious)

- Shell prompt, aliases, and the rest of zsh not listed above.
- The rest of nvim, kitty, and app configs: zed, bat, atuin, lazygit, htop, btop, ripgrep, direnv, 1Password, opencode.
- Home rc files: `~/.gitconfig` (identity and aliases), tmux, vim, profile.
- LaunchAgents through `[bootstrap.macos.launchd.agents]`.
- macOS setup scripts; non-dev Homebrew packages through `[bootstrap.packages]`.
- Personal agent setup: `AGENTS.md`, model choices, advisor roster, MCP server lists, personal agents and skills (webmaster, homelab, hermes, pi extensions).
- Agent state stays untracked: hook state, learnings logs, transcripts, test fixtures with real paths.

## Skills: in (obvious)

- Skills from online sources are installed from source and pinned in the lock file, never hand-copied.
- Reinstall now (folder identical to upstream): `frontend-design`, `theme-factory`, `xlsx` (anthropics/skills), `mastra-factory` (mastra-ai/skills).
- The 11 trailofbits skills restored on 2026-10-26 match their lock hashes and are reinstalled from the lock.
- `clarify-unknown-tool` is Zach's own; its dead lock entry (temp-folder source) is removed.

## Second pass (questionable)

1. claude-seo: pin it at `v1.8.1` (the installed version) and decide whether it lives in dotfiles or the dev profile. The local `seo*` files differ from the tag (formatting fixes at least; `seo` by 195 lines), so check each before any reinstall. Its `install.sh` writes to `~/.claude/skills`, so it needs a step that moves the result into `~/.agents`. Upgrade to v2.5.0 as its own step.
2. Agent harness settings files that mix hooks with personal keys: whether mise `merge = true` works on JSON, and how it composes with tracked entries.
3. Skills that differ from every upstream version: `canvas-design`, `seo` (195-line diff from v1.8.1).
4. Low-confidence "no match" skills from batch 2 (web search was down), and possibly derived skills: `design-harness`, `typesafe-skills`.
5. Skill-origin results not yet acted on. Batch 3: `brand-guidelines` (anthropics/skills), `chrome-devtools-axi` (kunchenguid), `hindsight-coding-agent` (vectorize-io/hindsight) match exactly; `cli-output` is Zach's own public `evident-output` repo, one commit behind; `i-have-adhd` is a hand-edited copy of ayghri/i-have-adhd. Batch 4's five exact matches are all claude-seo; the rest are Zach's own. Each needs the folder-hash check before reinstall.
6. Whether `mode = "track"` is honored inside a conf.d folder fragment (scratch-home test).
7. The work layer (the employer's repos, with their own profile) layered on the personal one.
8. Automatic backup and sync of dotfiles through a private history origin.

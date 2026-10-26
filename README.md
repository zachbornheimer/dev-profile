# Dev Profile

This repo is the development environment: everything that changes how code gets written, checked, built and shipped. The files in it are the source. mise links them into place; there is no Pkl render and no chezmoi.

## Two repos

| Repo          | Visibility | Holds                                                                                                                                                           |
| ------------- | ---------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `dev-profile` | public     | Pinned toolchains, hk hook steps, formatter and linter configs, git hook keys, the worktree workflow, agent coding rules, enforcement hooks and workflow skills |
| `dotfiles`    | private    | Shell, editor and app configs, home rc files, LaunchAgents, Homebrew packages, personal agent setup and skills                                                  |

Each repo installs through a folder fragment in `~/.config/mise/conf.d/`:

- `conf.d/dev-profile` links to this repo's `profile/` folder.
- `conf.d/dotfiles` links to the dotfiles repo's fragment folder.

Both fragments deploy with `[dotfiles]` entries whose sources resolve inside the linked folder. Every deployed path names the main checkout at `~/Developer/Personal/dev-profile`, never a worktree.

## Restore a Mac

1. Install Homebrew and mise.
2. Clone the dotfiles repo to `~/Developer/Personal/dotfiles`.
3. Link its fragment: `ln -s ~/Developer/Personal/dotfiles/conf.d/dotfiles ~/.config/mise/conf.d/dotfiles`.
4. Run `mise bootstrap`. It installs the packages, clones this repo to `~/Developer/Personal/dev-profile`, links `conf.d/dev-profile`, and applies both fragments.

Until step 4 clones this repo, `conf.d/dev-profile` is absent and mise commands still work.

## What is here

- `profile/mise.toml`: the fragment. It pins the worktree tools, deploys every file below, and holds the `git` shim exclusion and the weekly worktree-prune LaunchAgent.
- `root/mise.toml`: the code-root config, deployed to `~/Developer/Personal/mise.toml`. It reaches every repo under that folder and nothing else.
- `languages/<lang>/tools.toml` and `hk.pkl`: per-language pins and hook steps. `hk/hk.pkl` is the hook config; hk reads Pkl.
- `config/`: formatter, linter and dev-tool configs: dprint, golangci-lint, cargo-deny, yamllint, markdownlint, gitleaks, perlcritic, perltidy, php-cs-fixer, phpcs, ast-grep, worktrunk and gdb. `dprint.jsonc` and `ast-grep/sgconfig.yml.tera` name a home folder that dprint's exec plugin does not expand (checked) and ast-grep documents no expansion for, so mise renders them as templates (`{{ env.HOME }}`) when it applies the fragment. Worktrunk runs its commands through a shell, so its config uses `$HOME`.
- `bin/`: the `dev-profile-*` scripts, deployed to `~/.local/share/dev-profile/bin`. dprint's exec plugin, the `wt` aliases and the hk steps call them by absolute path.
- `gitconfig`: git hook keys only. The dotfiles `~/.gitconfig` includes it under `~/Developer/Personal`.
- `nvim/conform.lua`: format on save. `shell/wt.zsh`: the hook that lets `wt switch` change directory.
- `agents/rules/`, `agents/hooks/` and `agents/available-skills/`: the coding rules, the search-scope, worktree-lifecycle and post-edit-lint hooks, and the `mise`, `worktrunk-index`, `prune-repo-devops`, `testing-practices` and `code-construction` skills. They deploy into `~/.agents`, which is a real folder both fragments fill.
- `action.yml`: the CI action. It installs the language pins a Mac uses and runs `mise run ci`. Tools only, no hooks.
- `tests/`: a fixture per behavior and a sample repo per language.

## What stays out of this public repo

Anything personal: shell prompt and aliases, app and editor settings beyond conform, SSH keys and config, `known_hosts`, agent state and transcripts, and any name or path that belongs to an employer. `tests/public-only.sh` fails when one appears. Secrets live in 1Password and are read at use time.

## Checks

- `mise run doctor` syntax-checks what this repo installs.
- `mise dot apply --dry-run` shows what would change before you touch live links.
- `bash tests/split-first-pass.sh` runs the split tests and a gitleaks scan of this branch's commits.
- `bash tests/public-only.sh` proves the tree holds only the dev environment.

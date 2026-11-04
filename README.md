# Dev Profile

The files in this repo are the source. mise dot apply links them into place. There is no Pkl render.

Pins are in config/tools.toml. Hook steps are in hk/hk.pkl. CI installs the pins and runs mise run test.

## Fresh machine

After mise is installed, clone this repo to ~/Developer/Personal/dev-profile, then run mise trust and mise run setup in that directory.

setup runs mise dot apply --yes. The shell file linked at ~/.local/share/dev-profile/shell.zsh is what a new shell should source.

## What stays out of this public repo

SSH private keys, home/ssh/config, known_hosts, the opencode password, and agents/hooks/state are gitignored. A clone does not restore them. Automatic pull of tracked files needs a private origin. This repo is not that origin.

## Checks

Run mise run doctor. Run mise dot apply --dry-run before changing live links.

## Source lint routing

`mise run test:lint-routing` exercises the source-owned hk commands with real
ShellCheck, zsh, dprint/StyLua, and yamllint. It does not install files or need a
generated profile. The existing `doctor` script still references the retired
`DEV_PROFILE_OUT`/`profile.pkl` generator contract; these fixtures are independent
of that migration.

`bin/dev-profile-shellcheck-fix` owns shell selection for both top-level hk checks
and pre-push checks. Its default mode applies safe ShellCheck patches; `--check`
blocks on warnings/errors, and `--diff` emits available patches. A shebang takes
precedence over a suffix, including a non-shell shebang. Bash/POSIX-family shells
go to ShellCheck; zsh goes to `zsh -f -n`, never to ShellCheck or script execution.
Checks exclude non-shell files; explicit fix requests reject them before changing
any file. Extensionless shell scripts and filenames containing spaces are covered.

The dprint Lua command uses `bin/dev-profile-lua-format --stdin-path FILE`.
Chezmoi `symlink_` sources (including private/readonly attributes) under a declared
source root contain link destinations, not Lua: their bytes pass through unchanged.
Ordinary Lua still goes to StyLua, including `symlink_*.lua` outside a chezmoi
source root. No Lua language category is disabled.

`bin/dev-profile-hk` selects its shared policy using `HK_CONFIG_DIR` and the
`hk/config.pkl` entrypoint. It preserves `XDG_CONFIG_HOME` and project hk discovery,
so tools retain their global fallback and repository-specific configuration.
In particular, the existing yamllint fallback remains visible without overriding
a repository's stricter rules.
The wrapper resolves its own real path before locating policy, so installing
only that helper as a file symlink works without replacing the entire installed
bin directory. The configuration fixture exercises both direct and file-symlink
invocations with real YAML checks and a project hk override.

## PHP configuration routing

PHP formatting and linting share one configuration selector. Repository PHPCS
configurations receive full PHPCS checks, while WordPress projects retain WPCS.
PHP-CS-Fixer configurations are checked non-destructively with the same rules
used for formatting. Generic PHP uses the shared PHP-CS-Fixer configuration when
present, otherwise explicit PSR12—not the machine's default PHPCS standard.
Missing selected tools fail rather than silently skipping checks. Run
`mise run test:php-routing` to exercise this contract with real PHP tools.

## Secret and large-file inputs

Secret scans discover `.betterleaks.toml`, then `.gitleaks.toml`, at the repository
root instead of depending on the first input file. Explicit CLI and environment
configuration retain precedence. Missing scanners fail closed; redaction and
the scanner's confidence floor remain unchanged.

Full lint checks introduced paths since the merge-base with the remote upstream,
falling back to the matching origin branch or origin HEAD. The hook passes its
existing lockfile exclusions to Git selection rather than relying on hk's
working-copy file list. Committed and staged blobs are checked independently
of their working copies: deleting or shrinking a working copy cannot hide an
oversized queued blob. Untracked additions are included. Standalone
`dev-profile-introduced-files` accepts repeated `--exclude` Git globs and optional
exact candidate paths; without candidates it checks all additions.
An unknown remote baseline fails closed instead of guessing.
Existing remote paths, including already-large modified files and newly
enlarged existing files, retain pre-push's added-only policy; renames introduce
new paths. Git selects inputs and the existing hk size utility owns the threshold
and diagnostics. Pre-push uses its explicit ref range.
Run `mise run test:gate-inputs` for scanner, immutable-blob, and actual full-lint
hook regressions, including untracked/hidden additions and retained lockfile exclusions.

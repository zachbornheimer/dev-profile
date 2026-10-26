---
paths:
  - "**/mise.toml"
  - "**/profile.pkl"
  - "**/hk.pkl"
  - "**/.github/workflows/**"
  - "**/renovate.json"
  - "**/.github/dependabot.yml"
  - "**/.golangci.y*ml"
  - "**/Dockerfile"
  - "**/Dockerfile.*"
  - "*.Dockerfile"
  - "**/justfile"
---

# DevOps Standards

How repositories are configured, checked, built, and tested. It applies to every
repo under a code root: `~/Developer/Personal` and
`~/Developer/Software-Automation-Holdings` alike.

## The Profile Is the Single Source of Truth

Each code root has one **profile**: a typed Pkl profile plus a mise kernel. Two
instances exist:

| Profile       | Checkout                                            | Renders the root for                         |
| ------------- | --------------------------------------------------- | -------------------------------------------- |
| `dev-profile` | `~/Developer/Personal/dev-profile`                  | `~/Developer/Personal` and user-level config |
| `platform`    | `~/Developer/Software-Automation-Holdings/platform` | `~/Developer/Software-Automation-Holdings`   |

Install with:

```bash
mise bootstrap --from <profile repo> --from-dir <checkout>
```

The profile renders three things, and every repo under the root inherits them:

1. **The code-root `mise.toml` overlay.** Tools, env, `[deps.*]` providers, and the
   shared contract tasks.
2. **The hk config and global git hooks.** Git ≥2.54 config hooks run
   `hk run pre-commit --staged` and `hk run pre-push` in every repo. No repo
   installs hooks.
3. **Shared tool configs at the code root** (`.golangci.yml`, `.editorconfig`, …).
   Tools find them by parent-directory lookup.

Edit the profile, never its output. Generated files say so in their header.

**A repo file exists only when it is repo-specific and justified.** "We need to
justify keeping a yaml." A copy of shared config in a repo is a defect: it
silently diverges from the profile.

## Inheritance

- **mise merges parent configs.** A repo's `mise.toml` adds to the root overlay.
  A repo task with the same name as a root task overrides it (verified on mise
  2026.10.3).
- **golangci-lint does not merge.** It uses the first `.golangci.yml` found walking
  up from the analyzed path. A repo copy replaces the shared config entirely.
- **Repo-specific behavior goes in the repo's `mise.toml`.** Override the one task
  that differs. Do not copy the shared config to change one line. Change the
  profile if the need is general.

## The Mise Task Contract

Every repo answers these tasks. The root overlay supplies them; a repo overrides
only what is repo-specific.

| Task              | Purpose                                                         | Max    |
| ----------------- | --------------------------------------------------------------- | ------ |
| `mise run setup`  | Install deps (mise deps providers), verify the env, smoke-check | 5 min  |
| `mise run build`  | Produce the deployable artifact (binary, image, package)        | 10 min |
| `mise run lint`   | Format check + static analysis via the native tools             | 2 min  |
| `mise run test`   | Run all tests                                                   | 5 min  |
| `mise run scan`   | gitleaks on the tree + dependency vulnerability scanning        | 2 min  |
| `mise run doctor` | Verify the repo meets the contract (tasks, pointers, structure) | 30 sec |
| `mise run ci`     | lint + test + scan: the full gate                               | 15 min |

- **CI calls only `mise run ci`.** A check not wired into `ci` does not exist.
- **Mise dispatches, it doesn't reimplement.** Tasks call the ecosystem's native
  tool. They do not reimplement package management, resolution, or caching.
- **Deployment is not a repo concern.** Repos produce artifacts. No deploy task.
- **`setup` must succeed on a clean machine.** If it fails, that is a bug in setup.

### Root tasks dispatch by marker file

Root tasks detect each ecosystem by its marker files and call the native tool. Not
everything is Go.

| Ecosystem | Marker                                 | Native tools                                              |
| --------- | -------------------------------------- | --------------------------------------------------------- |
| Go        | `go.mod` / `go.work` (every module)    | `go build`, `go test`, `golangci-lint`, `govulncheck`     |
| Node      | lockfile picks pnpm / npm / yarn / bun | the package manager's `build` / `test`, `oxlint`, audit   |
| PHP       | `composer.json`                        | `composer`, `phpunit`, `phpcs` (opt-in), `composer audit` |
| Python    | `uv.lock` / `pyproject.toml`           | `uv`, `pytest`, `ruff`, `ty`, `pip-audit`                 |
| .NET      | `*.sln` / `*.csproj`                   | `dotnet build`, `dotnet test`                             |
| Ruby      | `Gemfile`                              | `bundle`, `rspec`, `rubocop`                              |
| Perl      | `cpanfile` / `Makefile.PL`             | `prove`, `perlcritic`                                     |
| OpenTofu  | `*.tf`                                 | `tofu fmt -check`, `tofu validate`, `tflint`              |

`setup` uses mise deps providers (`[deps.<id>] auto = true` for aube/pnpm/npm, uv,
composer, bundler, go) instead of hand-written install steps.

Make is a build tool, never the task runner. Use it only when it is the project's
real build interface.

## Hooks: Commit Fixes, Push Judges

Hooks are global and come from the profile's hk config. No repo carries hook
config.

| Phase  | Runs                           | Behavior                                                                                   |
| ------ | ------------------------------ | ------------------------------------------------------------------------------------------ |
| Save   | editor formatter (dprint)      | Formats                                                                                    |
| Commit | fixers + hygiene, staged files | Fixers rewrite what they safely can and stage it. They never block on what they can't fix. |
| Push   | checks + hygiene               | Semantic lint, types, security. Blocks.                                                    |
| CI     | `mise run ci`                  | The hard gate                                                                              |

The one blocking commit step is gitleaks on staged changes. A leaked secret can't
be un-leaked once pushed.

| Language   | Commit fixer                      | Push check                               |
| ---------- | --------------------------------- | ---------------------------------------- |
| Go         | `goimports`, `go fix`, gofumpt    | `golangci-lint`, `go vet`, `govulncheck` |
| JS/TS      | `oxlint --fix`, dprint            | `oxlint`                                 |
| Python     | `ruff --fix`, ruff format         | `ruff`, `ty`                             |
| PHP        | `phpcbf` (repo phpcs config only) | `phpcs` (repo phpcs config only)         |
| Ruby       | `rubocop -A`                      | `rubocop`                                |
| Perl       | `perltidy`                        | `perlcritic`                             |
| Shell      | `shellharden`, dprint             | `shellcheck`                             |
| Swift      | `swiftlint --fix`, swift-format   | `swiftlint`                              |
| Rust       | rustfmt                           | `cargo check`, `clippy`                  |
| OpenTofu   | `tofu fmt`                        | `tofu fmt -check`                        |
| Dockerfile | dprint                            | `hadolint`                               |
| Markdown   | `markdownlint --fix`, dprint      | `markdownlint`                           |
| YAML       | dprint                            | `yamllint`, `actionlint`                 |

Hygiene (commit and push): merge-conflict markers, private keys, case conflicts,
trailing whitespace, final newline.

Bypassing a hook (`HK=0`, `--no-verify`) only skips local feedback. CI re-runs
everything.

## Formatting

dprint (personal profile) and hk fixers own formatting. Remove per-repo
`.prettierrc`, `.editorconfig` copies, and other formatter configs that dprint or
hk make redundant. Keep a native config only when it carries a repo decision
(e.g. a WordPress repo's `phpcs.xml` selects WPCS).

## Secrets Scanning

gitleaks runs at three points:

1. **Commit:** staged changes. Blocks.
2. **Push:** every commit not yet on a remote.
3. **CI:** the current tree, via `mise run scan`.

## Suppressions Are Forbidden

No inline comment may tell a linter, type checker, or security scanner to skip
code. That covers every tool's form of it, including:

- golangci-lint's inline directive and gosec's `#nosec`
- ruff's inline ignore and the `# type: ignore` comment
- ESLint and oxlint disable comments
- TypeScript's ignore and expect-error comments
- PHPCS ignore comments and `@phpstan-ignore`
- RuboCop disable comments
- ShellCheck `disable=` directives

A false positive is either a real bug or code a static analyzer can't follow.
Code an analyzer can't follow is a maintainability defect. Fix the code.

- The rare unavoidable exception is declared **once, in the profile**, as
  file + rule + ticket. Never inline.
- Config-level exclusions that silence code issues are also forbidden. Shared
  config may exclude only generated files and set pure-style defaults.

## Checks Must Be Able to Fail

No `|| true` on a check. A check that can't fail isn't a check. Advisory behavior
must be explicit and named (e.g. a fixer that documents "exit 1 means issues left
for push"), never a swallowed exit code.

## Automation Is Defined Once

All automatic behavior (merging, dependency PRs, hooks, lint configs) is defined
once in the profile and cascades. Per-repo copies are the defect, not the
behavior.

- **Dependency updates (SAH):** a config-less self-hosted Renovate runner using the
  profile's preset, plus Dependabot security updates via org config.
- **Per-repo `renovate.json` / `dependabot.yml`** need a written justification.
- **CI (SAH):** an org-ruleset required workflow in `platform`. `bin/sah-root`
  rebuilds the root in CI (`$RUNNER_TEMP/sah-root/{platform,<repo>}`), then runs
  `mise run ci` inside the repo. Repos carry no CI caller file. Dev roots and CI
  roots come from the same code, so they cannot drift.

Retired tools and patterns: `~/.agents/available-skills/mise/references/retired.md`.
Remove them on sight.

## `.gitignore` Is an Allowlist

`.gitignore` at the repo root MUST be an **allowlist**. Block everything; allow
what belongs.

```gitignore
# Block everything
*

# Then allow what we want, coarse to fine
!/.gitignore
!/.github/
!/.github/**
!/mise.toml
!/README.md
!/src/
!/src/**
!/tests/
!/tests/**
# ... etc
```

This keeps editor swap files, OS junk, logs, build output, nearby secrets, and
crash dumps from ever being staged. New file types can't leak in silently.

- New repos: adopt immediately.
- Mature greenfield repos (< 6 months old): convert during a setup refresh.
- Legacy repos with irregular structure (tangled polyglot trees, Perl monoliths):
  flag as follow-up. zyins is a legitimate exception until its tree stabilizes.

To commit a new file type, add an explicit `!pattern` line. A repo that truly needs
a denylist documents why in a comment.

## CI Requirements

CI calls `mise run ci`. That is the entire workflow. Branch protection requires it
to pass before merge.

### Branch Protection (Audit-Critical)

Verifiable by M&A audit teams and SOC 2 assessors:

- **Required status checks:** `ci` must pass.
- **Required reviews:** at least 1 approval. Repos with >2 contributors require 2
  on critical paths (auth, payments, data migrations).
- **No force push** to `main`. History is the audit trail.
- **No deletions** of `main`.
- **Signed commits required** (GPG or SSH). Proves provenance.
- **Dismiss stale reviews** when new commits land after approval.
- **Include administrators.** No one bypasses the gate.

### What `doctor` Verifies

`mise run doctor` checks the repo against this contract:

- Every contract task resolves (from the root or the repo)
- `README.md` exists and is non-empty
- `docs/adr/` exists with at least one ADR
- An API repo has its contract (`openapi.yaml` or equivalent)
- `terraform/modules/` structure is correct when `terraform/` exists
- Lockfiles are present and current
- A license file exists
- No unjustified copies of shared config, no inline suppressions

Add structural requirements one at a time.

## Architecture Decision Records (ADRs)

Every repository MUST have `docs/adr/` with at least one ADR:

```text
# NUMBER. TITLE

Date: YYYY-MM-DD

## Status

Accepted | Superseded by [ADR-XXX] | Deprecated

## Context

What is the issue that we're seeing that is motivating this decision?

## Decision

What is the change that we're proposing and/or doing?

## Consequences

What becomes easier or more difficult because of this change?
```

Create ADRs with `adr new "Title of decision"` (adr-tools).

## Dependency Management

- Lockfiles MUST be committed (`go.sum`, `pnpm-lock.yaml`, `composer.lock`,
  `uv.lock`, etc).
- Direct dependencies specify ranges where the ecosystem expects it; lockfiles pin.
- Updates come from the profile-level Renovate runner. Humans review and merge
  (the preset never automerges minor or major).
- `mise run scan` runs dependency vulnerability scanning: `govulncheck`,
  the Node package manager's audit, `composer audit`, `pip-audit`.
- License compliance is checked in `mise run scan`.

### Before Adding a Dependency

- [ ] **Necessary?** If the standard library does it in under 50 lines, don't add it.
- [ ] **Maintained?** Commit within 6 months, responsive to issues, bus factor > 1.
- [ ] **Trusted?** Known author, established in the ecosystem.
- [ ] **License compatible?** MIT, Apache 2.0, BSD, or ISC. No GPL in proprietary
      code without legal review.
- [ ] **Small tree?** 200 transitive deps is 200 supply-chain risks.
- [ ] **Already solved?** One tool per job across the org.

Propose the dependency in the PR description with these answers. CODEOWNERS
requires approval for manifest and lockfile changes.

## Terraform Standards (OpenTofu)

- OpenTofu, not Terraform. `tofu fmt` at commit; `tofu fmt -check`, `tflint`, and a
  security scanner (`checkov` or `tfsec`) in `mise run lint`.
- State in S3 with DynamoDB locking. Never local state.
- A module used by more than one repo MUST move to a shared module in a registry.
- Architecture diagrams are generated on `.tf` changes by infrastructure, not
  per-repo CI.

## API Contracts

Any repo that exposes an API MUST include a machine-readable contract:

- REST: `openapi.yaml`, validated with Spectral
- GraphQL: schema file, validated with graphql-inspector
- Inter-service: Pact contract tests

Client SDKs are generated from contracts, never hand-written. Contract changes
require a version bump.

## Versioning and Changelogs

- Semantic versioning everywhere.
- semantic-release determines versions from conventional commit messages.
- Changelogs are generated, never hand-written.
- The chain: conventional commits (checked by the profile's commit-msg hook) →
  semantic-release → git tag + GitHub release.

## Secrets Management

- No secrets in code. Ever. Enforced by gitleaks at commit, push, and CI.
- Production secrets in AWS Secrets Manager or an equivalent vault.
- CI secrets in GitHub org-level or environment-level secrets.
- Contractor credentials are scoped and time-limited via IAM roles with STS.
- Automate rotation where possible.

## Environment Configuration

Code never contains environment-specific values. External configuration comes from:

1. Environment variables (preferred)
2. Config files whose location is set by an environment variable

The same artifact deploys to every environment. Configuration changes; code
doesn't.

## New Repositories

A new repo under a code root inherits the profile: tools, hooks, contract tasks,
shared configs. It starts with:

1. Branch protection per this document
2. CODEOWNERS (profile owners own `.github/`, `mise.toml`, `terraform/`)
3. An allowlist `.gitignore`
4. `docs/adr/0001-repository-creation.md`
5. A `mise.toml` only if a task must differ from the root

SAH repos are also enrolled in the `platform` CI ruleset.

Archetypes: `api-service`, `wordpress-plugin`, `terraform-infrastructure`,
`frontend-app`, `library`.

## Protection Layers

| Layer              | What it catches                           | Bypassable?                 |
| ------------------ | ----------------------------------------- | --------------------------- |
| Commit hook (hk)   | Format, autofix, staged secrets           | Yes (`HK=0`, `--no-verify`) |
| Push hook (hk)     | Lint, types, unpushed secrets             | Yes                         |
| CI (`mise run ci`) | All of the above + tests + scan + doctor  | No                          |
| CODEOWNERS         | Changes to `mise.toml`, `.github/`, infra | No                          |
| Branch protection  | Merging without CI pass or review         | No                          |

## Ownership: Profile, Infrastructure, Repo

| Concern                                   | Owner                     |
| ----------------------------------------- | ------------------------- |
| Toolchain pins, hooks, lint/format config | Profile                   |
| Contract tasks (defaults)                 | Profile (root overlay)    |
| CI workflow definition                    | Profile                   |
| Dependency update PRs                     | Profile (Renovate runner) |
| Branch protection rules                   | Infrastructure            |
| Deployment, preview environments          | Infrastructure            |
| Secrets provisioning                      | Infrastructure            |
| Monitoring and alerting                   | Infrastructure            |
| Architecture diagram generation           | Infrastructure            |
| What to build and how; task overrides     | Repo                      |
| API contract, ADRs, test coverage         | Repo                      |

## SOC 2 Compliance Mapping

| SOC 2 Criteria      | How This Document Addresses It                                                                               |
| ------------------- | ------------------------------------------------------------------------------------------------------------ |
| Change management   | Conventional commits, PR reviews, branch protection, mainline workflow, audit trail                          |
| Access control      | CODEOWNERS, scoped contractor credentials, secrets management, dependency approval                           |
| Risk assessment     | Dependency vulnerability scanning, security linting, dependency vetting                                      |
| Monitoring          | Generated architecture diagrams and changelogs, alerting with runbooks                                       |
| Logical access      | Environment-based config, no hardcoded credentials, gitleaks enforcement                                     |
| System operations   | Profile-rendered roots and the task contract give reproducible builds and environments; versioned migrations |
| Incident management | Severity classification, response process, post-mortems, on-call                                             |
| Availability        | Feature flags enable rollback without deploy; incident response SLAs                                         |

## Runbook Index

These runbooks MUST exist in `docs/runbooks/`:

- `adding-a-new-repo.md`
- `onboarding-a-contractor.md`
- `updating-the-profile.md` (changing shared lint rules, hooks, tasks, or CI)
- `responding-to-failed-deploys.md`
- `rotating-secrets.md`
- `adding-a-dependency.md`
- `running-database-migrations.md`
- `incident-response.md`
- `managing-feature-flags.md`

## Git Workflow

Mainline development with short-lived feature branches.

- `main` is always deployable. A broken `main` is an incident.
- Branch off `main`, PR back to `main`, merge the same day or next. A branch older
  than 3 days was scoped too big.
- A PR is reviewable in 15 minutes. If not, split it.
- No long-lived `develop`, `staging`, or `release` branches. Environments are a
  deployment concern.
- Unready work ships behind a feature flag, not on a branch.
- Merge commits, not squash, unless the branch history is genuinely messy.
- Delete branches after merge.

**Commit discipline:**

- One logical change per commit.
- Conventional commit format.
- Every commit on `main` passes CI.

## Database Standards

### Migrations

- All schema changes go through migration tooling (`golang-migrate`, Flyway,
  Alembic, or equivalent). Never run SQL by hand against production.
- Migrations live with the code that depends on them.
- Every migration has a rollback. No rollback means it isn't safe to deploy.
- Migrations run automatically during deployment.

### Migration Safety

- **Additive only in production.** Rename or drop in two deploys: first stop using
  the column, then drop it.
- **New columns have defaults or are nullable.** Otherwise large tables lock.
- **Test against production-sized data.** 5ms in dev can be 30 minutes in prod.

### Naming Conventions

- Tables: plural snake_case (`policy_holders`, `insurance_plans`).
- Columns: snake_case (`created_at`, `policy_number`, `is_active`).
- Indexes: `idx_{table}_{columns}` (`idx_policy_holders_state`).
- Foreign keys: `fk_{table}_{referenced_table}`.
- No abbreviations. `med_conds` is a mystery next year; `medical_conditions` isn't.

### Connections

- Connection strings come from environment variables or the secrets manager.
- Configure connection pooling explicitly.

## Incident Response

### Severity Levels

| Severity | Definition                                 | Response Time         | Example                             |
| -------- | ------------------------------------------ | --------------------- | ----------------------------------- |
| SEV-1    | Service down, users impacted, data at risk | Within 15 min         | API returning 500 for all requests  |
| SEV-2    | Degraded service, partial impact           | Within 1 hour         | Pricing slow, some timeouts         |
| SEV-3    | Minor issue, workaround exists             | Within business hours | One product showing incorrect rates |
| SEV-4    | Cosmetic or non-urgent                     | Next sprint           | UI formatting, log noise            |

### Incident Process

1. **Detect.** Alert, user report, or monitoring anomaly.
2. **Acknowledge.** On-call confirms in the designated channel.
3. **Diagnose.** Traces, logs, metrics. Escalate a SEV-1 after 30 minutes.
4. **Mitigate.** Rollback, flag toggle, config change, or hotfix. Mitigation beats
   root-cause analysis.
5. **Resolve.** Verify metrics return to normal.
6. **Post-mortem.** Within 48 hours for SEV-1 and SEV-2. Blameless.

### Post-Mortem Template

```markdown
## Incident: [Title]

**Date:** YYYY-MM-DD
**Severity:** SEV-X
**Duration:** X minutes/hours
**Impact:** [Who was affected and how]

## Timeline

- HH:MM — Alert fired / issue reported
- HH:MM — Acknowledged by [name]
- HH:MM — Root cause identified
- HH:MM — Mitigation applied
- HH:MM — Confirmed resolved

## Root Cause

[What actually broke and why]

## Contributing Factors

[What conditions allowed this to happen]

## Action Items

| Action               | Owner  | Deadline |
| -------------------- | ------ | -------- |
| [Preventive measure] | [Name] | [Date]   |

## Lessons Learned

[What we'll do differently]
```

### On-Call

- Document the rotation, even for a team of one.
- On-call can reach logs, deploy tools, feature flags, and rollback.
- Alerts route to on-call, not to a channel everyone ignores.

## Feature Flags

Incomplete or risky features ship behind flags, not on long-lived branches.

- **Incremental merges.** Work lands on `main` daily, hidden.
- **Rollback without deploy.** Toggle the flag off.
- **Gradual rollout.** One client, then 10%, 50%, everyone.
- **Deploy is decoupled from release.**

Flags can be environment variables or config entries:

```text
FEATURE_NEW_PRICING_ENGINE=false

features:
  new_pricing_engine: false
  enhanced_underwriting: true
```

### Flag Lifecycle

1. **Create** when development starts. Default off.
2. **Develop** behind the flag.
3. **Test** with the flag on in preview environments.
4. **Enable** in production incrementally.
5. **Remove** the flag and the old path once stable. Review any flag older than
   90 days.

### Flag Hygiene

- [ ] Every flag has an owner and a planned removal date.
- [ ] Flags are read in one place, not via scattered `os.Getenv("FEATURE_X")`.
- [ ] A quarterly audit removes fully rolled-out flags.
- [ ] Flag off is always the safe, existing behavior.

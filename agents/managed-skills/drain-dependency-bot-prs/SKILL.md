---
name: drain-dependency-bot-prs
description: Drive every open Renovate/Dependabot pull request to merged across an owner's repositories, including the listing, merge-queue, approval-rule and conflict gotchas.
---

# Drain dependency-bot PRs

Goal shape: every open bot PR is merged or in the merge queue. "Zero open bot PRs" is
transient — Renovate opens the next bump the moment one lands, so the invariant to
report is "nothing mergeable is unqueued", not a zero count.

## 1. Enumerate the truth, not the search index

`gh search prs --owner X --json author` reports GitHub App authors (`app/renovate`,
`app/dependabot`) with `is_bot: false`, so a search-based listing silently reports
zero bot PRs while dozens are open. The search pool is also 30 requests/minute and
shared with every agent on the machine, so it returns empty results under load.

List repositories, then ask each one:

```sh
gh repo list <owner> --limit 2000 --json nameWithOwner,isArchived   # skip archived
gh pr list -R <owner>/<repo> --state open --json number,url,author,isDraft,labels,createdAt
```

Keep `author.is_bot` OR login ending `[bot]` OR login starting `app/`. Drop drafts and
anything labelled `ai:dependencies-checked`.

## 2. Merge through the queue, without a strategy

Repos with a merge queue reject `--squash`:

```
X The merge strategy for main is set by the merge queue. Please drop the --squash flag.
```

Use the bare form for every PR; it enqueues when checks are green and arms auto-merge
when they are not:

```sh
gh pr merge <n> -R <owner>/<repo>
```

Repos without a queue need the strategy: `gh pr merge <n> -R <owner>/<repo> --squash`.
Run the bare form first and re-run failures with `--squash` — the error names which.

Idempotent messages: `is already queued to merge`, `was already merged`.

## 3. Understand what BLOCKED means

Fetch `mergeStateStatus` plus the rollup and compare with the ruleset:

```sh
gh pr view <n> -R <owner>/<repo> --json mergeStateStatus,statusCheckRollup,reviewDecision
gh api /repos/<owner>/<repo>/rules/branches/main
```

- Every required context SUCCESS and still BLOCKED → pending external statuses
  (`renovate/stability-days`, third-party review apps showing `?`). Nothing to fix;
  it clears with time.
- A rule `pull_request` with `require_extra_approval_for_unattributed_changes: true`
  means bot PRs need one human approval. `gh pr review <n> -R <repo> --approve` records
  it, but `reviewDecision` can still read empty while other gates are pending — verify
  with `gh pr view <n> --json reviews`, not `reviewDecision`.
- A required workflow listed by path in the ruleset that never reported also blocks;
  check the rollup for each required workflow's name.

## 4. Conflicts: separate real from recoverable

```sh
gh pr update-branch <n> -R <owner>/<repo>
```

`X Cannot update PR branch due to conflicts` means the merge itself conflicts — a real
rebuild (a dependency tool, or the bot's own rebase). A success clears trivial cases.
Commenting `@dependabot rebase` marks the PR updated but does not guarantee a rebase;
confirm `mergeStateStatus` afterwards.

Renovate rebases conflicted branches on its own schedule (`rebaseWhen: auto`); do not
push to a bot's branch. Script the whole pass in a thread pool (4 workers) and record
per-PR return codes rather than narrating each call.

## Reporting

Report merged / queued / armed counts and the per-category remainder (DIRTY, red
checks, pending statuses). A count that falls then rises is Renovate opening
successors, not a regression.
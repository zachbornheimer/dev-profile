---
name: relay-delegate-from-cli
description: "Delegate a ZYS Linear ticket to the Relay agent from this Mac without the Linear UI: Relay app token, issueUpdate delegateId, and what Linear does next"
---

# Delegate a ZYS ticket to Relay from the CLI

Verified 2026-11-12.

1. Mint the Relay app token: `op read 'op://Zysys/Linear Relay Agent/Client ID'` and `.../Client Secret`, then `POST https://api.linear.app/oauth/token` with `grant_type=client_credentials`, `scope=read,write,app:assignable,app:mentionable`. The `linear.personal_*` Keychain items answer 401; there is no ZYS `LINEAR_API_KEY` on disk.
2. `issueUpdate(id:"ZYS-N", input:{delegateId:"6bbf7985-0a76-4e2e-ba8d-576aa4f5bfa9"})` (Relay's app user id = `viewer.id` under that token).
3. Linear opens the agent session and fires the `created` webhook itself; Relay posts "Relay received this ticket and is starting a machine for it." within seconds. Do not hand-sign a webhook.

Before delegating: give the ticket a `## Repository` section with the GitHub URL (relay-edge `brief.mjs` `repoFor` reads it). Tickets for mise-dot-tracked paths (`~/.omp/agent/tools`, `~/.omp/agent/rules`) carry no repository and publish with `mise dot sync`. Sequence tickets that edit the same file with a `blocks` relation and delegate the second after the first merges.

Gotchas: Linear's query complexity cap is 10000, so read activities per `agentSession(id)`, not nested under `issue`. Calls take 5-30 s each from this Mac. Relay-edge Worker changes need `cd cloudflare/relay-edge && ./deploy.sh` from the Mac after merge; nothing deploys it automatically.

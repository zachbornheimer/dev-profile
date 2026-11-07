---
name: restore-backend-fleet-box
description: Use when ssh to backend.ai.lan.zachandaj.com times out, or the remote fleet box comes back reset (no omp, no ~/.sah-token, no dep-sweep) and OMP_REMOTE=1 or dependency drains stop working.
---

# Restore the backend fleet box

The box (`agent-fleet-backend`, Hetzner, about $1/hr) is on-demand. `vps-idle-reaper.sh` powers it off after 20 idle minutes, and a wake can return a fresh disk: home is empty, `omp` is missing, and every detached job (drains, fleet shards) is gone. Unshipped work on it is lost; pushed PRs survive.

## Detect
- `ssh -o ConnectTimeout=8 backend.ai.lan.zachandaj.com uptime` times out, or `uptime` shows minutes and `which omp` is empty.
- `tailscale status` shows `agent-fleet-backend-1` offline.

## Restore
1. Wake it: `fleet_offload action=status wake=true`.
2. Re-provision: `cd ~/Developer/Personal/dev-env && VPS_FORCE_PROVISION=1 mise run vps:up` (about 10 minutes; run in the background).
3. Verify: `which omp wt gh capability` on the box.
4. Mint and push the SAH token: `bash ~/.local/share/dep-sweep/mint-sah-token.sh | tail -1 | ssh backend 'umask 077; cat > ~/.sah-token'`. `push-token.sh` on the Mac refreshes it every 30 minutes; check that it is still running.
5. Copy `~/.local/share/dep-sweep/drain.py` to the box (`mkdir -p ~/.local/share/dep-sweep/logs` first).
6. Relaunch detached: `DRAIN_TOKEN_CMD='cat $HOME/.sah-token' setsid nohup python3 -u drain.py --lanes 15 --max-attempts 3 --shard 1/2 --owners Software-Automation-Holdings-LLC > drain-sah1-2.out 2>&1 < /dev/null &` (and `2/2`, each with its own `DRAIN_STATE`).
7. Smoke test: `OMP_REMOTE=1 bun bin/capability run make_pr_mergable --input '{"prUrl":"<green PR>","dryRun":true}'` in `capability-replicas/mastra`.

## Facts
- `OMP_REMOTE=1` makes `bin/capability` ssh to the box and run there. It needs `omp` on the box.
- A remote omp fix round that finds a failure outside the code (for example a billing hold) ends `spent` with no commits, which is correct.
- Do not put `sleep` in a `run_command`; it is refused.
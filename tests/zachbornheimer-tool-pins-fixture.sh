#!/usr/bin/env bash
# The seed's `github:zachbornheimer/*` tool entries must track the newest build of
# their own repository's release. A concrete `build-<timestamp>-<sha>` pin freezes the
# tool: mise treats the requested version as satisfied, so `mise up` never advances it
# (the fork entry drifted that way). A missing `minimum_release_age = "0"` is the other
# half: these repositories publish on every push, so mise's default 24h supply-chain
# delay would hide the build that was just promoted. The check fails on either, and
# rejects a concrete pin in a synthetic config so a frozen entry cannot pass silently.
# Usage: zachbornheimer-tool-pins-fixture.sh [checkout]
set -euo pipefail
root="$(cd "${1:-$(dirname "$0")/..}" && pwd -P)"

python3 - "${root}/config/mise.toml" <<'PY'
import pathlib
import sys
import tomllib

BACKEND = "github:zachbornheimer/"


def tracks_newest_build(entry):
    """True when a zachbornheimer tool entry requests `latest` and opens the age gate.

    A scalar entry cannot carry `minimum_release_age`, so it never opens the gate.
    """
    if isinstance(entry, str):
        return False
    return entry.get("version") == "latest" and entry.get("minimum_release_age") == "0"


def untracked_tools(config):
    """The zachbornheimer tool keys in `config` that do not track the newest build."""
    return sorted(
        key
        for key, entry in config.get("tools", {}).items()
        if key.startswith(BACKEND) and not tracks_newest_build(entry)
    )


seed = tomllib.loads(pathlib.Path(sys.argv[1]).read_text())
declared = [key for key in seed.get("tools", {}) if key.startswith(BACKEND)]
assert declared, "config/mise.toml declares no github:zachbornheimer/* tool; the check measured nothing"
frozen = untracked_tools(seed)
assert not frozen, (
    "these zachbornheimer tools pin a concrete build or lose the open age gate, so "
    "`mise up` cannot advance them: " + ", ".join(frozen)
)

# Falsification: the same check rejects each way an entry can freeze, so a fresh
# concrete pin in the seed cannot pass by accident.
for rejected in (
    '[tools]\n"github:zachbornheimer/fork" = { version = "build-20261201-abc1234", version_prefix = "build-", matching = "fork-", minimum_release_age = "0" }',
    '[tools]\n"github:zachbornheimer/fork" = { version = "latest", version_prefix = "build-", matching = "fork-" }',
    '[tools]\n"github:zachbornheimer/fork" = "latest"',
):
    assert untracked_tools(tomllib.loads(rejected)) == ["github:zachbornheimer/fork"], (
        "the check must reject a frozen entry: " + rejected
    )
PY

echo "ok zachbornheimer tool pins"

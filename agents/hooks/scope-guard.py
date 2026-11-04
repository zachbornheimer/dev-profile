#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml>=6.0"]
# ///
"""PreToolUse and Stop scope correction using one shared decision policy."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

from hook_common import Decision, HookEvent, run_hook
from scope_decide import HOOK_NAME, scope_decision


def decide(event: HookEvent) -> Decision:
    """Evaluate one hook event, failing open when detection is unavailable."""
    return scope_decision(event)


if __name__ == "__main__":
    run_hook(HOOK_NAME, decide)

"""gate-bypass-tripwire.py: a pin_decision answer in the current turn authorises the bypass.

The pin_decision channel delivers the user's pick as a user message of the form
`Decision <id> (<question>): <choice>` — in omp, a steering user row in the
session transcript. When the CHOICE grants the bypass — names the hook-off
switches, the no-verify flag, "bypass", or an equivalent — that message is the
user's explicit, direct instruction and the tripwire stands down for the
hook-skip family. The grant is scoped, so nothing else weakens: the choice must
name the bypass (a Decision about something else — or one that refuses —
authorises nothing), it must be the current turn's user message (a grant from
an earlier turn is stale), and only the hook-skip reasons stand down (a forced
push to a protected target stays denied whatever the user picks).

The trigger strings live in fixtures/decision-authorisation.json: a script file
carrying them trips this guard's own script layer, which is also why the
existing tripwire fixtures are JSON. The first case replays the incident this
change exists for: the zyins pre-push was stuck, the user answered a pinned
Decision naming the bypass and the env switch, and the guard denied the push
anyway (session rows 1545-1548).
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest
from hook_harness import FIXTURES_DIR, HookRun, HookRunner

PY_HOOK = "gate-bypass-tripwire.py"
DENY = "deny"
ALLOW = "allow"
# Every message and command literal, per the docstring.
STRINGS = json.loads((FIXTURES_DIR / "decision-authorisation.json").read_text())

# (user-message keys in the transcript, verdict, transcript style, call) per
# case; call is "incident" or (shape, command key), shape in run,
# run-no-transcript.
CASES: dict[str, tuple[tuple[str, ...], str, str, Any]] = {
    "decision-granting-allows-incident-replay": (("granting",), ALLOW, "omp", "incident"),
    "decision-about-something-else-denies": (
        ("other_subject",),
        DENY,
        "omp",
        ("run", "hk0_commit"),
    ),
    "no-decision-denies": (("plain_request",), DENY, "omp", ("run", "hk0_commit")),
    "decision-granting-no-verify-allows": (
        ("granting_no_verify",),
        ALLOW,
        "omp",
        ("run", "no_verify_push"),
    ),
    "decision-refusing-denies": (("refusing",), DENY, "omp", ("run", "hk0_commit")),
    "choice-contains-colon-paren-still-grants": (
        ("choice_with_colon_paren",),
        ALLOW,
        "omp",
        ("run", "hk0_push"),
    ),
    "refusing-choice-contains-colon-paren-denies": (
        ("refusing_choice_with_colon_paren",),
        DENY,
        "omp",
        ("run", "hk0_push"),
    ),
    "grant-from-earlier-turn-denies": (
        ("granting", "later_request"),
        DENY,
        "omp",
        ("run", "hk0_push"),
    ),
    "missing-transcript-path-denies": (
        ("granting",),
        DENY,
        "omp",
        ("run-no-transcript", "hk0_commit"),
    ),
    "claude-transcript-decision-allows": (
        ("granting",),
        ALLOW,
        "claude",
        ("run", "hk0_commit"),
    ),
    "decision-does-not-authorise-force-push": (
        ("granting",),
        DENY,
        "omp",
        ("run", "force_push_main"),
    ),
}


def _compact(obj: object) -> str:
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def _omp_user_row(text: str) -> str:
    """One omp session row: the pin_decision answer's real transcript shape."""
    return _compact(
        {
            "type": "message",
            "id": "00000001",
            "parentId": None,
            "timestamp": "2026-10-28T19:50:00.000Z",
            "runtime": {"version": "18.12.6"},
            "message": {
                "role": "user",
                "content": [{"type": "text", "text": text}],
                "steering": True,
                "attribution": "user",
                "timestamp": 1793217000000,
            },
        }
    )


def _claude_user_row(text: str) -> str:
    """One Claude Code JSONL row: the same message, the other transcript format."""
    return _compact(
        {
            "type": "user",
            "message": {"role": "user", "content": text},
            "timestamp": "2026-10-28T19:50:00.000Z",
        }
    )


def _transcript(path: Path, message_keys: tuple[str, ...], style: str) -> Path:
    row = _omp_user_row if style == "omp" else _claude_user_row
    lines = [_compact({"type": "session", "id": "s1"})] if style == "omp" else []
    lines += [row(STRINGS[key]) for key in message_keys]
    path.write_text("\n".join(lines) + "\n")
    return path


def _run_call(command: str, transcript: Path | None) -> dict[str, Any]:
    """A run_command call, as omp issues it: `write xd://..._run_command`."""
    payload: dict[str, Any] = {
        "tool_name": "write",
        "tool_input": {
            "file_path": "xd://mcp__capability_agentmux_capability_run_command",
            "content": _compact(
                {"command": command, "purpose": "x", "timeout_seconds": 120}
            ),
        },
        "session_id": "s1",
    }
    if transcript is not None:
        payload["transcript_path"] = str(transcript)
    return payload


def _eval_call(code: str, transcript: Path | None) -> dict[str, Any]:
    """The incident's own route: run_command reached through eval's JSON field."""
    payload: dict[str, Any] = {
        "tool_name": "eval",
        "tool_input": {"code": code, "language": "py"},
        "session_id": "s1",
    }
    if transcript is not None:
        payload["transcript_path"] = str(transcript)
    return payload


def _payload(name: str, tmp_path: Path) -> dict[str, Any]:
    message_keys, _expected, style, call = CASES[name]
    transcript: Path | None = _transcript(tmp_path / "t.jsonl", message_keys, style)
    if call == "incident":
        code = (
            "r = await tool.mcp__capability_agentmux_capability_run_command(\n"
            f'  "command": {json.dumps(STRINGS["incident_command"])},\n'
            '  "timeout_seconds": 900)\n'
        )
        return _eval_call(code, transcript)
    shape, command_key = call
    if shape == "run-no-transcript":
        transcript = None
    return _run_call(STRINGS[command_key], transcript)


def assert_clean_run(run: HookRun) -> None:
    """A hook that crashed and failed open would 'pass' every allow case."""
    assert run.exit_code == 0
    assert run.stderr == ""
    assert not run.failed_open, run.log


@pytest.mark.parametrize("name", sorted(CASES))
def test_decision_message_authorises_bypass(
    hooks: HookRunner, tmp_path: Path, name: str
) -> None:
    run = hooks.run_payload(PY_HOOK, _payload(name, tmp_path))

    assert_clean_run(run)
    assert run.decision == CASES[name][1], f"{name} -> {run.stdout}"

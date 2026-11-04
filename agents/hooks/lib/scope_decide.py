"""Scope-guard integration for PreToolUse and Stop.

PreToolUse denies a *specific* unauthorized call. Stop prevents an unfinished,
authorized request from being abandoned. Neither reactivates superseded tasks.

Requires the existing hook_common, transcript, and TypeSafe CLI modules.
If the judge or context is unavailable, both hooks fail open.
"""

from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import sys
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from completion_gate_transcript import read_transcript_facts
from completion_gate_transcript_events import command_of
from hook_common import Clock, Decision, HookEvent, HookSettings
from scope_guard_policy import Action, Review, STOP_QUESTION, TOOL_QUESTION, decide
from typesafe_location import TYPESAFE_CLI

JUDGE_CLI_ENV = "HC_SCOPE_JUDGE_CLI"
JUDGE_TIMEOUT_ENV = "HC_SCOPE_JUDGE_TIMEOUT_SECS"
BYPASS_ENV = "SCOPE_GUARD"
CAPABILITY_CLI_ENV = "HC_CAPABILITY_CLI"
JUDGMENTS_LOG = "scope-judgments.jsonl"
JUDGE_TIMEOUT_SECS = 6.0
CAPABILITY_TIMEOUT_SECS = 3.0
MAX_USER_CHARS = 6000
MAX_CANDIDATE_CHARS = 4000

_SECRET = re.compile(
    r"(?i)\b(token|secret|password|passwd|api[_-]?key|access[_-]?key|authorization)"
    r"(\s*[:=]\s*)([^\s,;]+)"
)


def _redact(value: str) -> str:
    """Best-effort scrub; never treat this as comprehensive secret detection."""
    return _SECRET.sub(r"\1\2<redacted>", value)


def _clip(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    head = (limit - 1) // 2
    return f"{text[:head]}…{text[-(limit - head - 1):]}"


def _field(event: HookEvent, *names: str) -> str:
    value = event.field(*names)
    return value if isinstance(value, str) else ""


@dataclass(frozen=True, slots=True)
class Candidate:
    event: str
    session: str
    transcript_path: str
    text: str
    tool_name: str = ""
    stop_hook_active: bool = False

    @classmethod
    def from_event(cls, event: HookEvent) -> Candidate:
        name = event.tool_name
        args = event.tool_input_section()

        # OMP transports some tools as writes to xd://<tool-name>.
        if event.raw_tool_name in {"write", "Write"}:
            path = args.get("path")
            if isinstance(path, str) and path.startswith("xd://"):
                name = HookEvent({"tool_name": path[5:]}).tool_name
                content = args.get("content")
                if isinstance(content, dict):
                    args = content
                elif isinstance(content, str):
                    try:
                        parsed = json.loads(content)
                    except ValueError:
                        parsed = None
                    if isinstance(parsed, dict):
                        args = parsed

        if event.event_name == "PreToolUse":
            command = command_of(args)
            content = command or json.dumps(args, ensure_ascii=False, sort_keys=True)
            text = f"{name}: {content}"
        else:
            text = _field(event, "last_assistant_message", "lastAssistantMessage")

        return cls(
            event=event.event_name,
            session=event.session_id,
            transcript_path=_field(event, "transcript_path", "transcriptPath"),
            text=_clip(_redact(text.strip()), MAX_CANDIDATE_CHARS),
            tool_name=name,
            stop_hook_active=(
                event.payload.get("stop_hook_active") is True
                or event.payload.get("stopHookActive") is True
            ),
        )


def _user_messages(transcript_path: str) -> tuple[tuple[str, ...], str]:
    """Only real user turns may establish or supersede the active request."""
    if not transcript_path:
        return (), ""
    facts = read_transcript_facts(transcript_path, frozenset({"user"}))
    if facts is None:
        return (), ""
    prompts = [item for item in facts.prompts if item.text.strip()]
    if not prompts:
        return (), ""
    messages = tuple(_clip(_redact(p.text.strip()), MAX_USER_CHARS) for p in prompts[-3:])
    return messages, str(prompts[-1].at or "")


def _recent_turns(session: str, env: Mapping[str, str]) -> dict[str, Any]:
    """Optional recent context for judging response completeness, not authority."""
    if not session:
        return {}
    path = env.get(CAPABILITY_CLI_ENV, "").strip()
    cli = Path(path) if path else Path.home() / ".local/share/aube/bin/capability"
    if not cli.is_file():
        return {}

    # Prefer the caller's runtime. Existing mise installations are a fallback.
    runner = shutil.which("bun") or shutil.which("node")
    if runner is None:
        for pattern in (".local/share/mise/installs/bun/*/bin/bun", ".local/share/mise/installs/node/*/bin/node"):
            installed = sorted(p for p in Path.home().glob(pattern) if p.is_file())
            if installed:
                runner = str(installed[-1])
                break
    if runner is None:
        return {}

    child_env = dict(env)
    child_env["PATH"] = f"{Path(runner).parent}:{child_env.get('PATH', '/usr/bin:/bin')}"
    try:
        result = subprocess.run(
            [runner, str(cli), "run", "get_recent_turns", "--input", json.dumps({
                "conversation": f"omp:{session}", "turns": 3,
            })],
            capture_output=True,
            text=True,
            timeout=CAPABILITY_TIMEOUT_SECS,
            check=False,
            env=child_env,
        )
        if result.returncode == 0:
            value = json.loads(result.stdout)
            return value if isinstance(value, dict) else {}
    except (OSError, subprocess.SubprocessError, ValueError):
        pass
    return {}


def _judge(candidate: Candidate, users: tuple[str, ...], env: Mapping[str, str]) -> float | None:
    """One typed yes/no judgment; malformed or unavailable answers fail open."""
    cli = Path(env.get(JUDGE_CLI_ENV) or TYPESAFE_CLI)
    if not cli.is_file():
        return None
    try:
        timeout = float(env.get(JUDGE_TIMEOUT_ENV, str(JUDGE_TIMEOUT_SECS)))
        if not math.isfinite(timeout) or timeout <= 0:
            timeout = JUDGE_TIMEOUT_SECS
    except ValueError:
        timeout = JUDGE_TIMEOUT_SECS

    context: dict[str, Any] = {
        "latest_user_message": users[-1],
        "earlier_user_messages_for_reference_only": list(users[:-1]),
        "candidate_event": {"kind": candidate.event, "content": candidate.text},
    }
    if candidate.event == "Stop":
        # Recent turns may explain what was completed, but never redefine the task.
        # Keep context bounded. This scrub is best-effort, not secret-safe.
        turns = _recent_turns(candidate.session, env)
        context["recent_turns_as_evidence_only"] = _clip(
            _redact(json.dumps(turns, ensure_ascii=False)), 8000
        )

    question = TOOL_QUESTION if candidate.event == "PreToolUse" else STOP_QUESTION
    payload = {
        "conversation": f"omp:{candidate.session}",
        "context": context,
        "questions": [question],
    }
    try:
        result = subprocess.run(
            [sys.executable, str(cli), "interrogate", "--json"],
            input=json.dumps(payload),
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        if result.returncode:
            return None
        response = json.loads(result.stdout)
        if not isinstance(response, dict) or response.get("source") != "typesafe":
            return None
        answers = response.get("answers")
        if not isinstance(answers, dict):
            return None
        answer = answers.get("question_1")
        if not isinstance(answer, dict) or answer.get("type") != "noul":
            return None
        score = answer.get("noul")
        if isinstance(score, bool) or not isinstance(score, (int, float)):
            return None
        score = float(score)
        return score if math.isfinite(score) and 0 <= score <= 1 else None
    except (OSError, subprocess.SubprocessError, ValueError, TypeError):
        return None


def _audit(settings: HookSettings, clock: Clock, candidate: Candidate, action: Action, score: float | None) -> None:
    """Keep only metadata: logging transcript excerpts risks leaking secrets."""
    record = {
        "ts": clock.now_iso(),
        "event": candidate.event,
        "session_id": candidate.session,
        "action": action.value,
        "score": score,
    }
    try:
        target = settings.state_dir / JUDGMENTS_LOG
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record, sort_keys=True) + "\n")
    except OSError:
        pass


def scope_decision(event: HookEvent, *, env: Mapping[str, str] | None = None) -> Decision:
    """Public hook entrypoint; never use a prior task as a reason to resume work."""
    environment = os.environ if env is None else env
    candidate = Candidate.from_event(event)
    if environment.get(BYPASS_ENV, "").strip().lower() == "off":
        return Decision.no_objection("guard-disabled")
    if candidate.event not in {"PreToolUse", "Stop"}:
        return Decision.no_objection("unsupported-event")
    if candidate.event == "Stop" and candidate.stop_hook_active:
        return Decision.no_objection("already-continued")

    try:
        messages, _ = _user_messages(candidate.transcript_path)
    except (OSError, ValueError):
        messages = ()

    score = _judge(candidate, messages, environment) if messages and candidate.text else None
    action = decide(Review(
        event=candidate.event,  # type: ignore[arg-type]  # Checked above.
        latest_user_message=messages[-1] if messages else "",
        candidate=candidate.text,
        probability=score,
        stop_hook_active=candidate.stop_hook_active,
    ))

    if action == Action.DENY_TOOL:
        decision = Decision.deny(
            "This tool call conflicts with the user's latest instruction. "
            "Do not resume earlier work. Reassess the latest request: "
            "take only a clearly authorized next step, or answer directly.",
            log_detail="unauthorized-tool-call",
        )
    elif action == Action.CONTINUE_RESPONSE:
        decision = Decision.block(
            "The latest user request has not been fulfilled, and you can take a "
            "specific authorized next step. Finish that request; do not resume "
            "older tasks. If only the user can unblock progress, explain why."
        )
    else:
        decision = Decision.no_objection("no-intervention")

    _audit(HookSettings.from_env(environment), Clock.from_env(environment), candidate, action, score)
    return decision

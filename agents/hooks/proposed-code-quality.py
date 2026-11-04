#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.10"
# dependencies = []
# ///
"""proposed-code-quality.py: score an omp edit against the file it changes.

Two catalog rows run this one script, and only under omp (AGENT_HOOKS_HOST=omp):

* tool.before (matcher write|edit): copy each target file's current bytes to a
  snapshot keyed by tool_use_id + path under the hook state dir (a missing file
  is recorded as a new file), and stay silent on stdout. A `write` targets
  tool_input.path; an `edit`'s hashline patch names every touched file in its
  `[<path>#<TAG>]` headers (the ops below them are never parsed). Paths with a
  URL scheme (xd://, agent://, ...) are not files and are dropped here.
* tool.after (matcher write|edit): for each snapshotted path, score
  [snapshot, file now on disk] in ONE assess_code_quality `proposed` call, the
  unified diff prefixed `## Diff` as both versions' impact, then speak or deny
  and delete the snapshot.

Every path resolves against the payload's `cwd`, and both sides log one
hooks.log line per path with its resolved absolute path — a scored line carries
the before/after scores, a skipped line carries its reason — so silence is
distinguishable from not-running. A failed tool call (PostToolUseFailure) drops
its snapshot immediately; anything else that never scores is swept with the
one-hour stale-snapshot sweep.

It speaks (additionalContext, delivered as a developer message after the tool
result) when the edit lowers the file score by at least 0.05 — above jev's
repeat-call noise — or drops a question's compliance to below 0.5 by at least
0.25 on the same question (a question merely crossing 0.5 is noise, not a new
problem); otherwise it stays silent. The message is short: path, score before
-> after, and the questions that dropped, largest drop first, each shown as
before -> after. A new file has no score to lower: it speaks only when its
score is below 0.40.

CODE_QUALITY_HOOK=off turns the hook off for that process tree (the code-quality
bench sets it, so trials measure the agent without this advice and latency).

CODE_QUALITY_HOOK_MODE=deny denies at a drop of CODE_QUALITY_HOOK_MIN_DROP
(default 0.10) with a reason naming the questions that dropped — on omp that is
a PostToolUse decision:"block", which the model reads as feedback because the
write already happened. Every scorer failure (missing key, capability error,
timeout) fails open with a logged reason. The whole run has 15 s.

run_scorer is the only call out of this file, so tests replace it: set
PROPOSED_CODE_QUALITY_SCORER to an executable that reads the proposed JSON on
stdin and prints the capability envelope on stdout.
"""

from __future__ import annotations

import difflib
import hashlib
import json
import os
import pwd
import re
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

import contextlib

from hook_common import Clock, Decision, HookEvent, HookLog, HookSettings, run_hook

HOOK_NAME = "proposed-code-quality"
SNAPSHOT_DIR_NAME = "proposed-code-quality"
SNAPSHOT_MAX_AGE_SECS = 3600  # stale snapshots are swept on every invocation

SPEAK_DROP = 0.05
NEW_FILE_SPEAK_BELOW = 0.40
MIN_DROP_DEFAULT = 0.10
# A question counts as dropped only when its after compliance sits under 0.5
# AND at least 0.25 below the before-file's compliance on the same question:
# per-question compliance swings far more between identical calls than the
# file score, so a question merely crossing 0.5 is noise, not a new problem.
QUESTION_BELOW = 0.5
QUESTION_DROP = 0.25
MAX_FILE_LINES = 1500
SCORER_TIMEOUT_SECS = 13  # 15 s total budget minus key lookup and overhead
FLOAT_EPS = 1e-9

SOURCE_SUFFIXES = {".php", ".vue", ".ts", ".tsx", ".js", ".jsx"}
SKIP_DIR_NAMES = {"tests", "__tests__", "vendor", "node_modules"}
TEST_FILE_RE = re.compile(r"\.(test|spec)\.")
# Headers are `[<path>#<TAG>]` lines in an edit's hashline patch; the ops under
# them are never parsed. The tag shape is not pinned by the tool, only that a
# path holds neither `#` nor `]`.
HASHLINE_HEADER_RE = re.compile(r"(?m)^\[([^\]#]+)#[^\]#\n]+\]")
# omp tool writes also target device paths (xd://..., agent://..., local://...).
# Those are not files: drop them before snapshotting.
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*://")

CAPABILITY_DIR = Path(
    os.environ.get("PROPOSED_CODE_QUALITY_CAPABILITY_DIR")
    or "/Users/zbornheimer/Developer/Personal/.worktrees/capability-replicas-assess-score/mastra"
)
DECISION_MODEL = "typesafe/jev-1.13"


class ScorerError(Exception):
    """The scorer could not answer; the hook must fail open on this."""


def log_line(label: str, detail: str) -> None:
    """One hooks.log line per path, so silence is distinguishable from not-running."""
    HookLog(HOOK_NAME, HookSettings.from_env(), Clock.from_env()).record(label, detail)


# --- scope ---------------------------------------------------------------


def skip_reason(path: str, current: str | None, proposed: str) -> str | None:
    """Why this file must not be scored, or None when it is production source."""
    name = Path(path).name
    suffix = Path(path).suffix.lower()
    if suffix not in SOURCE_SUFFIXES:
        return f"unsupported suffix {suffix or '(none)'}"
    if SKIP_DIR_NAMES & set(Path(path).parts):
        return "non-production directory"
    if TEST_FILE_RE.search(name):
        return "test file"
    if (
        max(
            len(current.splitlines()) if current is not None else 0,
            len(proposed.splitlines()),
        )
        > MAX_FILE_LINES
    ):
        return f"over {MAX_FILE_LINES} lines"
    if current is not None and current == proposed:
        return "unchanged"
    return None


# --- snapshot state ------------------------------------------------------


def snapshot_dir() -> Path:
    return HookSettings.from_env().state_dir / SNAPSHOT_DIR_NAME


def manifest_path(snap_dir: Path, tool_use_id: str) -> Path:
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", tool_use_id)[:40]
    digest = hashlib.sha256(tool_use_id.encode()).hexdigest()[:8]
    return snap_dir / f"{safe}-{digest}.json"


def sweep_stale(snap_dir: Path) -> None:
    """Delete snapshots older than an hour: a tool.after that never came."""
    cutoff = time.time() - SNAPSHOT_MAX_AGE_SECS
    try:
        entries = list(snap_dir.iterdir())
    except OSError:
        return
    for entry in entries:
        try:
            if entry.stat().st_mtime < cutoff:
                entry.unlink()
        except OSError:
            pass


def resolve(path: str, cwd: str) -> Path:
    """A tool-given path as an absolute file path under the payload's cwd."""
    return Path(path) if os.path.isabs(path) else Path(cwd) / path


def target_paths(event: HookEvent) -> list[str]:
    """Every file this edit touches: write's path, or an edit's hashline headers."""
    if event.raw_tool_name.lower() == "write":
        path = event.tool_input("path") or event.tool_input("file_path")
        return [path] if path else []
    seen: list[str] = []
    section = event.tool_input_section()
    candidates = [v for v in section.values() if isinstance(v, str)]
    if not candidates:
        candidates = [event.field("tool_input", "toolInput")]
    for text in candidates:
        for match in HASHLINE_HEADER_RE.finditer(text):
            if match.group(1) not in seen:
                seen.append(match.group(1))
    if seen:
        return seen
    # An edit payload without hashline headers still names one file by path.
    path = event.tool_input("path") or event.tool_input("file_path")
    return [path] if path else []


# --- scorer (the only call out of this file) ------------------------------


def run_scorer(entries: list[dict[str, str]]) -> dict[str, Any]:
    """One assess_code_quality `proposed` call; returns its `output` object.

    Tests replace this via PROPOSED_CODE_QUALITY_SCORER — an executable that
    reads the proposed JSON on stdin and prints the envelope on stdout — so no
    test touches the network.
    """
    payload = json.dumps({"proposed": entries})
    override = os.environ.get("PROPOSED_CODE_QUALITY_SCORER")
    if override:
        # Test seam: a shell script that reads the proposed JSON on stdin and
        # prints the envelope on stdout. It is an operand of the fixed /bin/sh
        # — never command text — and the payload travels on stdin, so neither
        # path bytes nor payload bytes are ever parsed as commands.
        script = Path(override)
        if not script.is_file():
            raise ScorerError(f"PROPOSED_CODE_QUALITY_SCORER is not a file: {override}")
    else:
        script = None
        key = os.environ.get("TYPESAFE_API_KEY") or _keychain_key()
        if not key:
            raise ScorerError("no TYPESAFE_API_KEY in env or keychain")
    try:
        if script is not None:
            done = subprocess.run(
                ["/bin/sh", os.fspath(script)],
                input=payload,
                capture_output=True,
                text=True,
                timeout=SCORER_TIMEOUT_SECS,
                check=False,
            )
        else:
            done = subprocess.run(
                [
                    "bin/capability",
                    "run",
                    "assess_code_quality",
                    "--fresh",
                    "--json",
                    payload,
                ],
                input="",
                capture_output=True,
                text=True,
                cwd=os.fspath(CAPABILITY_DIR),
                env={
                    **os.environ,
                    "TYPESAFE_API_KEY": key,
                    "AGENTMUX_DECISION_MODEL": DECISION_MODEL,
                },
                timeout=SCORER_TIMEOUT_SECS,
                check=False,
            )
    except subprocess.TimeoutExpired as exc:
        raise ScorerError(f"scorer timed out after {SCORER_TIMEOUT_SECS}s") from exc
    except OSError as exc:
        raise ScorerError(f"scorer did not start: {exc}") from exc
    if done.returncode != 0:
        raise ScorerError(f"scorer exit {done.returncode}: {done.stderr.strip()[:200]}")
    try:
        envelope = json.loads(done.stdout)
    except ValueError as exc:
        raise ScorerError("scorer printed non-JSON") from exc
    output = envelope.get("output", envelope)
    if not isinstance(output, dict) or not isinstance(output.get("files"), list):
        raise ScorerError("scorer envelope missing output.files")
    return output


def _keychain_key() -> str:
    # The account name comes from the real uid, not $USER: no environment value
    # reaches this argv, and it runs exec'd directly, never through a shell.
    try:
        account = pwd.getpwuid(os.getuid()).pw_name
        done = subprocess.run(
            [
                "security",
                "find-generic-password",
                "-a",
                account,
                "-s",
                "typesafe-api-key",
                "-w",
            ],
            capture_output=True,
            text=True,
            timeout=2,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return done.stdout.strip() if done.returncode == 0 else ""


# --- verdicts ------------------------------------------------------------


def pick_findings(
    before: dict[str, Any] | None, after: dict[str, Any]
) -> list[dict[str, Any]]:
    """The three findings that are new or lowest: new (newest problems) first."""
    after_findings = after.get("findings") or []
    before_fields = {f.get("field") for f in (before or {}).get("findings") or []}
    new = [f for f in after_findings if f.get("field") not in before_fields]
    old = [f for f in after_findings if f.get("field") in before_fields]
    new.sort(key=lambda f: f.get("compliance", 1.0))
    old.sort(key=lambda f: f.get("compliance", 1.0))
    return (new + old)[:3]


def dropped_questions(
    before: dict[str, Any], after: dict[str, Any]
) -> list[tuple[str, float, float]]:
    """Questions that count as dropped on the same question, largest drop first.

    A question qualifies only when its after compliance is under 0.5 and at
    least 0.25 below the before-file's compliance — a question crossing 0.5 on
    its own is jev noise. Returns (name, before, after) rows.
    """
    rows = []
    before_answers = before.get("answers") or {}
    for name, answer in (after.get("answers") or {}).items():
        old = before_answers.get(name)
        if isinstance(old, dict) and isinstance(answer, dict):
            b = old.get("compliance", 0.0)
            a = answer.get("compliance", 0.0)
            if a < QUESTION_BELOW and b + FLOAT_EPS >= a + QUESTION_DROP:
                rows.append((b - a, name, b, a))
    rows.sort(reverse=True)
    return [(name, b, a) for _drop, name, b, a in rows[:5]]


def format_findings(findings: list[dict[str, Any]]) -> str:
    return ", ".join(
        f"{f.get('field')} ({f.get('compliance', 0.0):.2f})" for f in findings
    )


# --- stages --------------------------------------------------------------


def snapshot_stage(event: HookEvent, snap_dir: Path) -> Decision | None:
    tool_use_id = event.field("tool_use_id", "toolUseId")
    if not tool_use_id:
        return Decision.no_objection("skip: no tool_use_id", "skip")
    paths = target_paths(event)
    if not paths:
        return Decision.no_objection(
            "unsupported: no hashline headers and no path in edit payload",
            "unsupported",
        )
    cwd = event.field("cwd", "cwd") or os.getcwd()
    manifest: dict[str, Any] = {"tool_use_id": tool_use_id, "paths": {}}
    for path in paths:
        if SCHEME_RE.match(path):
            log_line("skip", f"{path} non-file path (URL scheme)")
            continue
        target = resolve(path, cwd)
        try:
            source = target.read_text(encoding="utf-8", errors="replace")
            manifest["paths"][path] = {"existed": True, "source": source}
            log_line("snapshot", f"{tool_use_id} {target} existing")
        except OSError:
            manifest["paths"][path] = {"existed": False, "source": None}
            log_line("snapshot", f"{tool_use_id} {target} new")
    if not manifest["paths"]:
        return None
    snap_dir.mkdir(parents=True, exist_ok=True)
    manifest_path(snap_dir, tool_use_id).write_text(
        json.dumps(manifest), encoding="utf-8"
    )
    return None


def score_stage(event: HookEvent, snap_dir: Path) -> Decision | None:
    tool_use_id = event.field("tool_use_id", "toolUseId")
    stored = manifest_path(snap_dir, tool_use_id) if tool_use_id else None
    if not stored or not stored.exists():
        return Decision.no_objection("skip: no snapshot for this tool call", "skip")
    try:
        return _score_manifest(event, json.loads(stored.read_text(encoding="utf-8")))
    finally:
        with contextlib.suppress(OSError):
            stored.unlink()


def _score_manifest(event: HookEvent, manifest: dict[str, Any]) -> Decision | None:
    cwd = event.field("cwd", "cwd") or os.getcwd()
    entries: list[dict[str, str]] = []
    plans: list[dict[str, Any]] = []
    for path, snap in manifest.get("paths", {}).items():
        current = snap.get("source") if snap.get("existed") else None
        target = resolve(path, cwd)
        shown = str(target)
        try:
            proposed = target.read_text(encoding="utf-8", errors="replace")
        except OSError:
            log_line("skip", f"{shown} gone after edit")
            continue
        reason = skip_reason(path, current, proposed)
        if reason:
            log_line("skip", f"{shown} {reason}")
            continue
        impact = "## Diff\n" + "".join(
            difflib.unified_diff(
                (current or "").splitlines(keepends=True),
                proposed.splitlines(keepends=True),
                fromfile=f"current/{path}",
                tofile=f"proposed/{path}",
            )
        )
        cur_index = len(entries) if current is not None else None
        if current is not None:
            entries.append({"path": path, "source": current, "impact": impact})
        new_index = len(entries)
        entries.append({"path": path, "source": proposed, "impact": impact})
        plans.append({"path": path, "shown": shown, "cur": cur_index, "new": new_index})

    if not entries:
        return None

    output = run_scorer(entries)
    files = output["files"]
    if len(files) != len(entries):
        raise ScorerError(
            f"scorer returned {len(files)} file(s) for {len(entries)} entr(y|ies)"
        )

    lines: list[str] = []
    block_lines: list[str] = []
    deny_mode = os.environ.get("CODE_QUALITY_HOOK_MODE") == "deny"
    min_drop = _env_float("CODE_QUALITY_HOOK_MIN_DROP", MIN_DROP_DEFAULT)

    for plan in plans:
        after = files[plan["new"]]
        if plan["cur"] is None:
            score = after.get("score") or 0.0
            if score < NEW_FILE_SPEAK_BELOW:
                line = (
                    f"{plan['shown']} new file score {score:.2f} (< {NEW_FILE_SPEAK_BELOW:.2f}); "
                    f"findings: {format_findings(pick_findings(None, after))}"
                )
                lines.append(line)
                log_line("advice", line)
            else:
                log_line("no_objection", f"{plan['shown']} new file {score:.2f}")
            continue
        before = files[plan["cur"]]
        before_score = before.get("score") or 0.0
        after_score = after.get("score") or 0.0
        drop = before_score - after_score
        dropped = dropped_questions(before, after)
        if deny_mode and drop + FLOAT_EPS >= min_drop:
            names = (
                ", ".join(f"{n} ({b:.2f} -> {a:.2f})" for n, b, a in dropped)
                or "none measured"
            )
            line = (
                f"{plan['shown']} score {before_score:.2f} -> {after_score:.2f} "
                f"(drop {drop:.2f} >= {min_drop:.2f}); questions that dropped: {names}"
            )
            block_lines.append(line)
            log_line("block", line)
        elif drop + FLOAT_EPS >= SPEAK_DROP or dropped:
            tail = (
                "; dropped: "
                + ", ".join(f"{n} ({b:.2f} -> {a:.2f})" for n, b, a in dropped)
                if dropped
                else ""
            )
            line = f"{plan['shown']} score {before_score:.2f} -> {after_score:.2f} (drop {drop:.2f}){tail}"
            lines.append(line)
            log_line("advice", line)
        else:
            log_line(
                "no_objection",
                f"{plan['shown']} {before_score:.2f} -> {after_score:.2f} (drop {drop:.2f})",
            )

    if block_lines:
        return Decision.block(" | ".join(block_lines))
    if lines:
        return Decision.context(
            "\n".join(lines),
            "PostToolUse",
            "advice",
            log_detail=f"advice: {len(lines)} file(s)",
        )
    return None


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ[name])
    except (KeyError, ValueError):
        return default


# --- entry ---------------------------------------------------------------


def decide(event: HookEvent) -> Decision | None:
    if os.environ.get("AGENT_HOOKS_HOST") != "omp":
        return None
    if os.environ.get("CODE_QUALITY_HOOK") == "off":
        return None
    if event.raw_tool_name.lower() not in ("write", "edit"):
        return None
    snap_dir = snapshot_dir()
    sweep_stale(snap_dir)
    name = event.event_name
    if name in ("PreToolUse", "tool.before"):
        return snapshot_stage(event, snap_dir)
    if name in ("PostToolUse", "tool.after"):
        return score_stage(event, snap_dir)
    # A failed write is the only non-scored event that ends the edit's story:
    # drop its snapshot now instead of waiting for the sweep. Anything else is
    # not ours to consume — leave the snapshot for its own tool.after.
    if "failure" in name.lower():
        tool_use_id = event.field("tool_use_id", "toolUseId")
        stored = manifest_path(snap_dir, tool_use_id) if tool_use_id else None
        if stored and stored.exists():
            with contextlib.suppress(OSError):
                stored.unlink()
            return Decision.no_objection(
                f"skip: tool call failed ({name}), snapshot dropped", "skip"
            )
    return Decision.no_objection(f"skip: event {name or '(none)'} not scored", "skip")


if __name__ == "__main__":
    run_hook(HOOK_NAME, decide)

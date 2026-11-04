"""Behavior of proposed-code-quality.py: snapshot on tool.before, score on tool.after.

The scorer seam (PROPOSED_CODE_QUALITY_SCORER) points at a fake that records the
proposed JSON and prints a canned envelope, so no test touches the network.
"""

from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Any

from hook_harness import HookRunner, Payload

HOOK = "proposed-code-quality.py"

FAKE_SCORER = """#!/bin/sh
if [ -n "$FAKE_SCORER_RECORD" ]; then cat > "$FAKE_SCORER_RECORD"; else cat > /dev/null; fi
if [ -n "$FAKE_SCORER_RESPONSE" ]; then cat "$FAKE_SCORER_RESPONSE"; fi
exit "${FAKE_SCORER_EXIT:-0}"
"""


def answer(compliance: float, applicable: float = 1.0) -> dict[str, Any]:
    return {"type": "choice", "applicable": applicable, "compliance": compliance}


def finding(field: str, compliance: float, applicable: float = 0.9) -> dict[str, Any]:
    return {"field": field, "applicable": applicable, "compliance": compliance}


def envelope(*files: dict[str, Any]) -> dict[str, Any]:
    scores = [f.get("score") or 0.0 for f in files]
    return {
        "output": {
            "score": sum(scores) / len(scores) if scores else 0.0,
            "files": list(files),
        }
    }


def file_result(path: str, score: float, **kw: Any) -> dict[str, Any]:
    return {
        "path": path,
        "score": score,
        "answers": kw.get("answers", {}),
        "findings": kw.get("findings", []),
    }


class Pcq:
    """One hook under test: a scratch project, a fake scorer, one shared state dir."""

    def __init__(self, tmp_path: Path, **env: str) -> None:
        self.project = tmp_path / "proj"
        self.project.mkdir(parents=True, exist_ok=True)
        fake = tmp_path / "fake-scorer.sh"
        fake.write_text(FAKE_SCORER)
        self.record = tmp_path / "recorded.json"
        self.response = tmp_path / "response.json"
        base = {
            "AGENT_HOOKS_HOST": "omp",
            "PROPOSED_CODE_QUALITY_SCORER": str(fake),
            "FAKE_SCORER_RECORD": str(self.record),
            "FAKE_SCORER_RESPONSE": str(self.response),
        }
        base.update(env)
        runner = HookRunner(state_root=tmp_path / "state")
        self.session = runner.session("pcq", env=base)

    def respond(self, *files: dict[str, Any]) -> None:
        self.response.write_text(json.dumps(envelope(*files)))

    def recorded(self) -> dict[str, Any]:
        return json.loads(self.record.read_text())

    def scorer_called(self) -> bool:
        return self.record.exists()

    def write(self, rel: str, text: str) -> Path:
        target = self.project / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
        return target

    def run(self, payload: Payload, **env: str):
        return self.session.run_payload(HOOK, payload, env=env)

    def before(
        self, tool_use_id: str, tool_input: dict[str, Any], tool_name: str = "write"
    ):
        return self.run(
            {
                "session_id": "s",
                "cwd": str(self.project),
                "hook_event_name": "PreToolUse",
                "tool_name": tool_name,
                "tool_use_id": tool_use_id,
                "tool_input": tool_input,
            }
        )

    def after(
        self, tool_use_id: str, tool_input: dict[str, Any], tool_name: str = "write"
    ):
        return self.run(
            {
                "session_id": "s",
                "cwd": str(self.project),
                "hook_event_name": "PostToolUse",
                "tool_name": tool_name,
                "tool_use_id": tool_use_id,
                "tool_input": tool_input,
                "tool_response": "ok",
            }
        )

    def snapshot_files(self) -> list[Path]:
        snap = self.session.state_dir / "proposed-code-quality"
        return sorted(snap.glob("*.json")) if snap.exists() else []


# --- snapshot stage (tool.before) -----------------------------------------


def test_write_snapshots_current_bytes_and_stays_silent(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "<?php\n$a = 1;\n")

    run = pcq.before("tu1", {"path": "src/A.php", "content": "<?php\n$a = 2;\n"})

    assert run.output is None
    assert f"tu1 {pcq.project / 'src/A.php'} existing" in run.log
    manifest = json.loads(pcq.snapshot_files()[0].read_text())
    assert manifest["paths"]["src/A.php"] == {
        "existed": True,
        "source": "<?php\n$a = 1;\n",
    }


def test_write_to_missing_file_records_new_file(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)

    pcq.before("tu1", {"path": "src/New.php", "content": "<?php\nnew\n"})

    manifest = json.loads(pcq.snapshot_files()[0].read_text())
    assert manifest["paths"]["src/New.php"] == {"existed": False, "source": None}


def test_edit_snapshots_every_file_named_by_a_hashline_header(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.write("src/B.php", "B-old\n")

    pcq.before(
        "tu1",
        {
            "input": "[src/A.php#1a2b]\n- A-old\n+ A-new\n[src/B.php#3c4d]\n- B-old\n+ B-new\n"
        },
        tool_name="edit",
    )

    manifest = json.loads(pcq.snapshot_files()[0].read_text())
    assert manifest["paths"] == {
        "src/A.php": {"existed": True, "source": "A-old\n"},
        "src/B.php": {"existed": True, "source": "B-old\n"},
    }


def test_edit_with_no_headers_and_no_path_is_unsupported(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)

    run = pcq.before("tu1", {"old_string": "x", "new_string": "y"}, tool_name="edit")

    assert run.output is None
    assert "unsupported: no hashline headers and no path" in run.log
    assert pcq.snapshot_files() == []


def test_edit_falls_back_to_path_when_no_headers(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")

    pcq.before(
        "tu1",
        {"path": "src/A.php", "old_string": "A-old", "new_string": "A-new"},
        tool_name="edit",
    )

    manifest = json.loads(pcq.snapshot_files()[0].read_text())
    assert list(manifest["paths"]) == ["src/A.php"]


def test_non_omp_host_is_ignored(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path, AGENT_HOOKS_HOST="claude-code")
    pcq.write("src/A.php", "A\n")

    run = pcq.before("tu1", {"path": "src/A.php", "content": "B\n"})

    assert run.output is None
    assert run.log == ""
    assert pcq.snapshot_files() == []


def test_url_scheme_paths_are_never_snapshotted(tmp_path: Path) -> None:
    """omp `write` also targets device paths (xd://, agent://, ...): not files."""
    pcq = Pcq(tmp_path)

    run = pcq.before(
        "tu1",
        {
            "path": "xd://mcp__capability_agentmux_capability_run_command",
            "content": "x\n",
        },
    )

    assert run.output is None
    assert "non-file path (URL scheme)" in run.log
    assert pcq.snapshot_files() == []


def test_failed_tool_call_drops_its_snapshot(tmp_path: Path) -> None:
    """A write that errored comes as PostToolUseFailure; its snapshot must not linger."""
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    assert len(pcq.snapshot_files()) == 1

    run = pcq.run(
        {
            "session_id": "s",
            "cwd": str(pcq.project),
            "hook_event_name": "PostToolUseFailure",
            "tool_name": "write",
            "tool_use_id": "tu1",
            "tool_input": {"path": "src/A.php", "content": "A-new\n"},
        }
    )

    assert run.output is None
    assert "snapshot dropped" in run.log
    assert pcq.snapshot_files() == []


# --- score stage: what reaches the scorer ---------------------------------


def test_after_write_scores_snapshot_then_disk_with_diff_impact(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "<?php\n$a = 1;\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "<?php\n$a = 2;\n"})
    pcq.write("src/A.php", "<?php\n$a = 2;\n")
    pcq.respond(
        file_result("src/A.php", 0.72, answers={"Q1": answer(0.8)}),
        file_result("src/A.php", 0.60, answers={"Q1": answer(0.2)}),
    )

    pcq.after("tu1", {"path": "src/A.php", "content": "<?php\n$a = 2;\n"})

    entries = pcq.recorded()["proposed"]
    assert len(entries) == 2
    assert entries[0] == {
        "path": "src/A.php",
        "source": "<?php\n$a = 1;\n",
        "impact": entries[0]["impact"],
    }
    assert entries[0]["source"] == "<?php\n$a = 1;\n"
    assert entries[1]["source"] == "<?php\n$a = 2;\n"
    assert entries[0]["impact"] == entries[1]["impact"]
    assert entries[0]["impact"].startswith("## Diff\n")
    assert "-$a = 1;" in entries[0]["impact"]
    assert "+$a = 2;" in entries[0]["impact"]


def test_new_file_sends_only_the_proposed_entry(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.before("tu1", {"path": "src/New.php", "content": "<?php\nnew\n"})
    pcq.write("src/New.php", "<?php\nnew\n")
    pcq.respond(file_result("src/New.php", 0.55))

    pcq.after("tu1", {"path": "src/New.php", "content": "<?php\nnew\n"})

    entries = pcq.recorded()["proposed"]
    assert entries == [
        {
            "path": "src/New.php",
            "source": "<?php\nnew\n",
            "impact": entries[0]["impact"],
        }
    ]


def test_multi_file_edit_scores_both_pairs_in_one_call(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.write("src/B.php", "B-old\n")
    patch = "[src/A.php#1a2b]\n- A-old\n+ A-new\n[src/B.php#3c4d]\n- B-old\n+ B-new\n"
    pcq.before("tu1", {"input": patch}, tool_name="edit")
    pcq.write("src/A.php", "A-new\n")
    pcq.write("src/B.php", "B-new\n")
    pcq.respond(
        file_result("src/A.php", 0.72),
        file_result("src/A.php", 0.70),
        file_result("src/B.php", 0.72),
        file_result("src/B.php", 0.70),
    )

    pcq.after("tu1", {"input": patch}, tool_name="edit")

    entries = pcq.recorded()["proposed"]
    assert [(e["path"], e["source"]) for e in entries] == [
        ("src/A.php", "A-old\n"),
        ("src/A.php", "A-new\n"),
        ("src/B.php", "B-old\n"),
        ("src/B.php", "B-new\n"),
    ]


def test_snapshot_is_deleted_after_scoring(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(file_result("src/A.php", 0.72), file_result("src/A.php", 0.70))

    pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert pcq.snapshot_files() == []


# --- speak and silent rules ------------------------------------------------


def test_drop_of_0_05_speaks_naming_scores_and_dropped_questions(
    tmp_path: Path,
) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result(
            "src/A.php",
            0.72,
            answers={
                "Q1": answer(0.80),
                "Q2": answer(0.75),
                "Q3": answer(0.60),
                "Q4": answer(0.52),
            },
        ),
        file_result(
            "src/A.php",
            0.67,
            answers={
                "Q1": answer(0.30),
                "Q2": answer(0.40),
                "Q3": answer(0.45),
                "Q4": answer(0.47),
            },
        ),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.decision == "context"
    message = run.output["hookSpecificOutput"]["additionalContext"]
    assert f"{pcq.project / 'src/A.php'} score 0.72 -> 0.67 (drop 0.05)" in message
    # Only questions that dropped through the noise guard, largest first:
    # Q1 (0.50) then Q2 (0.35); Q3 (0.15) and Q4 (0.05) are per-question noise.
    assert "dropped: Q1 (0.80 -> 0.30), Q2 (0.75 -> 0.40)" in message
    assert "Q3" not in message
    assert "Q4" not in message


def test_question_falling_0_80_to_0_30_speaks_even_on_a_flat_file_score(
    tmp_path: Path,
) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result("src/A.php", 0.67, answers={"QDeep": answer(0.80)}),
        file_result("src/A.php", 0.67, answers={"QDeep": answer(0.30)}),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.decision == "context"
    message = run.output["hookSpecificOutput"]["additionalContext"]
    assert f"{pcq.project / 'src/A.php'} score 0.67 -> 0.67 (drop 0.00)" in message
    assert "dropped: QDeep (0.80 -> 0.30)" in message


def test_questions_drifting_across_half_on_noise_stay_silent(tmp_path: Path) -> None:
    """Three questions moving 0.52 -> 0.47 while the file score holds at 0.67
    is jev noise: crossing the 0.5 line alone must not speak."""
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result(
            "src/A.php",
            0.67,
            answers={"Qa": answer(0.52), "Qb": answer(0.52), "Qc": answer(0.52)},
        ),
        file_result(
            "src/A.php",
            0.67,
            answers={"Qa": answer(0.47), "Qb": answer(0.47), "Qc": answer(0.47)},
        ),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.output is None
    assert "\tno_objection\t" in run.log


def test_small_drop_without_dropped_question_is_silent(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result("src/A.php", 0.72, findings=[finding("Q3", 0.30)]),
        file_result("src/A.php", 0.70, findings=[finding("Q3", 0.30)]),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.output is None
    assert "\tno_objection\t" in run.log
    # The after side names every path it scored with the resolved absolute path
    # and both scores, so silence is distinguishable from not-running.
    assert f"{pcq.project / 'src/A.php'} 0.72 -> 0.70 (drop 0.02)" in run.log


def test_new_file_speaks_below_0_40_and_stays_silent_at_or_above(
    tmp_path: Path,
) -> None:
    pcq = Pcq(tmp_path)
    pcq.before("tu1", {"path": "src/Low.php", "content": "x\n"})
    pcq.write("src/Low.php", "x\n")
    pcq.respond(file_result("src/Low.php", 0.31, findings=[finding("Q1", 0.20)]))
    run = pcq.after("tu1", {"path": "src/Low.php", "content": "x\n"})
    assert run.decision == "context"
    assert (
        f"{pcq.project / 'src/Low.php'} new file score 0.31"
        in run.output["hookSpecificOutput"]["additionalContext"]
    )

    pcq.before("tu2", {"path": "src/Ok.php", "content": "x\n"})
    pcq.write("src/Ok.php", "x\n")
    pcq.respond(file_result("src/Ok.php", 0.55))
    run = pcq.after("tu2", {"path": "src/Ok.php", "content": "x\n"})
    assert run.output is None
    assert "\tno_objection\t" in run.log


# --- deny mode -------------------------------------------------------------


def test_deny_mode_blocks_at_the_min_drop_threshold(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path, CODE_QUALITY_HOOK_MODE="deny")
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result(
            "src/A.php", 0.72, answers={"Q1": answer(0.80), "Q2": answer(0.50)}
        ),
        file_result(
            "src/A.php", 0.62, answers={"Q1": answer(0.20), "Q2": answer(0.50)}
        ),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.decision == "block"
    reason = run.output["reason"]
    assert "drop 0.10 >= 0.10" in reason
    assert "Q1 (0.80 -> 0.20)" in reason
    assert "Q2" not in reason


def test_deny_mode_below_the_threshold_does_not_block(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path, CODE_QUALITY_HOOK_MODE="deny")
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.respond(
        file_result("src/A.php", 0.72, answers={"Q1": answer(0.80)}),
        file_result("src/A.php", 0.63, answers={"Q1": answer(0.20)}),
    )

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.decision != "block"
    assert run.decision == "context"  # 0.09 still speaks


# --- scope filters (skipped before the scorer is called) -------------------


def test_scope_filters_skip_scoring_and_log_why(tmp_path: Path) -> None:
    cases = [
        ("tests/Unit/A.php", "A\n", "B\n", "non-production directory"),
        ("src/vendor/A.php", "A\n", "B\n", "non-production directory"),
        ("src/A.md", "A\n", "B\n", "unsupported suffix"),
        ("src/A.test.php", "A\n", "B\n", "test file"),
        ("src/A.spec.js", "A\n", "B\n", "test file"),
    ]
    for index, (rel, old, new, expected) in enumerate(cases):
        pcq = Pcq(tmp_path / f"case{index}")
        pcq.write(rel, old)
        pcq.before("tu1", {"path": rel, "content": new})
        pcq.write(rel, new)

        run = pcq.after("tu1", {"path": rel, "content": new})

        assert run.output is None
        assert "\tskip\t" in run.log
        assert f"{pcq.project / rel} {expected}" in run.log
        assert not pcq.scorer_called()


def test_oversize_file_is_skipped(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    big = "".join(f"$v{i} = {i};\n" for i in range(1501))
    pcq.write("src/Big.php", big)
    pcq.before("tu1", {"path": "src/Big.php", "content": big + "// more\n"})
    pcq.write("src/Big.php", big + "// more\n")

    run = pcq.after("tu1", {"path": "src/Big.php", "content": big + "// more\n"})

    assert run.output is None
    assert f"{pcq.project / 'src/Big.php'} over 1500 lines" in run.log
    assert not pcq.scorer_called()


def test_unchanged_file_is_skipped(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "same\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "same\n"})
    pcq.write("src/A.php", "same\n")

    run = pcq.after("tu1", {"path": "src/A.php", "content": "same\n"})

    assert run.output is None
    assert f"{pcq.project / 'src/A.php'} unchanged" in run.log
    assert not pcq.scorer_called()


# --- fail-open -------------------------------------------------------------


def test_scorer_failure_fails_open_with_a_log_line(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path, FAKE_SCORER_EXIT="1")
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.exit_code == 0
    assert run.output is None
    assert run.failed_open
    assert "fail-open: ScorerError: scorer exit 1" in run.log


def test_non_json_scorer_output_fails_open(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/A.php", "A-old\n")
    pcq.before("tu1", {"path": "src/A.php", "content": "A-new\n"})
    pcq.write("src/A.php", "A-new\n")
    pcq.response.write_text("this is not json")

    run = pcq.after("tu1", {"path": "src/A.php", "content": "A-new\n"})

    assert run.exit_code == 0
    assert run.output is None
    assert run.failed_open
    assert "fail-open: ScorerError: scorer printed non-JSON" in run.log


# --- stale snapshot sweep --------------------------------------------------


def test_stale_snapshots_are_swept_on_the_next_invocation(tmp_path: Path) -> None:
    pcq = Pcq(tmp_path)
    pcq.write("src/Old.php", "old\n")
    pcq.before("tu_old", {"path": "src/Old.php", "content": "x\n"})
    stale = pcq.snapshot_files()[0]
    long_ago = time.time() - 7200
    os.utime(stale, (long_ago, long_ago))
    pcq.write("src/New.php", "new\n")

    pcq.before("tu_new", {"path": "src/New.php", "content": "x\n"})

    remaining = pcq.snapshot_files()
    assert stale not in remaining
    assert len(remaining) == 1

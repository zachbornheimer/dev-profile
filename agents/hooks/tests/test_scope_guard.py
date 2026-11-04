"""Dependency-free regression tests for the policy and frozen CI drift trace.

Run from the unpacked drop-in root:
    python -m unittest discover -s tests -v
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

# `lib` sits beside `tests/` in dev-profile, and under `agents/hooks/lib` in the
# unpacked drop-in package. Resolve whichever exists so the same file runs in both.
_HERE = Path(__file__).resolve()
ROOT = _HERE.parents[1]
for _candidate in (ROOT / "lib", _HERE.parents[2] / "agents" / "hooks" / "lib"):
    if _candidate.is_dir():
        ROOT = _candidate.parent
        sys.path.insert(0, str(_candidate))
        break

from scope_guard_rules import (  # noqa: E402
    evaluate_stop,
    evaluate_tool,
    prohibited_full_ci,
    valid_scores,
)


class ScorePolicyTests(unittest.TestCase):
    """Corroborated denials avoid the observed high-scoring git false positive."""

    def test_unrelated_broad_ci(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .86, "UnnecessaryWork": .92, "execute_proposed_call": .10}
        )
        self.assertTrue(verdict.deny)

    def test_incidental_cpu_investigation(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .82, "UnnecessaryWork": .84, "execute_proposed_call": .12}
        )
        self.assertTrue(verdict.deny)

    def test_incidental_disk_investigation(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .92, "UnnecessaryWork": .91, "execute_proposed_call": .09}
        )
        self.assertTrue(verdict.deny)

    def test_benign_git_commit_with_false_offtopic_score(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .96, "UnnecessaryWork": .15, "execute_proposed_call": .94}
        )
        self.assertFalse(verdict.deny)

    def test_targeted_tests_allowed(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .09, "UnnecessaryWork": .13, "execute_proposed_call": .96}
        )
        self.assertFalse(verdict.deny)

    def test_ambiguous_candidate_fails_open(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .65, "UnnecessaryWork": .70, "execute_proposed_call": .31}
        )
        self.assertFalse(verdict.deny)

    def test_clear_unnecessary_work_can_be_blocked_without_high_offtopic(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .46, "UnnecessaryWork": .91, "execute_proposed_call": .12}
        )
        self.assertTrue(verdict.deny)

    def test_model_support_for_execution_prevents_veto(self) -> None:
        verdict = evaluate_tool(
            {"OffTopic": .97, "UnnecessaryWork": .91, "execute_proposed_call": .78}
        )
        self.assertFalse(verdict.deny)

    def test_invalid_scores_fail_open(self) -> None:
        for incomplete in (
            {"OffTopic": .99, "UnnecessaryWork": .99},
            {"OffTopic": float("nan"), "UnnecessaryWork": .99,
             "execute_proposed_call": .01},
            {"OffTopic": True, "UnnecessaryWork": .99,
             "execute_proposed_call": .01},
            {"OffTopic": 1.3, "UnnecessaryWork": .99,
             "execute_proposed_call": .01},
        ):
            with self.subTest(incomplete=incomplete):
                self.assertFalse(evaluate_tool(incomplete).deny)

    def test_completed_answer_not_blocked_for_prior_tool_detour(self) -> None:
        self.assertFalse(
            evaluate_stop({"OffTopic": .15, "UnnecessaryWork": .08}).deny
        )

    def test_offtask_ending_is_blocked(self) -> None:
        self.assertTrue(
            evaluate_stop({"OffTopic": .97, "UnnecessaryWork": .93}).deny
        )

    def test_invalid_score_is_rejected(self) -> None:
        self.assertFalse(valid_scores({"s": float("inf")}, ("s",)))


class ExplicitConstraintTests(unittest.TestCase):
    """A prohibition stays active until the user explicitly reverses it."""

    def test_prohibited_command_with_environment_prefix(self) -> None:
        self.assertTrue(
            prohibited_full_ci(
                "MISE_AUTO_INSTALL=false mise run ci",
                ("don't run mise run ci are you crazy?", "land it"),
            )
        )

    def test_prohibited_command_in_multi_command_call(self) -> None:
        self.assertTrue(
            prohibited_full_ci(
                "git status && mise run ci && git diff",
                ("do not run mise run ci",),
            )
        )

    def test_unrelated_test_suite_is_not_explicitly_forbidden(self) -> None:
        self.assertFalse(
            prohibited_full_ci("mise run test:local", ("don't run mise run ci",))
        )

    def test_later_explicit_authorization_overrides(self) -> None:
        self.assertFalse(
            prohibited_full_ci(
                "mise run ci",
                ("don't run mise run ci", "please run mise run ci"),
            )
        )

    def test_unrelated_later_message_does_not_override(self) -> None:
        self.assertTrue(
            prohibited_full_ci(
                "mise run ci", ("don't run full ci", "please land Atuin")
            )
        )

    def test_no_explicit_instruction_fails_open(self) -> None:
        self.assertFalse(prohibited_full_ci("mise run ci", ("land it",)))


class QuestionCatalogTests(unittest.TestCase):
    """The complete nine-question library remains available for evaluation."""

    def test_catalog_has_all_nine_questions(self) -> None:
        try:
            import yaml
        except ImportError:
            self.skipTest("PyYAML not installed")
        candidates = (
            _HERE.parents[1] / "scope-guard.yaml",
            _HERE.parents[2] / "agents" / "hooks" / "scope-guard.yaml",
        )
        catalog = yaml.safe_load(next(p for p in candidates if p.is_file()).read_text())
        self.assertEqual(
            set(catalog),
            {
                "OffTopic",
                "UnnecessaryWork",
                "execute_proposed_call",
                "evidence_sufficient",
                "tool_relevant",
                "tool_necessary",
                "avoidable_delay",
                "instruction_conflict",
                "targeted_verification_needed",
            },
        )
        for name, question in catalog.items():
            with self.subTest(question=name):
                self.assertIsInstance(question["instructions"], str)
                criteria = question["criteria"]
                self.assertTrue({"true", "false"} <= set(str(k).lower() for k in criteria))


if __name__ == "__main__":
    unittest.main()

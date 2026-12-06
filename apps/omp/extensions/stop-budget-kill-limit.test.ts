/**
 * The stop handler's own wall must fit inside omp's `session_stop` kill. A wall larger than the kill fires only after
 * omp kills the handler mid-review instead of it returning a decision: measured 2026-12-02 14:06, `onStop` ran
 * 30 006 ms and was killed with the completion review still in flight (`~/.omp/logs/omp.2026-12-02.6112.log`), and the
 * review's own step log (`~/.local/state/omp-hooks/onStop.jsonl`) shows `language_OutcomeReview_ms: 32265`.
 *
 * The stop-hook budget lives in an installed mise-dot-tracked file, not a symlink into this repo, so the test imports
 * the installed module from `$HOME` and checks the numbers the handler actually runs with.
 */
import { expect, test } from "bun:test";
import * as os from "node:os";
import * as path from "node:path";

const installed = path.join(os.homedir(), ".omp/agent/extensions/hooks/stop_budget.ts");
const budget = await import(installed);

/**
 * omp's own kill for a `session_stop` handler: `EXTENSION_HANDLER_TIMEOUT_MS` in the installed runner, and every
 * `session_stop` row in `~/.local/state/omp-hooks/handler-timings.jsonl` carries `timeout_ms: 30000`.
 */
const OMP_SESSION_STOP_KILL_MS = 30_000;

test("the stop handler's wall fits inside omp's 30 s kill", () => {
  // `stopHook` runs `withDeadline(limitMs - RETURN_MARGIN_MS, …)`; a limit past the kill fires the wall too late.
  expect(budget.STOP_HANDLER_LIMIT_MS).toBeLessThanOrEqual(OMP_SESSION_STOP_KILL_MS);
  expect(budget.STOP_HANDLER_LIMIT_MS - budget.RETURN_MARGIN_MS).toBeLessThan(OMP_SESSION_STOP_KILL_MS);
});

test("the review wait is a slice of the kill, so the handler still returns a decision in time", () => {
  const wait = budget.judgeBudgetMs(budget.STOP_HANDLER_LIMIT_MS, 0);
  expect(wait).toBeGreaterThan(0);
  expect(wait).toBeLessThanOrEqual(
    budget.STOP_HANDLER_LIMIT_MS - budget.AFTER_JUDGE_RESERVE_MS - budget.RETURN_MARGIN_MS,
  );
  // A review still running past this wait keeps going detached, handed `JUDGE_ANSWER_TIMEOUT_MS` minutes.
  expect(budget.JUDGE_ANSWER_TIMEOUT_MS).toBeGreaterThan(OMP_SESSION_STOP_KILL_MS);
});

test("the wait shrinks with time already spent and stays above zero", () => {
  expect(budget.judgeBudgetMs(30_000, 14_757)).toBe(12_243);
  expect(budget.judgeBudgetMs(30_000, 29_000)).toBe(1);
});

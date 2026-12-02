import { expect, test } from "bun:test";
import * as os from "node:os";
import * as path from "node:path";

const installed = path.join(os.homedir(), ".omp/agent/extensions");
// The installed extension resolves from this machine's HOME at run time, so the import path is runtime-selected.
// The deadline below is a real wall clock: fake timers cannot prove a handler answers inside omp's kill.
// omp kills a session_stop handler at 30s. The extension's budget is its own number and must leave room
// to answer inside that kill: a budget at or above it turns every slow review into a killed handler.
const HOST_KILL_MS = 30_000;
const { settleStop } = await import(path.join(installed, "code-review/stop.ts"));
const { STOP_REVIEW_BUDGET_MS } = await import(path.join(installed, "code-review/budget.ts"));
const { emptyObligations } = await import(path.join(installed, "code-review/store.ts"));
const { setStopHooksEnabled } = await import(path.join(installed, "hooks/stop_switch.ts"));

test("the stop budget stays under omp's handler kill", () => {
  expect(STOP_REVIEW_BUDGET_MS).toBeLessThan(HOST_KILL_MS);
  expect(HOST_KILL_MS - STOP_REVIEW_BUDGET_MS).toBeGreaterThanOrEqual(5_000);
});

test(
  "session_stop answers inside the host kill while the review it started is still running",
  async () => {
    const before = { nested: process.env.OMP_NESTED_RUN, review: process.env.OMP_CODE_REVIEW };
    delete process.env.OMP_NESTED_RUN;
    delete process.env.OMP_CODE_REVIEW;
    setStopHooksEnabled(true);
    const state = emptyObligations();
    state.watched.push("/tmp/stop-budget-held.ts");
    const never = (): Promise<never> => new Promise<never>(() => {});
    const host = {
      deps: {},
      state: never,
      readSnapshot: never,
      persist: async () => {},
      log: async () => {},
      isCode: () => true,
    };
    const registration = { host, cached: () => state, inFlight: new Map() };
    try {
      const answer = settleStop(registration, { session_id: "stop-budget" }, {} as never, () => {});
      const outcome = await Promise.race([
        answer.then(() => "returned" as const, () => "failed" as const),
        Bun.sleep(HOST_KILL_MS).then(() => "held" as const),
      ]);
      expect(outcome).toBe("returned");
      const result = await answer;
      expect(result).toMatchObject({ decision: "block", obligation: { id: "design-review" } });
      expect(result!.reason).toContain("not a pass");
    } finally {
      if (before.nested === undefined) delete process.env.OMP_NESTED_RUN;
      else process.env.OMP_NESTED_RUN = before.nested;
      if (before.review === undefined) delete process.env.OMP_CODE_REVIEW;
      else process.env.OMP_CODE_REVIEW = before.review;
    }
  },
  35_000,
);

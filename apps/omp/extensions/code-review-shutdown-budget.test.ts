import { expect, test } from "bun:test";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { homedir } from "node:os";

// The installed extension resolves from this machine's HOME at run time, so the specifier is runtime-selected.
const installed = join(homedir(), ".omp/agent/extensions/code-review");
const { createReviewStore } = await import(join(installed, "review-store.ts"));
const { SHUTDOWN_KILL_MS } = await import(join(installed, "budget.ts"));
const { setStopHooksEnabled } = await import(join(homedir(), ".omp/agent/extensions/hooks/stop_switch.ts"));

// omp kills a session_shutdown handler at 2000ms and does not abort its signal, so a review the handler
// awaits past that point is orphaned. Fake timers cannot prove the handler answers inside that wall clock.
const HOST_SHUTDOWN_KILL_MS = 2_000;

test("the named shutdown kill matches the host's 2000ms kill", () => {
  expect(SHUTDOWN_KILL_MS).toBe(HOST_SHUTDOWN_KILL_MS);
});

test(
  "session_shutdown returns before a review slower than the host kill finishes",
  async () => {
    const before = { nested: process.env.OMP_NESTED_RUN, review: process.env.OMP_CODE_REVIEW };
    delete process.env.OMP_NESTED_RUN;
    delete process.env.OMP_CODE_REVIEW;
    setStopHooksEnabled(true);
    const dir = await mkdtemp(join(tmpdir(), "shutdown-budget-"));
    const file = join(dir, "source.ts");
    await writeFile(file, "export const answer = 42;\n");
    const handlers = new Map<string, Function>();
    const held = Promise.withResolvers<void>();
    let graded = false;
    createReviewStore({ on: (event: string, handler: Function) => handlers.set(event, handler) } as never, {
      stateDir: join(dir, "state"),
      grade: async () => {
        graded = true;
        await held.promise;
        return { score: .9, perQuestion: {}, answers: {}, identity: { requested: "@judge", served: "fixture", endpoint: "fixture" } };
      },
    });
    const parent = { cwd: dir, sessionManager: { getSessionId: () => "shutdown-budget-parent" }, agent: { id: "parent" } };
    const child = { cwd: dir, sessionManager: { getSessionId: () => "shutdown-budget-child" }, agent: { id: "child", parentId: "parent" } };
    try {
      await handlers.get("input")?.({ source: "user" }, parent);
      await handlers.get("tool_call")?.({ toolName: "write", input: { path: file } }, child);
      await handlers.get("tool_result")?.({ toolName: "write", input: { path: file }, details: { resolvedPath: file } }, child);
      const started = Date.now();
      const answer = handlers.get("session_shutdown")?.({}, child);
      const outcome = await Promise.race([
        Promise.resolve(answer).then(() => "returned" as const, () => "failed" as const),
        // The real kill: the old handler awaits the held grade, so it is still inside this wait when the host kills it.
        Bun.sleep(HOST_SHUTDOWN_KILL_MS).then(() => "held" as const),
      ]);
      expect(outcome).toBe("returned");
      expect(Date.now() - started).toBeLessThan(HOST_SHUTDOWN_KILL_MS);
      expect(graded).toBe(false);
      expect(await answer).toBeUndefined();
    } finally {
      held.resolve();
      await rm(dir, { recursive: true, force: true });
      if (before.nested === undefined) delete process.env.OMP_NESTED_RUN;
      else process.env.OMP_NESTED_RUN = before.nested;
      if (before.review === undefined) delete process.env.OMP_CODE_REVIEW;
      else process.env.OMP_CODE_REVIEW = before.review;
    }
  },
  10_000,
);

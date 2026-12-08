import { expect, test } from "bun:test";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";

// HOME selects installed dotfile modules at runtime; no static repository import exists.
const installed = join(homedir(), ".omp/agent/extensions");
const { default: codeReview } = await import(join(installed, "code-review/index.ts"));
const { liveAgents } = await import(join(installed, "code-review/agent-runtime.ts"));
const { setStopHooksEnabled } = await import(join(installed, "hooks/stop_switch.ts"));

async function within<T>(work: Promise<T>) {
  const expired = Promise.withResolvers<never>();
  // Real-clock integration checks shutdown latency, not simulated timer behavior.
  const timer = setTimeout(() => expired.reject(new Error("shutdown awaited background work")), 250);
  try {
    return await Promise.race([work, expired.promise]);
  } finally {
    clearTimeout(timer);
  }
}

for (const stage of ["handover", "review", "failure"] as const) {
  test(`shutdown detaches held ${stage}, preserves obligations, and reports through the parent`, async () => {
    const before = {
      OMP_CODE_REVIEW: process.env.OMP_CODE_REVIEW,
      OMP_NESTED_RUN: process.env.OMP_NESTED_RUN,
      OMP_CODE_REVIEW_BUDGET_MS: process.env.OMP_CODE_REVIEW_BUDGET_MS,
    };
    delete process.env.OMP_CODE_REVIEW;
    delete process.env.OMP_NESTED_RUN;
    process.env.OMP_CODE_REVIEW_BUDGET_MS = "10";
    setStopHooksEnabled(true);
    const dir = await mkdtemp(join(tmpdir(), "review-shutdown-"));
    const path = join(dir, "source.ts");
    await writeFile(path, "export const answer = 41;\n");
    const held = Promise.withResolvers<void>();
    const gradeHeld = Promise.withResolvers<void>();
    const entered = Promise.withResolvers<void>();
    const grading = Promise.withResolvers<void>();
    const reported = Promise.withResolvers<string>();
    const childMessages: string[] = [];
    let grades = 0;
    const deps = {
      stateDir: join(dir, "state"),
      log: join(dir, "review.jsonl"),
      grade: async () => {
        grades++;
        if (stage !== "handover") entered.resolve();
        grading.resolve();
        await gradeHeld.promise;
        if (stage === "failure") throw new Error("review service unavailable");
        return {
          score: .9,
          perQuestion: {},
          answers: {},
          identity: { requested: "@judge", served: "fixture", endpoint: "fixture" },
        };
      },
      research: async () => {
        throw new Error("review service unavailable");
      },
    };
    const agent = (id: string, parentId?: string) => {
      const handlers = new Map<string, Function>();
      codeReview({
        on: (name: string, handler: Function) => handlers.set(name, handler),
        sendMessage: (message: { content: string }, options: { deliverAs?: string }) => {
          if (parentId) childMessages.push(message.content);
          else {
            expect(options.deliverAs).toBe("nextTurn");
            reported.resolve(message.content);
          }
        },
      } as never, deps);
      const ctx = {
        cwd: dir,
        agent: { id, ...(parentId ? { parentId } : {}) },
        sessionManager: { getSessionId: () => id },
      };
      return { id, fire: (name: string, event = {}) => handlers.get(name)?.(event, ctx) };
    };
    const parent = agent(`parent-${dir.split("/").pop()}`);
    const child = agent(`child-${dir.split("/").pop()}`, parent.id);
    let originalPersist: ((id: string) => Promise<void>) | undefined;
    let shutdown: Promise<unknown> | undefined;
    try {
      await parent.fire("agent_start");
      await child.fire("agent_start");
      await child.fire("tool_call", { toolName: "write", input: { path } });
      await writeFile(path, "export const answer = 42;\n");
      await child.fire("tool_result", { toolName: "write", input: { path } });
      if (stage === "handover") {
        const host = liveAgents().get(parent.id)!.host;
        originalPersist = host.persist;
        host.persist = async (id: string) => {
          entered.resolve();
          await held.promise;
          await originalPersist!(id);
        };
      }
      shutdown = child.fire("session_shutdown");
      await within(entered.promise);
      await within(shutdown!);
      expect(liveAgents().has(child.id)).toBe(true);
      held.resolve();
      await within(grading.promise);
      // The parent's next stop joins the same review and arranges next-turn delivery.
      await parent.fire("session_stop", { session_id: parent.id });
      gradeHeld.resolve();
      const notice = await within(reported.promise);
      expect(notice).toContain(stage === "failure" ? "unavailable" : "0.9");
      const state = JSON.parse(await readFile(join(dir, "state", `${parent.id}.json`), "utf8"));
      expect(state.standing[path].outcome).toBe(stage === "failure" ? "unavailable" : "cleared");
      expect(grades).toBe(1);
      expect(childMessages).toEqual([]);
    } finally {
      held.resolve();
      gradeHeld.resolve();
      await shutdown;
      if (originalPersist) liveAgents().get(parent.id)!.host.persist = originalPersist;
      liveAgents().delete(parent.id);
      liveAgents().delete(child.id);
      for (const [name, value] of Object.entries(before)) {
        if (value === undefined) delete process.env[name];
        else process.env[name] = value;
      }
      await rm(dir, { recursive: true, force: true });
    }
  });
}

import { expect, test } from "bun:test";
import * as os from "node:os";
import * as path from "node:path";

const installed = path.join(os.homedir(), ".omp/agent/extensions");
// Resolve the installed dotfile extension from this machine's HOME, not a bundled repository copy.
// Real-clock integration proves the complete handler returns before the host's wall deadline.
const { settleStop } = await import(path.join(installed, "code-review/stop.ts"));
const { emptyObligations } = await import(path.join(installed, "code-review/store.ts"));
const { sourceHash } = await import(path.join(installed, "code-review/advisory.ts"));
const { setStopHooksEnabled } = await import(path.join(installed, "hooks/stop_switch.ts"));

test(
  "the stop deadline covers state, inventory, persistence and logging; deferred failures remain visible",
  async () => {
    const before = { nested: process.env.OMP_NESTED_RUN, review: process.env.OMP_CODE_REVIEW };
    delete process.env.OMP_NESTED_RUN;
    delete process.env.OMP_CODE_REVIEW;
    setStopHooksEnabled(true);
    const held = Promise.withResolvers<void>();
    const failed = Promise.withResolvers<void>();
    const stages = ["state", "inventory", "persist", "log", "failure"];
    const notices = new Map<string, string[]>();
    const completions = stages.map(() => Promise.withResolvers<void>());
    const stops: Promise<unknown>[] = [];
    try {
      for (const [index, stage] of stages.entries()) {
        const state = emptyObligations();
        const file = path.join(os.tmpdir(), "stop-held.ts");
        const source = "export const held = true;";
        state.watched.push(file);
        state.standing[file] = {
          hash: sourceHash(source),
          outcome: "rejected",
          verdict: "REWRITE",
          reviewId: "r",
          feedback: "Correction owed",
        };
        let calls = 0;
        const host = {
          deps: {},
          state: async () => {
            calls++;
            if (stage === "state") await held.promise;
            if (stage === "failure") {
              await failed.promise;
              throw new Error("state disk failed");
            }
            return state;
          },
          readSnapshot: async () => {
            if (stage === "inventory") await held.promise;
            return { kind: "source", snapshot: { path: file, source, hash: sourceHash(source) } };
          },
          persist: async () => {
            if (stage === "persist") await held.promise;
          },
          log: async () => {
            if (stage === "log") await held.promise;
          },
          isCode: () => true,
        };
        const registration = { host, cached: () => state, inFlight: new Map() };
        const received: string[] = [];
        notices.set(stage, received);
        const deliver = (content: string) => {
          received.push(content);
          completions[index]!.resolve();
        };
        const stop = () => settleStop(registration, { session_id: stage }, {} as never, deliver);
        stops.push((async () => {
          const result = await stop();
          expect(result).toMatchObject({ decision: "block", obligation: { id: "design-review" } });
          expect(result.reason).toContain("not a pass");
          const repeated = await Promise.race([stop(), Bun.sleep(1_000).then(() => "held")]);
          expect(repeated).not.toBe("held");
          expect(calls).toBe(1);
        })());
      }
      await Promise.race([
        Promise.all(stops),
        Bun.sleep(22_000).then(() => {
          throw new Error("session_stop exceeded its complete-operation budget");
        }),
      ]);
      held.resolve();
      failed.resolve();
      await Promise.race([
        Promise.all(completions.map(item => item.promise)),
        Bun.sleep(2_000).then(() => {
          throw new Error("deferred outcome was not delivered");
        }),
      ]);
      for (const stage of stages) {
        expect(notices.get(stage)).toHaveLength(1);
        expect(notices.get(stage)![0]).toContain(stage === "failure" ? "state disk failed" : "Correction owed");
      }
    } finally {
      held.resolve();
      failed.resolve();
      await Promise.allSettled(stops);
      if (before.nested === undefined) delete process.env.OMP_NESTED_RUN;
      else process.env.OMP_NESTED_RUN = before.nested;
      if (before.review === undefined) delete process.env.OMP_CODE_REVIEW;
      else process.env.OMP_CODE_REVIEW = before.review;
    }
  },
  35_000,
);

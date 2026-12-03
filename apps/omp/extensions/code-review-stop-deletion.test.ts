import { expect, test } from "bun:test";
import { realpathSync } from "node:fs";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
const installed = join(homedir(), ".omp/agent/extensions");
const { default: codeReview, STOP_REVIEW_BUDGET_MS } = await import(join(installed, "code-review/index.ts"));
const { emptyObligations, saveObligations } = await import(join(installed, "code-review/store.ts"));
const { setStopHooksEnabled } = await import(join(installed, "hooks/stop_switch.ts"));

test.each([true, false])(
  "a deleted rejected source checks behavior in the background (passes=%s)",
  async (passes: boolean) => {
    delete process.env.OMP_CODE_REVIEW;
    delete process.env.OMP_NESTED_RUN;
    setStopHooksEnabled(true);
    const dir = realpathSync(await mkdtemp("/tmp/stop-deletion-"));
    const path = join(dir, "deleted.ts");
    const started = Promise.withResolvers<void>();
    const release = Promise.withResolvers<Response>();
    const delivered = Promise.withResolvers<string>();
    let checks = 0;
    let notices = 0;
    const server = Bun.serve({
      port: 0,
      idleTimeout: 60,
      fetch: () => {
        checks++;
        started.resolve();
        return release.promise.then(response => response.clone());
      },
    });
    const handlers = new Map<string, Function>();
    const state = emptyObligations();
    state.watched.push(path);
    state.standing[path] = {
      hash: "old",
      outcome: "rejected",
      verdict: "REWRITE",
      reviewId: "r",
      feedback: "move behavior",
    };
    await writeFile(join(dir, "mise.toml"), `[tasks.test]\nrun = 'bun check.ts'\n`);
    await writeFile(join(dir, "check.ts"), `const r = await fetch("${server.url}"); process.exit(r.ok ? 0 : 1);\n`);
    await saveObligations(join(dir, "state/deletion.json"), state);
    codeReview({
      on: (name: string, fn: Function) => handlers.set(name, fn),
      sendMessage: (message: { content: string }) => {
        notices++;
        delivered.resolve(message.content);
      },
    } as never, { stateDir: join(dir, "state"), log: join(dir, "review.jsonl") });
    const ctx = {
      cwd: dir,
      sessionManager: { getSessionId: () => "deletion" },
    };
    const stop = () => handlers.get("session_stop")!({ session_id: "deletion" }, ctx);
    let stopped: Promise<any> | undefined;
    try {
      await Bun.$`mise trust ${join(dir, "mise.toml")}`.quiet();
      stopped = stop();
      await started.promise;
      // Real-clock integration: fake timers cannot drive the separate behavior-check subprocess
      // or prove session_stop returns before the host kills it.
      const result = await Promise.race([stopped, Bun.sleep(STOP_REVIEW_BUDGET_MS + 2_000).then(() => "deadline")]);
      expect(result).not.toBe("deadline");
      expect(result.decision).toBe("block");
      expect(result.reason).toContain("not a pass");
      const again = await Promise.race([stop(), Bun.sleep(1_000).then(() => "deadline")]);
      expect(again).not.toBe("deadline");
      expect(checks).toBe(1);
      release.resolve(new Response("contract result", { status: passes ? 200 : 500 }));
      expect(await delivered.promise).toContain(passes ? "deletion cleared" : "correction still owed");
      if (passes) expect(await stop()).toBeUndefined();
      expect(notices).toBe(1);
      expect(checks).toBe(1);
    } finally {
      release.resolve(new Response("contract passes"));
      await stopped;
      server.stop(true);
      await rm(dir, { recursive: true, force: true });
    }
  },
  40_000,
);

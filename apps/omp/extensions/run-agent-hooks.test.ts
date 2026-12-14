// session_shutdown has a 2 s limit in omp. The handler must return at once and leave SessionEnd and Stop to a
// detached process, however slow the agent-hooks binary is (the old handler awaited both: 2003 ms, killed).
import { expect, test } from "bun:test";
import { type ChildProcess, spawn } from "node:child_process";
import { once } from "node:events";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import register, { launchShutdownHooks } from "./run-agent-hooks.ts";

function fakeBinary(dir: string, delaySeconds: number): { binary: string; log: string } {
  const log = join(dir, "calls.log");
  const binary = join(dir, "agent-hooks");
  writeFileSync(binary, `#!/bin/sh\nsleep ${delaySeconds}\nprintf '%s %s\\n' "$1" "$(cat)" >> "${log}"\n`);
  chmodSync(binary, 0o755);
  return { binary, log };
}

/** The production spawner, keeping the child so a test can await its real exit instead of guessing a delay. */
function capture(): { spawner: Parameters<typeof launchShutdownHooks>[3]; child: () => ChildProcess } {
  let spawned: ChildProcess | undefined;
  return {
    spawner: (command, args, options) => (spawned = spawn(command, args, options)),
    child: () => spawned!,
  };
}

test("launching shutdown hooks returns before a slow binary finishes, then both events run in order", async () => {
  const dir = mkdtempSync(join(tmpdir(), "run-agent-hooks-"));
  const { binary, log } = fakeBinary(dir, 1); // a binary slower than omp's whole shutdown budget in total
  const { spawner, child } = capture();
  launchShutdownHooks({ session_id: "s1", cwd: "/w" }, true, binary, spawner);
  expect(child().exitCode).toBeNull(); // handler already returned; hooks are still running
  await once(child(), "exit");
  const lines = readFileSync(log, "utf-8").split("\n").filter(Boolean);
  expect(lines).toHaveLength(2);
  expect(lines[0]).toStartWith("SessionEnd ");
  expect(JSON.parse(lines[0]!.slice("SessionEnd ".length))).toMatchObject({ session_id: "s1", hook_event_name: "SessionEnd" });
  expect(lines[1]).toStartWith("Stop ");
  expect(JSON.parse(lines[1]!.slice("Stop ".length))).toMatchObject({ hook_event_name: "Stop", stop_hook_active: false });
});

test("Stop is skipped when a session_stop already ran this turn", async () => {
  const dir = mkdtempSync(join(tmpdir(), "run-agent-hooks-"));
  const { binary, log } = fakeBinary(dir, 0);
  const { spawner, child } = capture();
  launchShutdownHooks({ session_id: "s2" }, false, binary, spawner);
  await once(child(), "exit");
  const lines = readFileSync(log, "utf-8").split("\n").filter(Boolean);
  expect(lines).toHaveLength(1);
  expect(lines[0]).toStartWith("SessionEnd ");
});

test("the session_shutdown handler is synchronous and a spawn failure does not throw", () => {
  const handlers: Record<string, (e: unknown, c: unknown) => unknown> = {};
  register({ on: (name, h) => void (handlers[name] = h as never) });
  const nothing = { unref() {}, on() {} };
  expect(() =>
    launchShutdownHooks({}, true, "/nope", () => {
      throw new Error("spawn failed");
    }),
  ).not.toThrow();
  expect(() => launchShutdownHooks({}, true, "/nope", () => nothing)).not.toThrow();
  expect(handlers.session_shutdown!.constructor.name).toBe("Function"); // not an AsyncFunction
});

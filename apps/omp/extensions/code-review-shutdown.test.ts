import { afterEach, expect, test } from "bun:test";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

// Resolve the installed dotfile extension from this machine's HOME, not a bundled repository copy.
const installed = join(homedir(), ".omp/agent/extensions");
const { default: codeReview } = await import(join(installed, "code-review/index.ts"));
const { liveAgents } = await import(join(installed, "code-review/agent-runtime.ts"));
const { sourceHash } = await import(join(installed, "code-review/advisory.ts"));
const { emptyObligations } = await import(join(installed, "code-review/store.ts"));
const { setStopHooksEnabled } = await import(join(installed, "hooks/stop_switch.ts"));

const dirs: string[] = [];
const agents: string[] = [];
afterEach(async () => {
  for (const id of agents.splice(0)) liveAgents().delete(id);
  for (const dir of dirs.splice(0)) await rm(dir, { recursive: true, force: true });
});

async function rig() {
  delete process.env.OMP_CODE_REVIEW;
  delete process.env.OMP_NESTED_RUN;
  setStopHooksEnabled(true);
  const dir = await mkdtemp("/tmp/review-shutdown-");
  dirs.push(dir);
  const grading = Promise.withResolvers<void>();
  const release = Promise.withResolvers<void>();
  const notice = Promise.withResolvers<string>();
  const path = join(dir, "source.ts");
  const source = "export const answer = 42;\n";
  await writeFile(path, source);
  const register = (id: string, parentId?: string) => {
    agents.push(id);
    const handlers = new Map<string, Function>();
    const messages: string[] = [];
    codeReview({
      on: (event: string, handler: Function) => handlers.set(event, handler),
      sendMessage: (message: { content: string }) => { messages.push(message.content); if (!parentId) notice.resolve(message.content); },
    } as never, {
      stateDir: join(dir, "state"), log: join(dir, "audit.jsonl"),
      readSnapshot: async () => ({ kind: "source", snapshot: { path, hash: sourceHash(source), source } }),
      grade: async () => { grading.resolve(); await release.promise; return { score: .95, perQuestion: {}, answers: {}, identity: { requested: "@judge", served: "fixture", endpoint: "fixture" } }; },
    });
    const ctx = { cwd: dir, sessionManager: { getSessionId: () => id }, agent: { id, ...(parentId ? { parentId } : {}) } };
    return { id, messages, fire: (event: string) => handlers.get(event)?.({}, ctx) as Promise<unknown> };
  };
  const parent = register(`${dir}-parent`);
  const child = register(`${dir}-child`, parent.id);
  await parent.fire("agent_start");
  await child.fire("agent_start");
  const entry = liveAgents().get(child.id)!;
  const state = emptyObligations();
  state.watched.push(path);
  state.baseline[path] = "previous-hash";
  entry.host.state = async () => state;
  entry.host.persist = async () => {};
  return { parent, child, grading, release, notice, state, path };
}

async function promptly(work: Promise<unknown>): Promise<void> {
  let returned = false;
  void work.then(() => { returned = true; }, () => {});
  await Promise.resolve();
  expect(returned).toBe(true);
}

test("shutdown returns before a slow review, then delivers the verdict to the surviving parent", async () => {
  const r = await rig();
  const shutdown = r.child.fire("session_shutdown");
  try {
    await r.grading.promise;
    await promptly(shutdown);
    expect(liveAgents().has(r.child.id)).toBe(true);
  } finally { r.release.resolve(); await shutdown; }
  const message = await r.notice.promise;
  expect(message).toContain(r.path);
  expect(message).toContain("cleared");
  expect(r.child.messages).toEqual([]);
  expect(r.state.watched).toEqual([]);
});

test("shutdown does not wait for handoff storage and reports settlement errors on the parent's next turn", async () => {
  const r = await rig();
  const release = Promise.withResolvers<void>();
  const entry = liveAgents().get(r.child.id)!;
  entry.host.state = async () => { await release.promise; return r.state; };
  liveAgents().get(r.parent.id)!.host.state = async () => { throw new Error("parent storage unavailable"); };
  const shutdown = r.child.fire("session_shutdown");
  try { await promptly(shutdown); }
  finally { release.resolve(); await shutdown.catch(() => {}); }
  const message = await r.notice.promise;
  expect(message).toContain("parent storage unavailable");
  expect(message).toContain("pending");
  expect(r.state.watched).toEqual([r.path]);
  expect(r.child.messages).toEqual([]);
});

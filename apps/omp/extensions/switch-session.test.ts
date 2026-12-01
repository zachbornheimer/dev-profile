import { describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  type ExitPlan,
  exitPlan,
  finalAssistant,
  type Host,
  isRemoteHost,
  parsePlainSwitch,
  parseQueuedSwitch,
  readVerdict,
  refusal,
  runExitPlan,
  SWITCH_TO_LOCAL_EXIT,
  SwitchController,
} from "./switch-session";

interface FakeHost extends Host {
  sent: string[];
  notes: string[];
  finished: ExitPlan[];
  idle: boolean;
  pendingMessages: boolean;
  flushLater(): void;
}

function fakeHost(
  over: Partial<Pick<FakeHost, "remote" | "idle" | "pendingMessages">> & { id?: string | null } = {},
): FakeHost {
  const queue: Array<() => void> = [];
  const host: FakeHost = {
    remote: over.remote ?? false,
    idle: over.idle ?? true,
    pendingMessages: over.pendingMessages ?? false,
    sent: [],
    notes: [],
    finished: [],
    isIdle: () => host.idle,
    hasPendingMessages: () => host.pendingMessages,
    sessionId: () => (over.id === null ? undefined : (over.id ?? "0198b1c2-0000-7000-8000-00000000abcd")),
    notify: message => void host.notes.push(message),
    sendPrompt: text => void host.sent.push(text),
    finish: plan => void host.finished.push(plan),
    later: fn => void queue.push(fn),
    flushLater: () => {
      for (const fn of queue.splice(0)) fn();
    },
  };
  return host;
}

const done = (text: string, stopReason = "stop") => ({ text, stopReason });

describe("command parsing", () => {
  test("queued forms are claimed, plain and unrelated ones are not", () => {
    expect(parseQueuedSwitch("/queue /switch-to-cloud")).toEqual({ direction: "cloud", cancel: false });
    expect(parseQueuedSwitch("  /queue   /switch-to-fleet  ")).toEqual({ direction: "cloud", cancel: false });
    expect(parseQueuedSwitch("-> /switch-to-local")).toEqual({ direction: "local", cancel: false });
    expect(parseQueuedSwitch("=>/switch-to-local cancel")).toEqual({ direction: "local", cancel: true });
    expect(parseQueuedSwitch("/switch-to-cloud")).toBeUndefined();
    expect(parseQueuedSwitch("/queue fix the bug /switch-to-cloud")).toBeUndefined();
    expect(parseQueuedSwitch("/queue /switch-to-cloudy")).toBeUndefined();
  });

  test("plain form maps fleet to the same direction as cloud", () => {
    expect(parsePlainSwitch("/switch-to-fleet")).toEqual({ direction: "cloud", cancel: false });
    expect(parsePlainSwitch("/switch-to-local cancel")).toEqual({ direction: "local", cancel: true });
    expect(parsePlainSwitch("/switch-to-mars")).toBeUndefined();
  });
});

describe("host direction", () => {
  test("each direction is refused only on the side it already is", () => {
    expect(refusal("cloud", true)).toBeString();
    expect(refusal("local", false)).toBeString();
    expect(refusal("cloud", false)).toBeUndefined();
    expect(refusal("local", true)).toBeUndefined();
  });

  test("linux or FLEET_ARM=1 is the fleet", () => {
    expect(isRemoteHost({}, "linux")).toBe(true);
    expect(isRemoteHost({ FLEET_ARM: "1" }, "darwin")).toBe(true);
    expect(isRemoteHost({}, "darwin")).toBe(false);
  });
});

describe("verdict", () => {
  test("only the last non-empty line counts", () => {
    expect(readVerdict("pushed a -> b\n\nSWITCH-READY\n")).toEqual({ kind: "ready" });
    expect(readVerdict("**SWITCH-READY**")).toEqual({ kind: "ready" });
    expect(readVerdict("SWITCH-READY\nbut then I found dirty files")).toEqual({ kind: "none" });
    expect(readVerdict("x\nSWITCH-BLOCKED: push rejected (no upstream)")).toEqual({
      kind: "blocked",
      reason: "push rejected (no upstream)",
    });
    expect(readVerdict("")).toEqual({ kind: "none" });
  });

  test("the final assistant message is joined from its text parts", () => {
    const messages = [
      { role: "assistant", content: [{ type: "text", text: "old" }] },
      { role: "user", content: "." },
      {
        role: "assistant",
        stopReason: "stop",
        content: [{ type: "thinking", thinking: "x" }, { type: "text", text: "a\n" }, {
          type: "text",
          text: "SWITCH-READY",
        }],
      },
    ];
    expect(finalAssistant(messages)).toEqual({ text: "a\nSWITCH-READY", stopReason: "stop" });
    expect(finalAssistant([])).toBeUndefined();
  });
});

describe("switch flow", () => {
  test("idle session runs the handoff turn at once and exits to the fleet on READY", () => {
    const c = new SwitchController();
    const host = fakeHost();
    c.request("cloud", host);
    expect(host.sent).toHaveLength(1);
    expect(c.phase).toBe("handoff");
    c.onAgentEnd(done("pushed\nSWITCH-READY"), host);
    expect(host.finished).toEqual([exitPlan("cloud", "0198b1c2-0000-7000-8000-00000000abcd")]);
    expect(host.finished[0]).toMatchObject({ kind: "resume-on-fleet" });
    expect(c.phase).toBe("exiting");
  });

  test("a busy session waits for the turn, then for queued messages, before the handoff", () => {
    const c = new SwitchController();
    const host = fakeHost({ idle: false });
    c.request("cloud", host);
    expect(host.sent).toHaveLength(0);
    expect(c.phase).toBe("pending");

    // Turn ends but another queued message starts straight away: stay pending.
    host.idle = false;
    c.onAgentEnd(done("first"), host);
    host.flushLater();
    expect(host.sent).toHaveLength(0);

    // Last turn ends with nothing queued: the handoff starts.
    host.idle = true;
    c.onAgentEnd(done("second"), host);
    host.flushLater();
    expect(host.sent).toHaveLength(1);
    expect(c.phase).toBe("handoff");
  });

  test("cancel clears a queued switch, so the next turn end starts nothing", () => {
    const c = new SwitchController();
    const host = fakeHost({ idle: false });
    c.request("cloud", host);
    c.cancel(host);
    host.idle = true;
    c.onAgentEnd(done("x"), host);
    host.flushLater();
    expect(host.sent).toHaveLength(0);
    expect(c.phase).toBe("none");
  });

  test("BLOCKED, a missing verdict, an abort and an error all leave the session running", () => {
    for (
      const final of [
        done("SWITCH-BLOCKED: push rejected"),
        done("all saved"),
        done("SWITCH-READY", "aborted"),
        done("SWITCH-READY", "error"),
        undefined,
      ]
    ) {
      const c = new SwitchController();
      const host = fakeHost();
      c.request("cloud", host);
      c.onAgentEnd(final, host);
      expect(host.finished).toHaveLength(0);
      expect(c.phase).toBe("none");
      expect(host.notes.at(-1)).toContain("still here");
    }
  });

  test("refuses the direction the session is already on, without a handoff turn", () => {
    const c = new SwitchController();
    const onFleet = fakeHost({ remote: true });
    c.request("cloud", onFleet);
    const onMac = fakeHost({ remote: false });
    c.request("local", onMac);
    expect(onFleet.sent).toHaveLength(0);
    expect(onMac.sent).toHaveLength(0);
    expect(c.phase).toBe("none");
  });

  test("a second request while one is active is refused and changes nothing", () => {
    const c = new SwitchController();
    const host = fakeHost();
    c.request("cloud", host);
    c.request("cloud", host);
    expect(host.sent).toHaveLength(1);
    expect(c.phase).toBe("handoff");
  });

  test("a session with no id yet cannot be switched", () => {
    const c = new SwitchController();
    const host = fakeHost({ id: null });
    c.request("cloud", host);
    expect(host.sent).toHaveLength(0);
    expect(c.phase).toBe("none");
  });

  test("from the fleet the exit plan hands the session back to the Mac", () => {
    const c = new SwitchController();
    const host = fakeHost({ remote: true });
    c.request("local", host);
    c.onAgentEnd(done("SWITCH-READY"), host);
    expect(host.finished[0]).toMatchObject({ kind: "return-to-mac", exitCode: SWITCH_TO_LOCAL_EXIT });
  });
});

describe("exit plan", () => {
  test("to the Mac: writes the marker ompr reads and returns exit code 75", () => {
    const markerPath = join(mkdtempSync(join(tmpdir(), "switch-")), "agent", "switch-to-local.json");
    const code = runExitPlan({ kind: "return-to-mac", sessionId: "abc", markerPath, exitCode: SWITCH_TO_LOCAL_EXIT });
    expect(code).toBe(75);
    expect(JSON.parse(readFileSync(markerPath, "utf8")).sessionId).toBe("abc");
  });

  test("to the fleet: runs the resume command and returns its status", () => {
    expect(runExitPlan({ kind: "resume-on-fleet", argv: ["sh", "-c", "exit 3"] })).toBe(3);
    expect(runExitPlan({ kind: "resume-on-fleet", argv: ["sh", "-c", "test \"$0\" = abc && exit 0; exit 9", "abc"] }))
      .toBe(0);
  });

  test("the resume command passes the session id and the \".\" prompt as separate arguments", () => {
    const plan = exitPlan("cloud", "sid with space");
    expect(plan).toMatchObject({ kind: "resume-on-fleet" });
    const argv = (plan as { argv: string[] }).argv;
    expect(argv.slice(-2)).toEqual(["sid with space", "."]);
    expect(argv[2]).not.toContain("sid with space");
  });
});

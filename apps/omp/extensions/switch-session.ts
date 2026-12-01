// /switch-to-cloud (alias /switch-to-fleet) and /switch-to-local move the running omp session
// between this Mac and the on-demand fleet box (backend.ai.lan.zachandaj.com).
//
// Flow: (1) wait for the current turn to finish, (2) run one handoff turn in which the model
// commits every repo it touched on a worktree branch and pushes to origin, then answers
// SWITCH-READY or SWITCH-BLOCKED, (3) on READY stop this omp and resume the same session on the
// other side. A BLOCKED or missing verdict leaves the session running here, untouched.
//
//   Mac -> fleet  this process, as it exits, runs `ompr --resume <id> "."` in the same terminal.
//   fleet -> Mac  this process writes ~/.omp/agent/switch-to-local.json and exits 75; the Mac's
//                 `ompr` (shell/zsh/vps.zsh) sees 75, reads the marker over ssh and runs
//                 `omp --resume <id> "."`, which takes the session back from Neon.
//
// `/queue /switch-to-cloud` (and `-> /switch-to-cloud`) work: omp refuses to queue an extension
// command, so the `input` hook claims that form and arms the same wait-for-the-turn path.
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";
import { spawnSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";

export type Direction = "cloud" | "local";

/** Exit status `ompr` reads as "resume this session on the Mac". EX_TEMPFAIL. */
export const SWITCH_TO_LOCAL_EXIT = 75;
export const SWITCH_TO_LOCAL_MARKER = join(homedir(), ".omp", "agent", "switch-to-local.json");

const COMMAND_NAMES: Record<string, Direction> = {
  "switch-to-cloud": "cloud",
  "switch-to-fleet": "cloud",
  "switch-to-local": "local",
};

export interface SwitchInput {
  direction: Direction;
  cancel: boolean;
}

const QUEUED_FORM = /^(?:\/queue\s+|->\s*|=>\s*)(\/switch-to-(?:cloud|fleet|local))(?:\s+(cancel))?\s*$/i;
const PLAIN_FORM = /^(\/switch-to-(?:cloud|fleet|local))(?:\s+(cancel))?\s*$/i;

function parse(match: RegExpMatchArray | null): SwitchInput | undefined {
  if (!match) return undefined;
  const direction = COMMAND_NAMES[match[1]!.slice(1).toLowerCase()];
  return direction ? { direction, cancel: Boolean(match[2]) } : undefined;
}

/** A switch command typed behind `/queue`, `->` or `=>`: omp cannot queue it, so the hook must. */
export function parseQueuedSwitch(text: string): SwitchInput | undefined {
  return parse(text.trim().match(QUEUED_FORM));
}

/** A bare `/switch-to-*` line. The registered commands handle these; kept for the tests. */
export function parsePlainSwitch(text: string): SwitchInput | undefined {
  return parse(text.trim().match(PLAIN_FORM));
}

/** The fleet box is Linux; the Mac is the front end. FLEET_ARM=1 forces the remote reading. */
export function isRemoteHost(env: NodeJS.ProcessEnv, platform: string): boolean {
  return env.FLEET_ARM === "1" || platform === "linux";
}

/** Why a direction cannot run on this host, or undefined when it can. */
export function refusal(direction: Direction, remote: boolean): string | undefined {
  if (direction === "cloud" && remote) return "This session is already on the fleet box.";
  if (direction === "local" && !remote) return "This session is already on the Mac.";
  return undefined;
}

export function handoffPrompt(direction: Direction): string {
  const [to, back] = direction === "cloud" ? ["the fleet box", "the Mac"] : ["the Mac", "the fleet box"];
  return [
    `SESSION SWITCH: this session is about to be stopped here and resumed on ${to}. Nothing on this machine will be reachable afterwards (not ${back}'s disk either), so nothing may exist only here. Do this now, in this turn, and start no new work:`,
    "",
    "1. For every git repository and worktree you changed in this session (check each one, including any that look clean), commit all work. Never commit on main/master or another protected branch: put it on a worktree branch (`wt switch -c <type/slug>`), stage by path, conventional commit message.",
    "2. Push every such branch to origin (`git push -u origin <branch>`). Verify each: `git status` is clean and nothing is ahead of its upstream.",
    "3. Anything that lives outside git (files outside a repo, a background job, a service, an unsaved decision): name it in your final message and stop what cannot survive the move.",
    "",
    "Your final message lists `repo path -> branch -> pushed commit`. Its last line is exactly `SWITCH-READY` when all of it is saved and pushed, or `SWITCH-BLOCKED: <one-line reason>` when it is not.",
    "",
    `After the move the next user message is just ".". When you see it, first run \`git fetch\` in each repo above, make sure its working copy is on the pushed branch tip (fast-forward pull if it is behind), then continue the work this session was doing.`,
  ].join("\n");
}

export type Verdict = { kind: "ready" } | { kind: "blocked"; reason: string } | { kind: "none" };

/** The verdict is the last non-empty line of the model's final message. */
export function readVerdict(text: string): Verdict {
  const last = text
    .split("\n")
    .map(line => line.trim())
    .filter(Boolean)
    .at(-1);
  if (!last) return { kind: "none" };
  const clean = last.replace(/^[`*_\s]+|[`*_\s]+$/g, "");
  if (clean === "SWITCH-READY") return { kind: "ready" };
  const blocked = clean.match(/^SWITCH-BLOCKED:\s*(.*)$/);
  if (blocked) return { kind: "blocked", reason: blocked[1]!.trim() || "no reason given" };
  return { kind: "none" };
}

/** What the process does once omp has torn itself down. */
export type ExitPlan =
  | { kind: "resume-on-fleet"; argv: string[] }
  | { kind: "return-to-mac"; sessionId: string; markerPath: string; exitCode: number };

export function exitPlan(direction: Direction, sessionId: string): ExitPlan {
  if (direction === "cloud") {
    // A login-less interactive zsh: `ompr` is a shell function from ~/.config/zsh/vps.zsh.
    return { kind: "resume-on-fleet", argv: ["zsh", "-ic", "ompr --resume \"$1\" \"$2\"", "zsh", sessionId, "."] };
  }
  return { kind: "return-to-mac", sessionId, markerPath: SWITCH_TO_LOCAL_MARKER, exitCode: SWITCH_TO_LOCAL_EXIT };
}

export interface FinalMessage {
  text: string;
  stopReason?: string;
}

/** The services the controller needs from omp; one object per event, built from its context. */
export interface Host {
  remote: boolean;
  isIdle(): boolean;
  hasPendingMessages(): boolean;
  sessionId(): string | undefined;
  notify(message: string, level: "info" | "warning" | "error"): void;
  sendPrompt(text: string): void;
  /** Arm the exit plan and shut omp down. */
  finish(plan: ExitPlan): void;
  /** Run `fn` after the current turn has unwound. */
  later(fn: () => void): void;
}

type State =
  | { phase: "none" }
  | { phase: "pending"; direction: Direction }
  | { phase: "handoff"; direction: Direction }
  | { phase: "exiting" };

export class SwitchController {
  #state: State = { phase: "none" };

  get phase(): State["phase"] {
    return this.#state.phase;
  }

  /** Start a switch now, or arm it for when the current turn (and anything queued) is done. */
  request(direction: Direction, host: Host): void {
    const why = refusal(direction, host.remote);
    if (why) return host.notify(why, "warning");
    if (this.#state.phase !== "none") {
      const what = this.#state.phase === "pending" ? "queued; `/switch-to-cloud cancel` clears it" : "in progress";
      return host.notify(`A switch is already ${what}.`, "warning");
    }
    if (!host.sessionId()) return host.notify("This session has no id yet; send a message first.", "warning");
    if (host.isIdle() && !host.hasPendingMessages()) return this.#startHandoff(direction, host);
    this.#state = { phase: "pending", direction };
    host.notify(
      `Switch to ${direction === "cloud" ? "the fleet" : "the Mac"} queued: it starts when the current turn finishes.`,
      "info",
    );
  }

  cancel(host: Host): void {
    if (this.#state.phase === "pending") {
      this.#state = { phase: "none" };
      host.notify("Queued switch cancelled.", "info");
    } else if (this.#state.phase === "handoff") {
      host.notify("The handoff turn is running; press Esc to abort it and stay here.", "info");
    } else {
      host.notify("No switch is queued.", "info");
    }
  }

  /** Called on every agent_end with the last assistant message of the run. */
  onAgentEnd(final: FinalMessage | undefined, host: Host): void {
    const state = this.#state;
    if (state.phase === "pending") {
      const retry = (): void => {
        if (this.#state !== state) return;
        if (host.isIdle() && !host.hasPendingMessages()) this.#startHandoff(state.direction, host);
        // else another turn is running; its agent_end tries again.
      };
      host.later(retry);
      return;
    }
    if (state.phase !== "handoff") return;
    this.#state = { phase: "none" };
    if (!final || final.stopReason === "aborted" || final.stopReason === "error") {
      return host.notify("Switch abandoned: the handoff turn did not finish. The session is still here.", "warning");
    }
    const verdict = readVerdict(final.text);
    if (verdict.kind === "blocked") {
      return host.notify(`Switch abandoned: ${verdict.reason}. The session is still here.`, "warning");
    }
    if (verdict.kind === "none") {
      return host.notify(
        "Switch abandoned: the handoff turn ended without SWITCH-READY. The session is still here.",
        "warning",
      );
    }
    const sessionId = host.sessionId();
    if (!sessionId) return host.notify("Switch abandoned: the session id is gone.", "error");
    this.#state = { phase: "exiting" };
    host.notify(`Work saved. Moving ${sessionId} to ${state.direction === "cloud" ? "the fleet" : "the Mac"}…`, "info");
    host.finish(exitPlan(state.direction, sessionId));
  }

  #startHandoff(direction: Direction, host: Host): void {
    this.#state = { phase: "handoff", direction };
    host.notify(
      `Saving all work (commit + push) before moving to ${direction === "cloud" ? "the fleet" : "the Mac"}…`,
      "info",
    );
    host.sendPrompt(handoffPrompt(direction));
  }
}

/** Runs once, after omp's own teardown has flushed the session. */
export function runExitPlan(plan: ExitPlan): number | undefined {
  if (plan.kind === "return-to-mac") {
    mkdirSync(dirname(plan.markerPath), { recursive: true });
    writeFileSync(plan.markerPath, `${JSON.stringify({ sessionId: plan.sessionId, at: new Date().toISOString() })}\n`);
    return plan.exitCode;
  }
  const [cmd, ...args] = plan.argv;
  const result = spawnSync(cmd!, args, { stdio: "inherit" });
  return result.status ?? 1;
}

interface AssistantLike {
  role?: string;
  stopReason?: string;
  content?: unknown;
}

export function finalAssistant(messages: readonly unknown[] | undefined): FinalMessage | undefined {
  const last = [...(messages ?? [])].reverse().find((m): m is AssistantLike =>
    (m as AssistantLike)?.role === "assistant"
  );
  if (!last) return undefined;
  const content = last.content;
  const text = typeof content === "string"
    ? content
    : Array.isArray(content)
    ? content.map(part => (part?.type === "text" ? String(part.text ?? "") : "")).join("")
    : "";
  return { text, stopReason: last.stopReason };
}

interface Ctx {
  isIdle(): boolean;
  hasPendingMessages(): boolean;
  shutdown(): void;
  sessionManager: { getSessionId(): string | undefined };
  ui: { notify(message: string, type?: "info" | "warning" | "error"): void };
}

export default function switchSession(pi: ExtensionAPI): void {
  const controller = new SwitchController();
  const remote = isRemoteHost(process.env, process.platform);
  let armed: ExitPlan | undefined;

  const hostFor = (ctx: Ctx): Host => ({
    remote,
    isIdle: () => ctx.isIdle(),
    hasPendingMessages: () => ctx.hasPendingMessages(),
    sessionId: () => ctx.sessionManager.getSessionId(),
    notify: (message, level) => ctx.ui.notify(message, level),
    sendPrompt: text => pi.sendUserMessage(text),
    finish: plan => {
      armed = plan;
      ctx.shutdown();
    },
    later: fn => void setTimeout(fn, 50),
  });

  process.on("exit", () => {
    if (!armed) return;
    const plan = armed;
    armed = undefined;
    try {
      const code = runExitPlan(plan);
      if (code !== undefined) process.exitCode = code;
    } catch (error) {
      process.stderr.write(`switch-session: ${error instanceof Error ? error.message : String(error)}\n`);
      process.exitCode = 1;
    }
  });

  for (const [name, direction] of Object.entries(COMMAND_NAMES)) {
    pi.registerCommand(name, {
      description: direction === "cloud"
        ? "Save all work (commit + push), then move this session to the fleet box. `cancel` clears a queued switch."
        : "Save all work (commit + push), then move this session back to the Mac. `cancel` clears a queued switch.",
      handler: (args: string, ctx: Ctx) => {
        const host = hostFor(ctx);
        if (args.trim().toLowerCase() === "cancel") return controller.cancel(host);
        controller.request(direction, host);
      },
    });
  }

  pi.on("input", (event: { text: string }, ctx: Ctx) => {
    const queued = parseQueuedSwitch(event.text);
    if (!queued) return undefined;
    const host = hostFor(ctx);
    if (queued.cancel) controller.cancel(host);
    else controller.request(queued.direction, host);
    return { handled: true };
  });

  pi.on("agent_end", (event: { messages?: readonly unknown[] }, ctx: Ctx) => {
    controller.onAgentEnd(finalAssistant(event.messages), hostFor(ctx));
  });
}

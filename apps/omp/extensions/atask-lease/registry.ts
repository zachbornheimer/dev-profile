import { createHash, randomBytes } from "node:crypto";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SECRET_BYTES = 32;
const PRIVATE_DIRECTORY = 0o700;
const PRIVATE_FILE = 0o600;
const incarnation = randomBytes(SECRET_BYTES).toString("hex");
const processRoots = new Set<string>();
function reclaimRootsOnExit(): void {
  for (const root of processRoots) rmSync(root, { recursive: true, force: true });
}
process.once("exit", reclaimRootsOnExit);
export type Registration = Readonly<{ session: string }>;

type ActivationProof = {
  session: string;
  pid: number;
  incarnation: string;
  capability: string;
};

function privateRoot(current: string | undefined): string {
  if (current) return current;
  const root = mkdtempSync(join(tmpdir(), "atask-runtime-"));
  chmodSync(root, PRIVATE_DIRECTORY);
  processRoots.add(root);
  return root;
}

function proofPath(root: string, session: string): string {
  const digest = createHash("sha256").update(session).digest("hex");
  return join(root, `${digest}.json`);
}

function writeExclusiveProof(path: string, session: string): void {
  const proof: ActivationProof = {
    session,
    pid: process.pid,
    incarnation,
    capability: randomBytes(SECRET_BYTES).toString("hex"),
  };
  writeFileSync(path, JSON.stringify(proof), { mode: PRIVATE_FILE, flag: "wx" });
}
export class Registry {
  #root: string | undefined;
  #held = new Map<string, Registration>();

  get root(): string {
    this.#root = privateRoot(this.#root);
    return this.#root;
  }

  owns(session: string): boolean {
    return this.#held.has(session);
  }

  activate(session: string): Registration | undefined {
    if (this.#held.has(session)) return undefined;
    const registration = Object.freeze({ session });
    writeExclusiveProof(proofPath(this.root, session), session);
    this.#held.set(session, registration);
    return registration;
  }

  revoke(registration: Registration): void {
    if (this.#held.get(registration.session) !== registration) return;
    rmSync(proofPath(this.root, registration.session), { force: true });
    this.#held.delete(registration.session);
  }
}

export const runtimeRegistry = new Registry();

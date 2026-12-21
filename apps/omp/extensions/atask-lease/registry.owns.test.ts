import { expect, test } from "bun:test";
import { Registry } from "./registry.ts";

test("owns is true only between activate and revoke", () => {
  const registry = new Registry();
  const session = `owns-test-${crypto.randomUUID()}`;
  expect(registry.owns(session)).toBe(false);
  const registration = registry.activate(session);
  expect(registration).toBeDefined();
  expect(registry.owns(session)).toBe(true);
  expect(registry.owns(`${session}-other`)).toBe(false);
  registry.revoke(registration!);
  expect(registry.owns(session)).toBe(false);
});

import { createHash } from "node:crypto";
import { chmodSync, mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

// Each node:test file runs in its own process. Share immutable command bodies within
// that process while each scenario keeps its own writable RUNNER_TEMP and logs.
let fixtureRoot;
const fixtures = new Map();

export function fixtureScript(name, body, { executable = true } = {}) {
  const key = `${name}\0${body}\0${executable}`;
  if (fixtures.has(key)) return fixtures.get(key);
  fixtureRoot ??= mkdtempSync(join(tmpdir(), "mado-release-fakes-"));
  const directory = join(fixtureRoot, createHash("sha256").update(key).digest("hex"));
  mkdirSync(directory);
  const path = join(directory, name);
  writeFileSync(path, body);
  chmodSync(path, executable ? 0o555 : 0o444);
  fixtures.set(key, path);
  return path;
}

export function linkFakeScript(directory, name, body) {
  const path = fixtureScript(name, body);
  symlinkSync(path, join(directory, name));
}

process.on("exit", () => {
  if (fixtureRoot) rmSync(fixtureRoot, { recursive: true, force: true });
});

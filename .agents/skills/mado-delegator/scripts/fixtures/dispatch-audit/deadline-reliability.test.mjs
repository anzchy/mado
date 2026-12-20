import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { resolveFixtureRoot } from '../../fixture-root.mjs';

// #1159: one fixture root per file, outside /tmp and the checkout, checked once here; fixtures go under it.
let fixtureRoot;
before(() => { fixtureRoot = resolveFixtureRoot().root; });

// Run the real T2 fixture with deliberately slow fake-herdr startup. Its 0.05-second cap must still produce
// a valid, fail-closed assertion result when the first post-clear read cannot finish.
if (process.env.MADO_I1074_NESTED !== '1') test('#1074 T2 remains valid when a fake screen read starts slowly', t => {
  const dir = fs.mkdtempSync(path.join(fixtureRoot, 'mado-i1074-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const preload = path.join(dir, 'slow-read.cjs');
  fs.writeFileSync(preload, `
const scenario = JSON.parse(process.env.MADO_FIXTURE_OPUS || '{}');
if (process.argv[1]?.endsWith('/herdr') && process.argv[2] === 'pane' && process.argv[3] === 'read' &&
    scenario.afterClearPercent === 12) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 150);
}
`);
  const target = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../dispatch-audit.test.mjs');
  // The nested dispatch-audit fixtures use os.tmpdir(); point it at the checked root (#1159).
  const childEnv = { ...process.env, MADO_I1074_NESTED: '1', NODE_OPTIONS: `--require=${preload}`, TMPDIR: fixtureRoot };
  for (const key of Object.keys(childEnv)) if (key.startsWith('NODE_TEST_')) delete childEnv[key];
  const r = spawnSync(process.execPath, ['--test', '--test-name-pattern=#1019 T2', target], {
    env: childEnv,
    encoding: 'utf8', timeout: 10000,
  });
  assert.equal(r.status, 0, `${r.stderr}\n${r.stdout}`);
  assert.match(r.stdout + r.stderr, /tests 1\b/);
  assert.match(r.stdout + r.stderr, /pass 1\b/);
});

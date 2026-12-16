import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { runBatches } from './node-batches.mjs';

const HEAD = 'a'.repeat(40), BASE = 'b'.repeat(40);
function fixture({ files = ['a.test.mjs', 'b.test.mjs', 'c.test.mjs'], exceptions = [], outcomes = [] } = {}) {
  const dir = mkdtempSync(path.join(tmpdir(), 'node-batches-'));
  let tick = 0, identity = { head: HEAD, base: BASE, clean: true };
  let selected = { files, exceptions };
  const calls = [];
  const deps = {
    now: () => tick,
    inspect: async () => identity,
    select: async () => selected,
    runBatch: async ({ batch, timeoutMs, command, env }) => {
      calls.push({ batch, timeoutMs, command, env });
      const outcome = outcomes.shift() ?? {};
      tick += outcome.elapsed ?? 5;
      if (outcome.mutate) outcome.mutate({ setIdentity: value => identity = value, setSelection: value => selected = value });
      if (!outcome.noStatus) writeFileSync(env.MADO_HEAVY_STATUS_PATH, outcome.statusText ?? JSON.stringify(outcome.status ?? {
        id: 'fixture', supervisor: 123, cleanup: outcome.cleanup ?? 'complete',
        commandExit: outcome.exitCode ?? 0, timedOut: false, drainExpired: false,
      }) + '\n');
      return { exitCode: outcome.exitCode ?? 0, output: outcome.output ?? `✔ fixture (${1}ms)\nℹ tests 1\nℹ suites 0\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 0\nℹ todo 0\nℹ duration_ms 1\n`, cleanup: outcome.cleanup ?? 'complete' };
    },
  };
  return { dir, deps, calls, advance: ms => { tick += ms; }, dispose: () => rmSync(dir, { recursive: true, force: true }) };
}
async function run(f, overrides = {}) {
  return runBatches({ root: '/fixture', head: HEAD, base: BASE, batchSize: 2, budgetMs: 30,
    evidenceRoot: f.dir, deps: f.deps, ...overrides });
}
test('serial batches cover frozen order and write one complete candidate', async () => {
  const f = fixture();
  try {
    const result = await run(f);
    assert.equal(result.outcome, 'candidate-success');
    assert.deepEqual(f.calls.map(c => c.batch.files), [['a.test.mjs', 'b.test.mjs'], ['c.test.mjs']]);
    assert(f.calls.every(c => c.command.slice(0, 5).join(' ') === 'scripts/heavy-lock.sh env -u MADO_HEAVY_LOCK_HELD -u'));
    assert(f.calls[1].timeoutMs < f.calls[0].timeoutMs);
    assert.equal(readdirSync(f.dir).length, 1);
    assert.equal(JSON.parse(readFileSync(path.join(f.dir, result.attempt, 'result.json'))).outcome, 'candidate-success');
  } finally { f.dispose(); }
});
test('rejects changed identity or selection between batches', async () => {
  for (const mutate of [
    ({ setIdentity }) => setIdentity({ head: 'c'.repeat(40), base: BASE, clean: true }),
    ({ setIdentity }) => setIdentity({ head: HEAD, base: BASE, clean: false }),
    ({ setSelection }) => setSelection({ files: ['a.test.mjs'], exceptions: [] }),
  ]) {
    const f = fixture({ outcomes: [{ mutate }] });
    try { const r = await run(f); assert.equal(r.outcome, 'failed'); assert.equal(f.calls.length, 1); } finally { f.dispose(); }
  }
});
test('rejects missing, duplicate, and changed exception inputs before execution', async () => {
  for (const files of [[], ['a.test.mjs', 'a.test.mjs']]) {
    const f = fixture({ files });
    try { assert.equal((await run(f)).outcome, 'failed'); assert.equal(f.calls.length, 0); } finally { f.dispose(); }
  }
  const f = fixture({ outcomes: [{ mutate: ({ setSelection }) => setSelection({ files: ['a.test.mjs', 'b.test.mjs', 'c.test.mjs'], exceptions: ['skip.test.mjs'] }) }] });
  try { assert.equal((await run(f)).outcome, 'failed'); assert.equal(f.calls.length, 1); } finally { f.dispose(); }
});
test('keeps first batch failure, lock wait 75, execution 124, and truncated output', async () => {
  for (const outcome of [{ exitCode: 1 }, { exitCode: 75 }, { exitCode: 124 }, { output: '✔ fixture (1ms)\n' }]) {
    const f = fixture({ outcomes: [outcome] });
    try { const r = await run(f); assert.equal(r.outcome, 'failed'); assert.equal(f.calls.length, 1); assert.equal(r.batches[0].exitCode, outcome.exitCode ?? 0); } finally { f.dispose(); }
  }
});
test('whole-round budget does not reset for second batch', async () => {
  const f = fixture({ outcomes: [{ elapsed: 31 }] });
  try { const r = await run(f); assert.equal(r.outcome, 'failed'); assert.equal(f.calls.length, 1); } finally { f.dispose(); }
});
test('cancellation, incomplete cleanup and contradictory supervisor records refuse success', async () => {
  for (const outcome of [{ exitCode: 130 }, { cleanup: 'incomplete' }, { noStatus: true },
    { statusText: '{"id":"fixture","supervisor":123,"cleanup":"incomplete","cleanup":"complete","commandExit":0,"timedOut":false,"drainExpired":false}\n' },
    { status: { id: 'fixture', supervisor: 123, cleanup: 'complete', commandExit: 0, timedOut: false, drainExpired: true } },
    { status: { id: 'fixture', supervisor: 123, cleanup: 'complete', commandExit: 1, timedOut: false, drainExpired: false } },
    { status: { id: 'fixture', supervisor: 123, cleanup: 'complete', commandExit: null, timedOut: false, drainExpired: false } },
    { status: { id: 'fixture', supervisor: 123, cleanup: 'complete', commandExit: 0, timedOut: true, drainExpired: false } }]) {
    const f = fixture({ outcomes: [outcome] });
    try { assert.equal((await run(f)).outcome, 'failed'); assert.equal(f.calls.length, 1); } finally { f.dispose(); }
  }
});
test('checks the budget after the last identity boundary', async () => {
  const f = fixture();
  const original = f.deps.inspect;
  let checks = 0;
  f.deps.inspect = async root => {
    checks++;
    if (checks === 6) f.advance(21);
    return original(root);
  };
  try {
    const r = await run(f);
    assert.equal(r.outcome, 'failed');
    assert.match(r.reason, /budget/);
    assert.equal(f.calls.length, 2);
  } finally { f.dispose(); }
});
test('each attempt uses a fresh evidence directory', async () => {
  const f = fixture();
  try { const a = await run(f), b = await run(f); assert.notEqual(a.attempt, b.attempt); assert.equal(readdirSync(f.dir).length, 2); } finally { f.dispose(); }
});
test('refuses inherited lock context before spawning a batch', async () => {
  const f = fixture();
  const prior = process.env.MADO_HEAVY_LOCK_HELD;
  process.env.MADO_HEAVY_LOCK_HELD = '1';
  try {
    const r = await run(f);
    assert.equal(r.outcome, 'failed');
    assert.match(r.reason, /inherited heavy-lock/);
    assert.equal(f.calls.length, 0);
  } finally {
    if (prior === undefined) delete process.env.MADO_HEAVY_LOCK_HELD;
    else process.env.MADO_HEAVY_LOCK_HELD = prior;
    f.dispose();
  }
});

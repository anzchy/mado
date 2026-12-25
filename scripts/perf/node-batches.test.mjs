import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync, mkdirSync, cpSync, chmodSync, realpathSync, symlinkSync, existsSync, lstatSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { runBatches } from './node-batches.mjs';

const HEAD = 'a'.repeat(40), BASE = 'b'.repeat(40);
const lockHandoff = ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD'];
const sourceRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
function fixture({ files = ['a.test.mjs', 'b.test.mjs', 'c.test.mjs'], exceptions = [], outcomes = [] } = {}) {
  const dir = mkdtempSync(path.join(tmpdir(), 'node-batches-'));
  let tick = 0, identity = { head: HEAD, base: BASE, originMain: BASE, clean: true };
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
      if (outcome.output === undefined) {
        const n = batch.files.length;
        outcome.output = `✔ fixture (1ms)\nℹ tests ${n}\nℹ suites 0\nℹ pass ${n}\nℹ fail 0\nℹ cancelled 0\nℹ skipped 0\nℹ todo 0\nℹ duration_ms 1\n`;
      }
      const summaryPath = command.find(arg => arg.startsWith('--test-reporter-destination=') && !arg.endsWith('stdout'))?.split('=').slice(1).join('=');
      if (outcome.timingText !== undefined) writeFileSync(env.MADO_NODE_TIMING_PATH, outcome.timingText);
      if (summaryPath) {
        const counts = n => ({ tests:n, failed:0, passed:n, cancelled:0, skipped:0, todo:0, topLevel:n, suites:0 });
        const records = batch.files.map(file => ({ type:'test:summary', data:{ file:path.resolve('/fixture', file), success:true, counts:counts(1), duration_ms:1 } }));
        records.push({ type:'test:summary', data:{ file:null, success:true, counts:counts(batch.files.length), duration_ms:1 } });
        writeFileSync(summaryPath, records.map(item => JSON.stringify(item)).join('\n') + '\n');
      }
      if (env.MADO_HEAVY_STATUS_PATH) {
      if (!outcome.noStatus) writeFileSync(env.MADO_HEAVY_STATUS_PATH, outcome.statusText ?? JSON.stringify(outcome.status ?? {
        id: 'fixture', supervisor: 123, cleanup: outcome.cleanup ?? 'complete',
        commandExit: outcome.exitCode ?? 0, timedOut: false, drainExpired: false,
      }) + '\n');
      }
      const privateID = '1'.repeat(32), supervisorPid = 123;
      const privateBegin = { kind:'begin', id:privateID, supervisor:supervisorPid };
      const privateEnd = { kind:'status', id:privateID, supervisor:supervisorPid,
        cleanup:outcome.status?.cleanup ?? outcome.cleanup ?? 'complete',
        commandExit:outcome.status?.commandExit ?? outcome.exitCode ?? 0,
        timedOut:outcome.status?.timedOut ?? false, drainExpired:outcome.status?.drainExpired ?? false };
      privateBegin.id = privateEnd.id = calls.length.toString(16).padStart(32, '0');
      if (outcome.status && Object.hasOwn(outcome.status, 'commandExit')) privateEnd.commandExit = outcome.status.commandExit;
      const attestation = outcome.noStatus ? '' : JSON.stringify(privateBegin) + '\n' +
        (outcome.statusText ?? JSON.stringify(privateEnd) + '\n');
      return { exitCode: outcome.exitCode ?? 0, output: outcome.output ?? `✔ fixture (${1}ms)\nℹ tests 1\nℹ suites 0\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 0\nℹ todo 0\nℹ duration_ms 1\n`, cleanup: outcome.cleanup ?? 'complete',
        attestation, supervisorPid };
    },
  };
  return { dir, deps, calls, advance: ms => { tick += ms; }, dispose: () => rmSync(dir, { recursive: true, force: true }) };
}
async function run(f, overrides = {}) {
  const prior = lockHandoff.map(name => process.env[name]);
  for (const name of lockHandoff) delete process.env[name];
  try {
    return await runBatches({ root: '/fixture', head: HEAD, base: BASE, batchSize: 2, budgetMs: 30,
      evidenceRoot: f.dir, deps: f.deps, ...overrides });
  } finally {
    lockHandoff.forEach((name, index) => {
      if (prior[index] === undefined) delete process.env[name];
      else process.env[name] = prior[index];
    });
  }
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
test('WI-2 rejects origin/main tip drift even when the merge base stays fixed', async () => {
  const f = fixture({ outcomes: [{ mutate: ({ setIdentity }) => setIdentity({
    head: HEAD, base: BASE, originMain: 'c'.repeat(40), clean: true,
  }) }] });
  try {
    const result = await run(f);
    assert.equal(result.outcome, 'failed');
    assert.match(result.reason, /identity changed/);
    assert.equal(f.calls.length, 1);
  } finally { f.dispose(); }
});
test('WI-2 preserves real timing events, duplicate case identities and measured intervals', async () => {
  const counts = { tests: 2, suites: 0, passed: 2, failed: 0, cancelled: 0, skipped: 0, todo: 0, topLevel: 2 };
  const event = (type, file, duration_ms) => ({ type, file, name: 'same', nesting: 0, kind: 'test', ...(duration_ms === undefined ? {} : { duration_ms }) });
  const timingText = [event('start', 'a.test.mjs'), event('pass', 'a.test.mjs', 3),
    event('start', 'b.test.mjs'), event('pass', 'b.test.mjs', 4),
    { type: 'summary', success: true, duration_ms: 7, counts }].map(x => JSON.stringify(x)).join('\n') + '\n';
  const f = fixture({ files: ['a.test.mjs', 'b.test.mjs'], outcomes: [{ timingText }] });
  try {
    const result = await run(f);
    assert.equal(result.outcome, 'candidate-success');
    assert.ok(result.diagnostics, 'timing diagnostics must exist');
    assert.equal(result.diagnostics.complete, true);
    assert.deepEqual(result.diagnostics.cases.map(x => [x.name, x.file, x.occurrence]),
      [['same', 'a.test.mjs', 1], ['same', 'b.test.mjs', 1]]);
    assert.deepEqual(result.diagnostics.top15.map(x => x.file), ['b.test.mjs', 'a.test.mjs']);
    assert.equal(result.batches[0].wallMs, 5);
    assert.equal(result.batches[0].betweenMs, 0);
    assert.equal(result.diagnostics.lastProgress.name, 'same');
  } finally { f.dispose(); }
});
test('WI-2 timing corruption warns but cannot mask a completed test result or an actual failure', async () => {
  for (const [outcome, expected] of [[{ timingText: '{corrupt\n' }, 'candidate-success'],
    [{ timingText: '{corrupt\n', exitCode: 75 }, 'failed']]) {
    const f = fixture({ files: ['a.test.mjs'], outcomes: [outcome] });
    try {
      const result = await run(f);
      assert.equal(result.outcome, expected);
      assert.ok(result.diagnostics, 'timing diagnostics must exist');
      assert.equal(result.diagnostics.complete, false);
      assert(result.diagnostics.warnings.length > 0);
      if (expected === 'failed') assert.match(result.reason, /exit 75/);
    } finally { f.dispose(); }
  }
});
test('WI-2b incomplete timing retains its last observed progress', async () => {
  const timingText = [
    { type: 'start', file: 'a.test.mjs', name: 'started', nesting: 0, kind: 'test' },
    { type: 'pass', file: 'a.test.mjs', name: 'last observed', nesting: 0, kind: 'test', duration_ms: 2 },
  ].map(x => JSON.stringify(x)).join('\n') + '\n';
  const f = fixture({ files: ['a.test.mjs'], outcomes: [{ timingText }] });
  try {
    const result = await run(f);
    assert.equal(result.outcome, 'candidate-success');
    assert.ok(result.diagnostics, 'timing diagnostics must exist');
    assert.equal(result.diagnostics.complete, false);
    assert.deepEqual(result.diagnostics.lastProgress, { file: 'a.test.mjs', name: 'last observed', type: 'pass' });
    assert.equal(result.diagnostics.warnings.length, 1);
  } finally { f.dispose(); }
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
  const prior = lockHandoff.map(name => process.env[name]);
  for (const name of lockHandoff) delete process.env[name];
  try {
    for (const name of lockHandoff) {
      const f = fixture();
      process.env[name] = '1';
      try {
        const r = await runBatches({ root: '/fixture', head: HEAD, base: BASE, batchSize: 2, budgetMs: 30,
          evidenceRoot: f.dir, deps: f.deps });
        assert.equal(r.outcome, 'failed', name);
        assert.match(r.reason, /inherited heavy-lock/, name);
        assert.equal(f.calls.length, 0, name);
      } finally {
        delete process.env[name];
        f.dispose();
      }
    }
  } finally {
    lockHandoff.forEach((name, index) => {
      if (prior[index] === undefined) delete process.env[name];
      else process.env[name] = prior[index];
    });
  }
});

// The CLI tests use the real selector and Git checks, but replace only the
// heavy-lock executable in an isolated repository. They never enter a shared lock.
const fakeSupervisor = String.raw`#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');
const root = process.cwd();
const mode = process.env.FAKE_BATCH_MODE || 'ok';
if (mode === 'hang') Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
const files = process.argv.slice(2).filter(arg => arg.endsWith('.test.mjs'));
fs.appendFileSync(path.join(root, '.build', 'invocations.jsonl'), JSON.stringify({ mode, files, args: process.argv.slice(2) }) + '\n');
const index = fs.readFileSync(path.join(root, '.build', 'invocations.jsonl'), 'utf8').trim().split('\n').length;
if (mode === 'split-utf8') {
  const bytes = Buffer.from('进度 UTF8\n');
  fs.writeSync(1, bytes.subarray(0, 1));
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  fs.writeSync(1, bytes.subarray(1));
}
if (mode === 'mutate-tree' && index === 1) fs.appendFileSync(path.join(root, files[0]), '\n// changed between batches\n');
const status = {
  id: mode === 'wrong-identity' ? 'foreign-run' : 'fixture-' + index,
  supervisor: mode === 'wrong-identity' ? process.pid + 10000 : process.pid,
  cleanup: 'complete', commandExit: mode === 'fail' ? 1 : 0,
  timedOut: false, drainExpired: false,
};
if (process.env.MADO_HEAVY_STATUS_PATH && mode !== 'missing-status') {
  let source = JSON.stringify(status) + '\n';
  if (mode === 'duplicate-status') source = source.replace('"cleanup":"complete"', '"cleanup":"incomplete","cleanup":"complete"');
  if (mode === 'extra-status') source = source.replace('"drainExpired":false', '"drainExpired":false,"extra":1');
  fs.writeFileSync(process.env.MADO_HEAVY_STATUS_PATH, source);
}
if (process.env.MADO_HEAVY_ATTEST_FD && mode !== 'missing-private') {
  const id = index.toString(16).padStart(32, '0');
  const pid = mode === 'wrong-identity' ? process.pid + 10000 : process.pid;
  const begin = {kind:'begin',id,supervisor:pid};
  const end = {kind:'status',id:mode === 'wrong-private-id' ? 'f'.repeat(32) : id,supervisor:pid,
    cleanup:mode === 'incomplete-private' ? 'incomplete' : 'complete',
    commandExit:mode === 'contradict-exit' ? 1 : mode === 'fail' ? 1 : 0,
    timedOut:mode === 'timeout-private',drainExpired:mode === 'drain-private'};
  if (mode === 'repeat-private-id') begin.id = end.id = 'a'.repeat(32);
  let source = JSON.stringify(begin) + '\n' + JSON.stringify(end) + '\n';
  if (mode === 'duplicate-private') source += JSON.stringify(end) + '\n';
  if (mode === 'extra-private') source = source.replace('"drainExpired":false', '"drainExpired":false,"extra":1');
  fs.writeSync(Number(process.env.MADO_HEAVY_ATTEST_FD), source);
}
const executed = mode === 'omit-second' ? files.slice(0, 1) : files;
const destinations = process.argv.slice(2).filter(arg => arg.startsWith('--test-reporter-destination='));
const summaryPath = destinations.at(-1)?.slice('--test-reporter-destination='.length);
const counts = n => ({tests:n,failed:0,passed:n,cancelled:0,skipped:0,todo:0,topLevel:n,suites:0});
let summaries = executed.map(file => ({type:'test:summary',data:{success:true,counts:counts(1),duration_ms:1,file:path.resolve(root,file)}}));
if (mode === 'reverse-file-summaries') summaries.reverse();
if (mode === 'alias-file-summary' || mode === 'alias-duplicate-summary') {
  const alias = path.join(root, '.build', 'root-alias');
  fs.symlinkSync(root, alias);
  summaries[0] = {...summaries[0], data:{...summaries[0].data,file:path.join(alias,files[0])}};
  if (mode === 'alias-duplicate-summary') summaries[1] = {...summaries[1],data:{...summaries[1].data,file:path.resolve(root,files[0])}};
}
if (mode === 'different-suites') summaries[0] = {...summaries[0],data:{...summaries[0].data,counts:{...counts(2),suites:1,topLevel:1}}};
if (mode === 'missing-file-summary') summaries = summaries.slice(0, 1);
if (mode === 'extra-file-summary') summaries.push({type:'test:summary',data:{success:true,counts:counts(1),duration_ms:1,file:path.resolve(root,'scripts/perf/extra.test.mjs')}});
if (mode === 'duplicate-file-summary') summaries.push(summaries[0]);
if (mode === 'wrong-file-summary') summaries[0] = {...summaries[0],data:{...summaries[0].data,file:path.resolve(root,'scripts/perf/wrong.test.mjs')}};
let count = mode === 'omit-second' ? files.length : executed.length;
if (mode === 'different-suites') count = 3;
if (mode === 'zero-tests') count = 0;
let total = {type:'test:summary',data:{success:true,counts:counts(mode === 'total-mismatch' ? count + 1 : count),duration_ms:1}};
total = {...total, data:{file:null, ...total.data}};
if (mode === 'different-suites') total = {...total,data:{...total.data,counts:{...counts(3),suites:1,topLevel:2}}};
if (mode === 'all-skipped') {
  summaries = summaries.map(item => ({...item,data:{...item.data,counts:{...item.data.counts,passed:0,skipped:1}}}));
  total = {...total,data:{...total.data,counts:{...total.data.counts,passed:0,skipped:count}}};
}
if (mode !== 'missing-global') summaries.push(total);
if (mode === 'duplicate-global') summaries.push(total);
if (summaryPath) fs.writeFileSync(summaryPath, summaries.map(item => JSON.stringify(item)).join('\n') + '\n');
for (const file of executed) process.stdout.write('✔ ' + path.basename(file) + ' (1ms)\n');
process.stdout.write('ℹ tests ' + count + '\n');
if (mode === 'duplicate-count') process.stdout.write('ℹ tests ' + count + '\n');
process.stdout.write('ℹ suites ' + (mode === 'different-suites' ? 1 : 0) + '\nℹ pass ' + (mode === 'bad-count' ? count - 1 : mode === 'all-skipped' ? 0 : count) + '\nℹ fail 0\nℹ cancelled 0\nℹ skipped ' + (mode === 'all-skipped' ? count : 0) + '\nℹ todo 0\nℹ duration_ms 1\n');
process.exitCode = mode === 'fail' ? 1 : 0;
if (mode === 'exit75') process.exitCode = 75;
if (mode === 'exit124') process.exitCode = 124;
`;
function gitFixture() {
  const dir = realpathSync(mkdtempSync(path.join(tmpdir(), 'node-batches-cli-')));
  const copy = file => {
    const target = path.join(dir, file);
    mkdirSync(path.dirname(target), { recursive: true });
    cpSync(path.join(sourceRoot, file), target);
  };
  for (const file of [
    'scripts/perf/node-batches.mjs',
    'scripts/ci/native-inputs.mjs',
    '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs',
    '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json',
    '.agents/skills/mado-verify/scripts/gate-policy.mjs',
    '.agents/skills/mado-verify/scripts/app-facing-rules.mjs',
  ]) copy(file);
  for (const file of ['scripts/perf/node-timing.mjs', 'scripts/perf/node-timing-reporter.mjs'])
    if (existsSync(path.join(sourceRoot, file))) copy(file);
  if (process.env.MADO_BATCHES_MUTANT_SOURCE)
    cpSync(process.env.MADO_BATCHES_MUTANT_SOURCE, path.join(dir, 'scripts/perf/node-batches.mjs'));
  const supervisor = path.join(dir, 'scripts/heavy-lock.sh');
  if (process.env.MADO_BATCHES_FRESH_FAKE === '1') {
  writeFileSync(supervisor, fakeSupervisor);
  chmodSync(supervisor, 0o755);
  } else {
    symlinkSync(path.join(sourceRoot, 'scripts/perf/fixtures/fake-supervisor.cjs'), supervisor);
  }
  for (const name of ['one', 'two']) writeFileSync(path.join(dir, `scripts/perf/${name}.test.mjs`),
    `import test from 'node:test';\nimport assert from 'node:assert/strict';\ntest('${name}', () => assert.equal(1, 1));\n`);
  writeFileSync(path.join(dir, '.gitignore'), '.build/\n');
  mkdirSync(path.join(dir, '.build', 'evidence'), { recursive: true });
  const gitCall = (...args) => {
    const out = spawnSync('git', ['-C', dir, ...args], { encoding: 'utf8' });
    assert.equal(out.status, 0, `git ${args.join(' ')}: ${out.stderr}`);
    return out.stdout.trim();
  };
  gitCall('init', '-q', '-b', 'main');
  gitCall('config', 'user.name', 'Fixture');
  gitCall('config', 'user.email', 'fixture@example.test');
  gitCall('add', '.gitignore', 'scripts', '.agents');
  gitCall('commit', '-qm', 'tiny node fixture');
  const head = gitCall('rev-parse', 'HEAD');
  gitCall('update-ref', 'refs/remotes/origin/main', head);
  return { dir, head, gitCall, dispose: () => rmSync(dir, { recursive: true, force: true }) };
}
function cliAttempt(f, { mode = 'ok', batchSize = 1, head = f.head, base = f.head,
  scriptPath = path.join(f.dir, 'scripts/perf/node-batches.mjs') } = {}) {
  const evidenceRoot = path.join(f.dir, '.build', 'evidence');
  const before = new Set(readdirSync(evidenceRoot));
  const env = { ...process.env, FAKE_BATCH_MODE: mode };
  delete env.NODE_TEST_CONTEXT;
  for (const name of ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD']) delete env[name];
  const run = spawnSync(process.execPath, [scriptPath,
    '--worktree', f.dir, '--head', head, '--base', base,
    '--evidence-root', evidenceRoot, '--batch-size', String(batchSize), '--budget-ms', '5000'],
  { cwd: f.dir, env, encoding: 'utf8', timeout: 3000 });
  assert.equal(run.error, undefined, run.error?.message);
  const added = readdirSync(evidenceRoot).filter(name => !before.has(name));
  assert.equal(added.length, 1, `attempt directory count: dir=${f.dir} status=${run.status} signal=${run.signal} stdout=${run.stdout} stderr=${run.stderr}`);
  const result = JSON.parse(readFileSync(path.join(evidenceRoot, added[0], 'result.json'), 'utf8'));
  const invocations = path.join(f.dir, '.build', 'invocations.jsonl');
  const calls = readdirSync(path.join(f.dir, '.build')).includes('invocations.jsonl')
    ? readFileSync(invocations, 'utf8').trim().split('\n').map(JSON.parse) : [];
  return { run, result, calls };
}
const uncheckedCliAttempt = cliAttempt;
cliAttempt = function checkedCliAttempt(f, options = {}) {
  const now = options.now ?? (() => performance.now());
  const started = now();
  try {
    // An injected result keeps the timeout report deterministic in the focused test.
    if (options.spawn) {
      const injected = options.spawn();
      if (injected.error) throw injected.error;
    }
    return uncheckedCliAttempt(f, options);
  } catch (error) {
    if (error.code === 'ETIMEDOUT' || /ETIMEDOUT/.test(error.message)) {
      const elapsed = Math.round(now() - started);
      assert.fail(`CLI fixture ${options.mode ?? 'ok'}: spawn error ETIMEDOUT after ${elapsed}ms: ${error.message}`);
    }
    throw error;
  }
};
function assertNoSpawnError(run, caseName, elapsedMs) {
  if (run.error) assert.fail(`${caseName}: spawn error ${run.error.code ?? 'unknown'} after ${elapsedMs}ms: ${run.error.message}`);
  assert.equal(run.error, undefined, run.error?.message);
}
test('issue 845 direct CLI spawn errors name the case and elapsed time', () => {
  const error = Object.assign(new Error('spawn ETIMEDOUT'), { code: 'ETIMEDOUT' });
  assert.throws(() => assertNoSpawnError({ error }, 'relative evidence root', 37),
    failure => /relative evidence root/.test(failure.message) && /ETIMEDOUT/.test(failure.message) && /37ms/.test(failure.message));
});
test('issue 845 CLI supervisor links one checked-in executable across fixture modes', () => {
  for (const mode of ['ok', 'exit75']) {
    const f = gitFixture();
    try {
      const supervisor = path.join(f.dir, 'scripts/heavy-lock.sh');
      assert.equal(lstatSync(supervisor).isSymbolicLink(), true, `${mode}: fake supervisor must be linked`);
      const checkedIn = path.join(sourceRoot, 'scripts/perf/fixtures/fake-supervisor.cjs');
      assert.equal(realpathSync(supervisor), checkedIn);
      assert.match(spawnSync('git', ['ls-files', '-s', '--', checkedIn], { cwd: sourceRoot, encoding: 'utf8' }).stdout, /^100755 /);
      assert.equal(cliAttempt(f, { mode }).run.status, mode === 'ok' ? 0 : 1);
    } finally { f.dispose(); }
  }
});
test('issue 845 CLI spawn timeout reports case and elapsed time before behavior assertions', () => {
  const f = gitFixture();
  try {
    const ticks = [100, 112];
    const timeout = Object.assign(new Error('spawn ETIMEDOUT'), { code: 'ETIMEDOUT' });
    assert.throws(() => cliAttempt(f, { mode: 'timeout-case', spawn: () => ({ error: timeout }), now: () => ticks.shift() }),
      error => /timeout-case/.test(error.message) && /ETIMEDOUT/.test(error.message) && /12ms/.test(error.message));
  } finally { f.dispose(); }
});
test('issue 845 a genuinely hung supervisor still fails at the existing CLI deadline', () => {
  const f = gitFixture();
  try {
    assert.throws(() => cliAttempt(f, { mode: 'hang' }),
      error => /CLI fixture hang: spawn error ETIMEDOUT after \d+ms/.test(error.message));
  } finally { f.dispose(); }
});
test('CLI fixture: official selector executes both files in separate fake-supervisor batches', () => {
  const f = gitFixture();
  try {
    const { run, result, calls } = cliAttempt(f);
    assert.equal(run.status, 0, run.stdout + run.stderr);
    assert.equal(result.outcome, 'candidate-success');
    assert.deepEqual(calls.map(call => call.files), [['scripts/perf/one.test.mjs'], ['scripts/perf/two.test.mjs']]);
    assert.equal(result.batches.length, 2);
    assert(result.batches.every(batch => batch.commandExit === 0 && batch.cleanup === 'complete'));
  } finally { f.dispose(); }
});
test('WI-2b CLI preserves split UTF-8 bytes in the original spec log', () => {
  const f = gitFixture();
  try {
    const { run, result } = cliAttempt(f, { mode: 'split-utf8', batchSize: 2 });
    assert.equal(run.status, 0, run.stdout + run.stderr);
    const log = readFileSync(path.join(f.dir, '.build', 'evidence', result.attempt, result.batches[0].log), 'utf8');
    assert.match(log, /进度 UTF8\n/);
    assert.doesNotMatch(log, /\uFFFD/);
  } finally { f.dispose(); }
});
test('CLI fixture: HEAD, base and dirty tree refuse before fake supervisor runs', () => {
  const f = gitFixture();
  try {
    for (const kind of ['head', 'base', 'dirty']) {
      if (kind === 'dirty') writeFileSync(path.join(f.dir, 'scripts/perf/one.test.mjs'), '// dirty\n');
      const opts = kind === 'head' ? { head: 'f'.repeat(40) } : kind === 'base' ? { base: 'f'.repeat(40) } : {};
      const { run, result, calls } = cliAttempt(f, opts);
      assert.equal(run.status, 1, kind);
      assert.match(result.reason, /identity changed/);
      assert.equal(calls.length, 0, kind);
    }
  } finally { f.dispose(); }
});
test('CLI fixture: tracked change between batches preserves first batch and refuses second', () => {
  const f = gitFixture();
  try {
    const { run, result, calls } = cliAttempt(f, { mode: 'mutate-tree' });
    assert.equal(run.status, 1);
    assert.equal(result.outcome, 'failed');
    assert.match(result.reason, /identity changed/);
    assert.equal(result.batches.length, 1);
    assert.deepEqual(calls.map(call => call.files), [['scripts/perf/one.test.mjs']]);
  } finally { f.dispose(); }
});
test('CLI fixture: failed process, absent or malformed private status, and corrupt counts refuse success', () => {
  const f = gitFixture();
  try {
    for (const [index, mode] of ['fail', 'missing-private', 'duplicate-private', 'extra-private', 'duplicate-count', 'bad-count'].entries()) {
      const { run, result, calls } = cliAttempt(f, { mode });
      assert.equal(run.status, 1, `${mode}: ${run.stdout} ${run.stderr}`);
      assert.equal(result.outcome, 'failed', mode);
      assert.equal(calls.length, index + 1, mode);
      assert.equal(result.batches.length, 1, mode);
      assert(result.reason, mode);
    }
  } finally { f.dispose(); }
});
test('WI-1 CLI refuses one of two selected files omitted behind forged complete totals', () => {
  const f = gitFixture();
  try {
    const { run, result, calls } = cliAttempt(f, { mode: 'omit-second', batchSize: 2 });
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0].files, ['scripts/perf/one.test.mjs', 'scripts/perf/two.test.mjs']);
    assert.equal(run.status, 1, JSON.stringify(result));
    assert.equal(result.outcome, 'failed');
  } finally { f.dispose(); }
});
test('WI-1 CLI rejects missing, extra, duplicate, wrong and contradictory file summaries', () => {
  const f = gitFixture();
  try {
    for (const mode of ['missing-file-summary', 'extra-file-summary', 'duplicate-file-summary',
      'wrong-file-summary', 'missing-global', 'duplicate-global', 'total-mismatch', 'zero-tests', 'all-skipped']) {
      const { run, result } = cliAttempt(f, { mode, batchSize: 2 });
      assert.equal(run.status, 1, `${mode}: ${JSON.stringify(result)}`);
      assert.equal(result.outcome, 'failed', mode);
    }
  } finally { f.dispose(); }
});
test('WI-1 Node reporter emits one file summary per input and one cumulative summary', () => {
  const dir = realpathSync(mkdtempSync(path.join(tmpdir(), 'node-batches-reporter-')));
  try {
    const files = ['one.test.mjs', 'two.test.mjs'].map(name => path.join(dir, name));
    for (const [index, file] of files.entries()) writeFileSync(file,
      `import test from 'node:test';\ntest('small-${index}', () => {});\n`);
    const destination = path.join(dir, 'summaries.jsonl');
    const env = { ...process.env };
    delete env.NODE_TEST_CONTEXT;
    const started = performance.now();
    const output = spawnSync(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=spec',
      `--test-reporter=${path.join(sourceRoot, 'scripts/perf/node-batches.mjs')}`,
      '--test-reporter-destination=stdout', `--test-reporter-destination=${destination}`, ...files],
    { cwd: dir, env, encoding: 'utf8', timeout: 5000 });
    assertNoSpawnError(output, 'WI-2 real Node reporter summaries', Math.round(performance.now() - started));
    assert.equal(output.status, 0, output.stderr);
    assert.match(output.stdout, /ℹ tests 2/);
    const summaries = readFileSync(destination, 'utf8').trimEnd().split('\n').map(JSON.parse);
    assert.deepEqual(summaries.map(item => item.data.file), [...files, null]);
    assert.deepEqual(summaries.map(item => item.data.counts.tests), [1, 1, 2]);
    assert(summaries.every(item => item.type === 'test:summary' && item.data.success));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
test('WI-2 CLI accepts reversed file summaries while retaining frozen and observed orders', () => {
  const f = gitFixture();
  try {
    const { run, result } = cliAttempt(f, { mode:'reverse-file-summaries', batchSize:2 });
    assert.equal(run.status, 0, JSON.stringify(result));
    assert.equal(result.outcome, 'candidate-success');
    assert.ok(result.batches[0].filesCompleted, 'per-file completion must exist');
    assert.deepEqual(result.batches[0].filesCompleted.map(item => item.file),
      ['scripts/perf/one.test.mjs', 'scripts/perf/two.test.mjs']);
    assert.deepEqual(result.batches[0].observedFiles,
      ['scripts/perf/two.test.mjs', 'scripts/perf/one.test.mjs']);
  } finally { f.dispose(); }
});
test('WI-2 canonical alias and suite totals succeed; alias duplicate refuses', () => {
  for (const [mode, expected] of [['alias-file-summary', 0], ['different-suites', 0], ['alias-duplicate-summary', 1]]) {
    const f = gitFixture();
    try {
      const { run, result } = cliAttempt(f, { mode, batchSize:2 });
      assert.equal(run.status, expected, `${mode}: ${JSON.stringify(result)}`);
      assert.equal(result.outcome, expected === 0 ? 'candidate-success' : 'failed');
      if (mode === 'different-suites') {
        assert.ok(result.batches[0].filesCompleted, 'per-file completion must exist');
        assert.equal(result.batches[0].filesCompleted[0].counts.topLevel, 1);
      }
    } finally { f.dispose(); }
  }
});
test('WI-3 CLI rejects private begin/status with foreign ID or PID and contradictory cleanup', () => {
  const f = gitFixture();
  try {
    for (const mode of ['wrong-identity', 'wrong-private-id', 'missing-private', 'duplicate-private',
      'extra-private', 'drain-private', 'timeout-private', 'incomplete-private', 'contradict-exit']) {
      const { run, result } = cliAttempt(f, { mode });
      assert.equal(run.status, 1, `${mode}: ${JSON.stringify(result)}`);
      assert.equal(result.outcome, 'failed', mode);
      assert.equal(result.batches.length, 1, mode);
    }
  } finally { f.dispose(); }
});
test('WI-3 preserves lock wait and execution exits and rejects repeated private invocation ID', () => {
  const f = gitFixture();
  try {
    for (const [mode, code] of [['exit75',75], ['exit124',124]]) {
      const { run, result } = cliAttempt(f, { mode });
      assert.equal(run.status, 1, mode);
      assert.equal(result.batches[0].exitCode, code, mode);
      assert.equal(result.batches.length, 1, mode);
    }
    const { run, result } = cliAttempt(f, { mode:'repeat-private-id' });
    assert.equal(run.status, 1, JSON.stringify(result));
    assert.equal(result.batches.length, 2);
    assert.match(result.reason, /repeated private supervisor identity/);
  } finally { f.dispose(); }
});
test('WI-3 tiny real supervisor uses a private test lock and emits bound begin/end records', () => {
  const f = gitFixture();
  try {
    cpSync(path.join(sourceRoot, 'scripts/heavy-lock.sh'), path.join(f.dir, 'scripts/heavy-lock.sh'));
    mkdirSync(path.join(f.dir, 'scripts/tdd'), { recursive:true });
    cpSync(path.join(sourceRoot, 'scripts/tdd/heavy-lock.py'), path.join(f.dir, 'scripts/tdd/heavy-lock.py'));
    f.gitCall('add', 'scripts/heavy-lock.sh', 'scripts/tdd/heavy-lock.py');
    f.gitCall('commit', '-qm', 'real supervisor tiny fixture');
    const head = f.gitCall('rev-parse', 'HEAD');
    f.gitCall('update-ref', 'refs/remotes/origin/main', head);
    const env = { ...process.env, MADO_HEAVY_LOCK:path.join(f.dir, '.build', 'private-fixture.lock'), MADO_MDPRO_LOCK:'off' };
    delete env.NODE_TEST_CONTEXT;
    for (const name of ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD']) delete env[name];
    const evidenceRoot = path.join(f.dir, '.build', 'evidence');
    const started = performance.now();
    const run = spawnSync(process.execPath, [path.join(f.dir, 'scripts/perf/node-batches.mjs'),
      '--worktree', f.dir, '--head', head, '--base', head, '--evidence-root', evidenceRoot,
      '--batch-size', '1', '--budget-ms', '10000'], { cwd:f.dir, env, encoding:'utf8', timeout:5000 });
    assertNoSpawnError(run, 'WI-3 tiny real supervisor', Math.round(performance.now() - started));
    assert.equal(run.status, 0, run.stdout + run.stderr);
    const attempts = readdirSync(evidenceRoot);
    assert.equal(attempts.length, 1);
    const directory = path.join(evidenceRoot, attempts[0]);
    const result = JSON.parse(readFileSync(path.join(directory, 'result.json'), 'utf8'));
    assert.equal(result.outcome, 'candidate-success');
    assert.equal(result.batches.length, 2);
    assert.ok(result.diagnostics, 'timing diagnostics must exist');
    assert.equal(result.diagnostics.complete, true);
    assert.equal(result.diagnostics.counts.tests, 2);
    assert.equal(result.diagnostics.cases.filter(item => item.kind === 'test' && item.result === 'pass').length, 2);
    const ids = new Set();
    for (const batch of result.batches) {
      const records = readFileSync(path.join(directory, batch.privateStatus), 'utf8').trimEnd().split('\n').map(JSON.parse);
      assert.deepEqual(records.map(item => item.kind), ['begin', 'status']);
      assert.equal(records[0].id, records[1].id);
      assert.equal(records[0].supervisor, batch.supervisor);
      assert.equal(records[1].cleanup, 'complete');
      ids.add(records[0].id);
    }
    assert.equal(ids.size, 2);
  } finally { f.dispose(); }
});
test('WI-4 symlinked CLI entry executes and creates a verified attempt', () => {
  const f = gitFixture();
  try {
    const scriptPath = path.join(f.dir, '.build', 'batch-entry-link.mjs');
    symlinkSync(path.join(f.dir, 'scripts/perf/node-batches.mjs'), scriptPath);
    const { run, result } = cliAttempt(f, { scriptPath });
    assert.equal(run.status, 0, run.stdout + run.stderr);
    assert.equal(result.outcome, 'candidate-success');
    assert.equal(result.batches.length, 2);
  } finally { f.dispose(); }
});
test('WI-4 relative evidence root resolves from invoker cwd, not child worktree', () => {
  const f = gitFixture(), outside = realpathSync(mkdtempSync(path.join(tmpdir(), 'node-batches-output-')));
  try {
    mkdirSync(path.join(outside, 'evidence'));
    const env = { ...process.env, FAKE_BATCH_MODE:'ok' };
    delete env.NODE_TEST_CONTEXT;
    for (const name of ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD']) delete env[name];
    const started = performance.now();
    const run = spawnSync(process.execPath, [path.join(f.dir, 'scripts/perf/node-batches.mjs'),
      '--worktree', f.dir, '--head', f.head, '--base', f.head, '--evidence-root', 'evidence',
      '--batch-size', '1', '--budget-ms', '5000'], { cwd:outside, env, encoding:'utf8', timeout:3000 });
    assertNoSpawnError(run, 'WI-4 relative evidence root', Math.round(performance.now() - started));
    assert.equal(run.status, 0, run.stdout + run.stderr);
    const attempts = readdirSync(path.join(outside, 'evidence'));
    assert.equal(attempts.length, 1);
    const result = JSON.parse(readFileSync(path.join(outside, 'evidence', attempts[0], 'result.json'), 'utf8'));
    assert.equal(result.outcome, 'candidate-success');
  } finally { f.dispose(); rmSync(outside, { recursive:true, force:true }); }
});
test('WI-2 real Node reporter keeps per-file suite and topLevel counts distinct', () => {
  const dir = realpathSync(mkdtempSync(path.join(tmpdir(), 'node-batches-suites-')));
  try {
    const first = path.join(dir, 'suite.test.mjs'), second = path.join(dir, 'plain.test.mjs');
    writeFileSync(first, "import {describe,it} from 'node:test';\ndescribe('group', () => it('nested', () => {}));\n");
    writeFileSync(second, "import test from 'node:test';\ntest('plain', () => {});\n");
    const outputFile = path.join(dir, 'summary.jsonl');
    const env = { ...process.env };
    delete env.NODE_TEST_CONTEXT;
    const started = performance.now();
    const run = spawnSync(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=spec',
      `--test-reporter=${path.join(sourceRoot, 'scripts/perf/node-batches.mjs')}`,
      '--test-reporter-destination=stdout', `--test-reporter-destination=${outputFile}`, first, second],
    { cwd:dir, env, encoding:'utf8', timeout:5000 });
    assertNoSpawnError(run, 'WI-2 real Node reporter suite counts', Math.round(performance.now() - started));
    assert.equal(run.status, 0, run.stdout + run.stderr);
    const records = readFileSync(outputFile, 'utf8').trimEnd().split('\n').map(JSON.parse);
    const fileSummaries = records.filter(item => item.data.file !== null);
    const total = records.find(item => item.data.file === null);
    assert.equal(fileSummaries.length, 2);
    assert.equal(total.data.counts.suites, fileSummaries.reduce((sum, item) => sum + item.data.counts.suites, 0));
    assert.equal(total.data.counts.topLevel, fileSummaries.reduce((sum, item) => sum + item.data.counts.topLevel, 0));
    assert.equal(total.data.counts.tests, 2);
    assert.equal(total.data.counts.suites, 1);
  } finally { rmSync(dir, { recursive:true, force:true }); }
});
test('WI-2 real Node reporter writes independent timing events without changing file summaries', () => {
  const dir = realpathSync(mkdtempSync(path.join(tmpdir(), 'node-batches-timing-')));
  try {
    const file = path.join(dir, 'tiny.test.mjs');
    const summary = path.join(dir, 'summary.jsonl'), timing = path.join(dir, 'timing.jsonl');
    const env = { ...process.env, MADO_NODE_TIMING_PATH: timing };
    delete env.NODE_TEST_CONTEXT;
    writeFileSync(file, "import test from 'node:test'; test('one', () => {});\n");
    const started = performance.now();
    const run = spawnSync(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=spec',
      `--test-reporter=${path.join(sourceRoot, 'scripts/perf/node-batches.mjs')}`,
      '--test-reporter-destination=stdout', `--test-reporter-destination=${summary}`, file],
    { cwd: dir, env, encoding: 'utf8', timeout: 5000 });
    assertNoSpawnError(run, 'WI-2 real Node reporter timing', Math.round(performance.now() - started));
    assert.equal(run.status, 0, run.stderr);
    assert.equal(readFileSync(summary, 'utf8').trimEnd().split('\n').length, 2);
    assert.ok(existsSync(timing), 'timing artifact must exist');
    const rows = readFileSync(timing, 'utf8').trimEnd().split('\n').map(JSON.parse);
    assert.equal(rows.at(-1).type, 'summary');
    assert(rows.some(row => row.type === 'pass' && row.name === 'one'));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

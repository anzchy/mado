import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { summarize, parseEvents, summarizeSpecLog } from './node-timing.mjs';
import nodeTimingReporter, { normalizeFile } from './node-timing-reporter.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const event = (type, file, name, nesting, duration_ms) => ({ type, file, name, nesting, duration_ms });

test('file-qualified cases and nested suite time do not double count', () => {
  const events = [
    event('pass', 'a.test.mjs', 'same', 1, 40),
    event('pass', 'a.test.mjs', 'other', 1, 20),
    event('pass', 'a.test.mjs', 'parent', 0, 100),
    event('pass', 'b.test.mjs', 'same', 0, 30),
    { type: 'summary', duration_ms: 150, success: true },
  ];
  const result = summarize(events);
  assert.equal(result.complete, true);
  assert.equal(result.files.find(x => x.file === 'a.test.mjs').duration_ms, 100);
  assert.equal(result.files.find(x => x.file === 'b.test.mjs').duration_ms, 30);
  assert.equal(result.cases.filter(x => x.name === 'same').length, 2);
  assert.equal(result.cases.find(x => x.name === 'parent').exclusive_ms, 40);
  assert.equal(result.observations.processStarts, null);
  assert.equal(result.observations.activeWaitMs, null);
  assert.equal(result.observations.lockWaitMs, null);
});

test('truncated stream retains last progress and has no completed duration or headroom', () => {
  const result = summarize([event('start', 'slow.test.mjs', 'unfinished', 0), event('pass', 'a.test.mjs', 'done', 0, 3)], { budgetMs: 1800000 });
  assert.equal(result.complete, false);
  assert.equal(result.duration_ms, null);
  assert.equal(result.headroom_ms, null);
  assert.deepEqual(result.lastProgress, { file: 'a.test.mjs', name: 'done', type: 'pass' });
});

test('baseline change and warning do not replace underlying failure', () => {
  const current = summarize([event('fail', 'a.test.mjs', 'broken', 0, 25), { type: 'summary', duration_ms: 25, success: false }], {
    budgetMs: 20, baseline: { files: [{ file: 'a.test.mjs', duration_ms: 10 }] }, warningMs: 5,
  });
  assert.equal(current.failed, true);
  assert.equal(current.budgetWarning, true);
  assert.equal(current.files[0].delta_ms, 15);
  assert.equal(current.files[0].warning, true);
  assert.equal(current.exitCode, 1);
});

test('malformed trailing JSON is incomplete, without inventing observations', () => {
  const result = summarize(parseEvents('{"type":"start","file":"a","name":"x","nesting":0}\n{"type":"pass"'));
  assert.equal(result.complete, false);
  assert.equal(result.lastProgress.name, 'x');
  assert.equal(result.parseError, true);
});

test('real Node fixture: reporter captures file and case time; failed test exit remains failed', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-timing-'));
  try {
    const passing = path.join(dir, 'pass.test.mjs');
    const failing = path.join(dir, 'fail.test.mjs');
    writeFileSync(passing, "import test from 'node:test'; import assert from 'node:assert/strict'; test('outer', async t => { await t.test('same', () => assert.ok(true)); });\n");
    writeFileSync(failing, "import test from 'node:test'; test('same', () => { throw new Error('expected failure'); });\n");
    for (const [file, code] of [[passing, 0], [failing, 1]]) {
      const env = { ...process.env };
      delete env.NODE_TEST_CONTEXT;
      const run = spawnSync(process.execPath, ['--test', `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`, file], { encoding: 'utf8', env });
      assert.equal(run.status, code, run.stderr);
      const summary = summarize(parseEvents(run.stdout));
      assert.equal(summary.complete, true, JSON.stringify({stdout: run.stdout, stderr: run.stderr, summary}));
      assert.equal(summary.failed, code !== 0);
      assert.ok(summary.files.some(x => x.file === realpathSync.native(file)));
      assert.ok(summary.cases.some(x => x.name === 'same'));
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});


test('historical spec footer yields measured headroom; truncated log stays unknown', () => {
  const prefix = '✔ completed (2ms)\n';
  const footer = 'ℹ tests 1\nℹ suites 0\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 0\nℹ todo 0\nℹ duration_ms 1749945\n';
  const done = summarizeSpecLog(prefix + footer, { budgetMs: 1800000 });
  assert.equal(done.complete, true);
  assert.equal(done.headroom_ms, 50055);
  assert.equal(done.files.length, 0);
  const cut = summarizeSpecLog(prefix + footer.slice(0, -3), { budgetMs: 1800000 });
  assert.equal(cut.complete, false);
  assert.equal(cut.headroom_ms, null);
  assert.equal(cut.lastProgress.name, 'completed');
});


test('repository-relative identities align across worktrees without basename collisions', () => {
  assert.equal(normalizeFile('/repo/wt-a/scripts/one/same.test.mjs', '/repo/wt-a'), 'scripts/one/same.test.mjs');
  assert.equal(normalizeFile('/repo/wt-b/scripts/one/same.test.mjs', '/repo/wt-b'), 'scripts/one/same.test.mjs');
  assert.equal(normalizeFile('/repo/wt-b/scripts/two/same.test.mjs', '/repo/wt-b'), 'scripts/two/same.test.mjs');
  assert.equal(normalizeFile('/outside/same.test.mjs', '/repo/wt-b'), '/outside/same.test.mjs');
  const first = normalizeFile('/repo/wt-a/scripts/one/same.test.mjs', '/repo/wt-a');
  const second = normalizeFile('/repo/wt-b/scripts/one/same.test.mjs', '/repo/wt-b');
  const report = summarize([event('pass', second, 'same', 0, 12), { type: 'summary', duration_ms: 12, success: true }], { baseline: { files: [{ file: first, duration_ms: 10 }] } });
  assert.equal(report.files[0].delta_ms, 2);
});


test('offline budget warning exits zero and does not alter captured test result', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-timing-cli-'));
  try {
    const input = path.join(dir, 'events.ndjson');
    writeFileSync(input, [event('fail', 'a.test.mjs', 'broken', 0, 25), { type: 'summary', duration_ms: 25, success: false }].map(JSON.stringify).join('\n') + '\n');
    const run = spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), input, '--budget-ms', '20'], { encoding: 'utf8' });
    assert.equal(run.status, 0);
    assert.equal(JSON.parse(run.stdout).failed, true);
    assert.match(run.stderr, /WARNING: budget exceeded/);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});


test('reporter emits one line per supported event and preserves summary state', async () => {
  async function* source() {
    yield { type: 'test:start', data: { file: '/outside/a.test.mjs', name: 'one', nesting: 0 } };
    yield { type: 'test:pass', data: { file: '/outside/a.test.mjs', name: 'one', nesting: 0, details: { duration_ms: 3 } } };
    yield { type: 'test:summary', data: { duration_ms: 4, success: true, counts: { failed: 0 } } };
  }
  const lines = [];
  for await (const line of nodeTimingReporter(source())) lines.push(JSON.parse(line));
  assert.deepEqual(lines.map(x => x.type), ['start', 'pass', 'summary']);
  assert.equal(lines[1].duration_ms, 3);
  assert.equal(lines[2].success, true);
});

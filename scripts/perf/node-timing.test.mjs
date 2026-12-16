import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, linkSync, lstatSync, mkdtempSync, mkdirSync, readFileSync, writeFileSync, realpathSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { summarize, parseEvents, summarizeSpecLog } from './node-timing.mjs';
import nodeTimingReporter, { normalizeFile } from './node-timing-reporter.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const event = (type, file, name, nesting, duration_ms) => ({ type, file, name, nesting, duration_ms });
const childEnv = () => {
  const env = { ...process.env };
  delete env.NODE_TEST_CONTEXT;
  return env;
};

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
      const run = spawnSync(process.execPath, ['--test', `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`, file], { encoding: 'utf8', env: childEnv() });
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

test('valid and damaged NDJSON require one terminal newline-closed summary', () => {
  const file = 'scripts/a.test.mjs';
  const complete = [event('start', file, 'case', 0), event('pass', file, 'case', 0, 3),
    { type: 'summary', duration_ms: 5, success: true }].map(JSON.stringify).join('\n') + '\n';
  assert.equal(summarize(parseEvents(complete)).complete, true);
  for (const damaged of [
    complete.trimEnd(),
    complete + '{',
    complete + JSON.stringify({ type: 'summary', duration_ms: 5, success: true }) + '\n',
    complete.replace('{"type":"summary"', '{broken:"summary"'),
  ]) {
    const result = summarize(parseEvents(damaged));
    assert.equal(result.complete, false, damaged);
    assert.equal(result.duration_ms, null);
    assert.equal(result.headroom_ms, null);
  }
});

test('historical spec rejects duplicate, contradictory, and cut footers', () => {
  const footer = 'ℹ tests 2\nℹ suites 0\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 1\nℹ todo 0\nℹ duration_ms 10\n';
  assert.equal(summarizeSpecLog('✔ passed (1ms)\n﹣ skipped (0ms) # SKIP\n' + footer).complete, true);
  for (const damaged of [footer.slice(0, -1), footer + footer,
    footer.replace('ℹ tests 2', 'ℹ tests 3'), footer + 'trailing output\n',
    footer.replace('ℹ duration_ms 10', 'ℹ duration_ms NaN')]) {
    const report = summarizeSpecLog(damaged);
    assert.equal(report.complete, false, damaged);
    assert.equal(report.duration_ms, null);
  }
});

test('historical spec requires result rows and preserves known suite and skip totals', () => {
  const footer = 'ℹ tests 2\nℹ suites 1\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 1\nℹ todo 0\nℹ duration_ms 10\n';
  const rows = '  ✔ child (1ms)\n﹣ skipped (0ms) # SKIP\n✔ suite (3ms)\n';
  assert.equal(summarizeSpecLog(rows + footer).complete, true);
  for (const damaged of [footer, '✔ child (1ms)\n' + footer, rows + footer + 'arbitrary trailer\n',
      rows.replace('﹣ skipped (0ms) # SKIP', '✔ skipped (0ms)') + footer]) {
    const report = summarizeSpecLog(damaged);
    assert.equal(report.complete, false, damaged);
    assert.equal(report.duration_ms, null);
  }
});

test('one real Node command writes compatible spec and timing reports for nested, skip, and same-name files', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-dual-reporter-'));
  try {
    mkdirSync(path.join(dir, 'one'));
    mkdirSync(path.join(dir, 'two'));
    const one = path.join(dir, 'one', 'same.test.mjs');
    const two = path.join(dir, 'two', 'same.test.mjs');
    const spec = path.join(dir, 'spec.log');
    const timing = path.join(dir, 'timing.ndjson');
    writeFileSync(one, "import test from 'node:test'; test('parent', async t => { await t.test('same', () => {}); await t.test('skipped', { skip: true }, () => {}); await t.test('pending', { todo: true }, () => {}); });\n");
    writeFileSync(two, "import test from 'node:test'; test('same', () => {});\n");
    const run = spawnSync(process.execPath, ['--test', '--test-concurrency=1', '--test-reporter=spec',
      `--test-reporter-destination=${spec}`, `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`,
      `--test-reporter-destination=${timing}`, one, two], { encoding: 'utf8', env: childEnv() });
    assert.equal(run.status, 0, run.stderr);
    const specReport = summarizeSpecLog(readFileSync(spec, 'utf8'));
    const timingReport = summarize(parseEvents(readFileSync(timing, 'utf8')));
    assert.equal(specReport.complete, true);
    assert.match(readFileSync(spec, 'utf8'), /ℹ skipped 1/);
    assert.match(readFileSync(spec, 'utf8'), /ℹ todo 1/);
    assert.equal(timingReport.complete, true);
    assert.ok(Math.abs(specReport.duration_ms - timingReport.duration_ms) < 1);
    assert.equal(timingReport.files.length, 2);
    assert.notEqual(timingReport.files[0].file, timingReport.files[1].file);
    assert.equal(timingReport.cases.filter(x => x.name === 'same').length, 2);
    assert.equal(timingReport.cases.find(x => x.name === 'skipped').result, 'skip');
    assert.equal(timingReport.cases.find(x => x.name === 'pending').result, 'todo');
    assert.equal(timingReport.cases.find(x => x.name === 'parent').nesting, 0);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('real cancellation keeps the tested process failure and terminal reports', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-cancel-'));
  try {
    const fixture = path.join(dir, 'cancel.test.mjs');
    const spec = path.join(dir, 'spec.log');
    const timing = path.join(dir, 'timing.ndjson');
    writeFileSync(fixture, "import test from 'node:test'; const controller = new AbortController(); controller.abort(); test('cancelled', { signal: controller.signal }, () => {});\n");
    const run = spawnSync(process.execPath, ['--test', '--test-reporter=spec',
      `--test-reporter-destination=${spec}`, `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`,
      `--test-reporter-destination=${timing}`, fixture], { encoding: 'utf8', env: childEnv(), timeout: 3000 });
    assert.equal(run.status, 1, run.stderr);
    assert.match(readFileSync(spec, 'utf8'), /AbortError/);
    const specReport = summarizeSpecLog(readFileSync(spec, 'utf8'));
    assert.equal(specReport.complete, true);
    assert.equal(specReport.failed, true);
    const report = summarize(parseEvents(readFileSync(timing, 'utf8')));
    assert.equal(report.complete, true);
    assert.equal(report.failed, true);
    assert.ok(report.cases.some(x => x.name === 'cancelled' && x.result === 'fail'));
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('a failing test.todo remains todo and does not turn the original success into failure', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-todo-fail-'));
  try {
    const fixture = path.join(dir, 'todo.test.mjs');
    const spec = path.join(dir, 'spec.log');
    const timing = path.join(dir, 'timing.ndjson');
    writeFileSync(fixture, "import test from 'node:test'; test('expected failure', { todo: true }, () => { throw new Error('expected'); });\n");
    const run = spawnSync(process.execPath, ['--test', '--test-reporter=spec',
      `--test-reporter-destination=${spec}`, `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`,
      `--test-reporter-destination=${timing}`, fixture], { encoding: 'utf8', env: childEnv(), timeout: 3000 });
    assert.equal(run.status, 0, run.stderr);
    assert.match(readFileSync(spec, 'utf8'), /ℹ fail 0\n/);
    assert.match(readFileSync(spec, 'utf8'), /ℹ todo 1\n/);
    const report = summarize(parseEvents(readFileSync(timing, 'utf8')));
    assert.equal(report.complete, true);
    assert.equal(report.failed, false);
    assert.equal(report.cases.find(x => x.name === 'expected failure').result, 'todo');
    assert.equal(report.cases.find(x => x.name === 'expected failure').todoFailed, true);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('CLI accepts explicit observations and baseline, writes output, and rejects bad arguments', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-cli-options-'));
  try {
    const input = path.join(dir, 'events.ndjson');
    const baseline = path.join(dir, 'baseline.json');
    const observations = path.join(dir, 'observations.json');
    const output = path.join(dir, 'report.json');
    writeFileSync(input, [event('pass', 'scripts/a.test.mjs', 'case', 0, 12),
      { type: 'summary', duration_ms: 13, success: true }].map(JSON.stringify).join('\n') + '\n');
    writeFileSync(baseline, JSON.stringify({ files: [{ file: 'scripts/a.test.mjs', duration_ms: 10 }] }));
    writeFileSync(observations, JSON.stringify({ processStarts: 2, activeWaitMs: 5, lockWaitMs: 1 }));
    const args = [path.join(here, 'node-timing.mjs'), input, '--baseline', baseline, '--observations', observations,
      '--warning-ms', '1', '--budget-ms', '12', '--out', output];
    const run = spawnSync(process.execPath, args, { encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stdout, '');
    const report = JSON.parse(readFileSync(output, 'utf8'));
    assert.equal(report.files[0].delta_ms, 2);
    assert.equal(report.files[0].warning, true);
    assert.equal(report.observations.processStarts, 2);
    assert.equal(report.observations.lockWaitMs, 1);
    assert.equal(report.budgetWarning, true);
    assert.equal(spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), input, '--budget-ms', '-1']).status, 2);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('CLI reads a complete spec log and leaves per-file measurements unknown', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-cli-spec-'));
  try {
    const file = path.join(dir, 'node.log');
    writeFileSync(file, '✔ passed (1ms)\nℹ tests 1\nℹ suites 0\nℹ pass 1\nℹ fail 0\nℹ cancelled 0\nℹ skipped 0\nℹ todo 0\nℹ duration_ms 10\n');
    const run = spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), file, '--spec-log', '--budget-ms', '20'], { encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
    const report = JSON.parse(run.stdout);
    assert.equal(report.complete, true);
    assert.equal(report.headroom_ms, 10);
    assert.deepEqual(report.files, []);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('unsupported or contradictory NDJSON cannot claim a complete successful run', () => {
  const file = 'scripts/a.test.mjs';
  const pass = event('pass', file, 'case', 0, 2);
  const summary = { type: 'summary', duration_ms: 3, success: true };
  for (const records of [
    [{ type: 'invalid', file, name: 'case', nesting: 0, duration_ms: 2 }, summary],
    [summary],
    [event('start', file, 'case', 0), summary],
    [event('fail', file, 'case', 0, 2), summary],
    [{ ...pass, duration_ms: '2' }, summary],
  ]) {
    const result = summarize(parseEvents(records.map(JSON.stringify).join('\n') + '\n'));
    assert.equal(result.complete, false, JSON.stringify(records));
    assert.equal(result.duration_ms, null);
    assert.equal(result.headroom_ms, null);
  }
  assert.equal(summarize(parseEvents([pass, summary].map(JSON.stringify).join('\n') + '\n')).complete, true);
});

test('CLI runs through a symlink and writes the requested report', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-cli-alias-'));
  try {
    const alias = path.join(dir, 'timing-alias.mjs');
    const input = path.join(dir, 'events.ndjson');
    const output = path.join(dir, 'report.json');
    symlinkSync(path.join(here, 'node-timing.mjs'), alias);
    writeFileSync(input, [event('pass', 'scripts/a.test.mjs', 'case', 0, 2),
      { type: 'summary', duration_ms: 3, success: true }].map(JSON.stringify).join('\n') + '\n');
    const run = spawnSync(process.execPath, [alias, input, '--out', output], { encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
    assert.equal(existsSync(output), true, 'the symlinked CLI must write the requested report');
    assert.equal(JSON.parse(readFileSync(output, 'utf8')).duration_ms, 3);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('real suite events retain reasons, duplicate occurrences, nesting and verified terminal counts', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-counts-'));
  try {
    const fixture = path.join(dir, 'suite.test.mjs');
    writeFileSync(fixture, "import { describe, it } from 'node:test'; describe('group', () => { it('same', () => {}); it('same', () => {}); it('skip reason', { skip: 'later' }, () => {}); it('skip bare', { skip: true }, () => {}); it('todo reason', { todo: 'pending' }, () => {}); it('todo bare', { todo: true }, () => {}); describe('nested', () => { it('inner', () => {}); }); });\n");
    const nodeBin = process.env.MADO_NODE_COMPARE_BIN || process.execPath;
    const run = spawnSync(nodeBin, ['--test', `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`, fixture],
      { encoding: 'utf8', env: childEnv(), timeout: 3000 });
    assert.equal(run.status, 0, run.stderr);
    const events = parseEvents(run.stdout);
    const report = summarize(events);
    assert.equal(report.complete, true, run.stdout);
    assert.ok(report.counts, 'the observed Node terminal counts must be retained');
    assert.deepEqual([report.counts.tests, report.counts.suites, report.counts.passed,
      report.counts.skipped, report.counts.todo, report.counts.topLevel], [7, 2, 3, 2, 2, 1]);
    assert.equal(report.cases.filter(x => x.kind === 'test').length, 7);
    assert.equal(report.cases.filter(x => x.kind === 'suite').length, 2);
    assert.deepEqual(report.cases.filter(x => x.name === 'same').map(x => x.occurrence), [1, 2]);
    assert.equal(report.cases.find(x => x.name === 'nested').nesting, 1);
    assert.equal(report.cases.find(x => x.name === 'inner').nesting, 2);
    for (const [name, reason] of [['skip reason', 'later'], ['skip bare', null],
      ['todo reason', 'pending'], ['todo bare', null]]) {
      assert.equal(report.cases.find(x => x.name === name).reason, reason);
    }
    const removed = [...events];
    removed.splice(removed.findIndex(x => x.type === 'start' && x.name === 'same'), 1);
    removed.splice(removed.findIndex(x => x.type === 'pass' && x.name === 'same'), 1);
    const incomplete = summarize(removed);
    assert.equal(incomplete.complete, false, 'terminal counts must detect a missing matched pair');
    assert.equal(incomplete.duration_ms, null);
    const terminal = events.find(x => x.type === 'summary' && !x.file);
    assert.ok(terminal && terminal.counts && Number.isInteger(terminal.counts.passed),
      'the terminal event must provide a passed count before it can be varied');
    const inconsistent = events.map(x => x.type === 'summary' && !x.file
      ? { ...x, counts: { ...x.counts, passed: x.counts.passed + 1 } } : x);
    assert.equal(summarize(inconsistent).complete, false);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('real imported tests belong to their entry summary, retaining definition files and same-name occurrences', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-import-'));
  try {
    const helper = path.join(dir, 'helper.mjs');
    const first = path.join(dir, 'a.test.mjs'), second = path.join(dir, 'b.test.mjs');
    writeFileSync(helper, "import test from 'node:test'; test('duplicate', () => {});\n");
    for (const file of [first, second]) writeFileSync(file,
      "import test from 'node:test'; import './helper.mjs'; test('duplicate', () => {});\n");
    const nodeBin = process.env.MADO_NODE_COMPARE_BIN || process.execPath;
    const run = spawnSync(nodeBin, ['--test', '--test-concurrency=1',
      `--test-reporter=${path.join(here, 'node-timing-reporter.mjs')}`, first, second],
    { encoding: 'utf8', env: childEnv(), timeout: 5000 });
    assert.equal(run.status, 0, run.stderr);
    const events = parseEvents(run.stdout), report = summarize(events);
    assert.equal(report.complete, true, JSON.stringify({ events, report }));
    assert.ok(report.counts && typeof report.counts === 'object',
      'the imported-test report must retain terminal counts');
    assert.equal(report.counts.tests, 4);
    assert.deepEqual(report.files.map(x => x.file).sort(), [realpathSync.native(first), realpathSync.native(second)].sort());
    assert.equal(report.cases.length, 4);
    for (const entry of [first, second]) {
      const rows = report.cases.filter(x => x.entryFile === realpathSync.native(entry));
      assert.deepEqual(rows.map(x => x.file).sort(), [realpathSync.native(entry), realpathSync.native(helper)].sort());
      assert.deepEqual(rows.map(x => x.occurrence), [1, 1]);
      const summary = events.find(x => x.type === 'summary' && x.file === realpathSync.native(entry));
      assert.ok(summary && Number.isFinite(summary.duration_ms),
        'the entry must have a measured file summary');
      assert.equal(report.files.find(x => x.file === realpathSync.native(entry)).duration_ms, summary.duration_ms);
    }
    const duplicate = [...events];
    duplicate.splice(duplicate.findIndex(x => x.type === 'summary' && x.file === realpathSync.native(first)), 0,
      events.find(x => x.type === 'summary' && x.file === realpathSync.native(first)));
    assert.equal(summarize(duplicate).complete, false, 'duplicate entry summary cannot count one run twice');
    const missing = events.filter(x => !(x.type === 'summary' && x.file === realpathSync.native(first)));
    assert.equal(summarize(missing).complete, false, 'unclosed entry results cannot be assigned to another run');
    const crossed = [...events];
    const [movedStart] = crossed.splice(crossed.findIndex(x => x.type === 'start' && x.file === realpathSync.native(helper)), 1);
    crossed.splice(crossed.findIndex(x => x.type === 'summary' && x.file === realpathSync.native(first)) + 1, 0, movedStart);
    assert.equal(summarize(crossed).complete, false, 'a start in another entry cannot cover this result');
    const firstSummary = events.find(x => x.type === 'summary' && x.file === realpathSync.native(first));
    assert.ok(firstSummary && firstSummary.counts && Number.isInteger(firstSummary.counts.passed),
      'the entry summary must provide a passed count before it can be varied');
    const contradictory = events.map(x => x.type === 'summary' && x.file === realpathSync.native(first)
      ? { ...x, counts: { ...x.counts, passed: x.counts.passed + 1 } } : x);
    assert.equal(summarize(contradictory).complete, false, 'per-entry counts must match the enclosed results');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('CLI --out refuses an existing file and its own input without changing bytes', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-out-existing-'));
  try {
    const input = path.join(dir, 'events.ndjson');
    const existing = path.join(dir, 'existing.json');
    writeFileSync(input, [event('pass', 'a.test.mjs', 'case', 0, 2),
      { type: 'summary', duration_ms: 3, success: true }].map(JSON.stringify).join('\n') + '\n');
    writeFileSync(existing, 'original evidence\n');
    const inputBytes = readFileSync(input), existingBytes = readFileSync(existing);
    for (const output of [existing, input]) {
      const run = spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), input, '--out', output],
        { encoding: 'utf8', env: childEnv() });
      assert.equal(run.status, 2, `must refuse existing path ${output}`);
      assert.equal(run.stdout, '');
      assert.deepEqual(readFileSync(input), inputBytes);
      assert.deepEqual(readFileSync(existing), existingBytes);
    }
    const fresh = path.join(dir, 'fresh-report.json');
    const created = spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), input, '--out', fresh],
      { encoding: 'utf8', env: childEnv() });
    assert.equal(created.status, 0, created.stderr);
    assert.equal(JSON.parse(readFileSync(fresh, 'utf8')).complete, true);
    assert.deepEqual(readFileSync(input), inputBytes);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

test('CLI --out refuses symlink and hardlink aliases of input or other evidence', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'mado-node-out-alias-'));
  try {
    const input = path.join(dir, 'events.ndjson');
    const existing = path.join(dir, 'existing.json');
    writeFileSync(input, [event('pass', 'a.test.mjs', 'case', 0, 2),
      { type: 'summary', duration_ms: 3, success: true }].map(JSON.stringify).join('\n') + '\n');
    writeFileSync(existing, 'original evidence\n');
    const inputBytes = readFileSync(input), existingBytes = readFileSync(existing);
    for (const [kind, target] of [['symlink', input], ['symlink', existing], ['hardlink', input], ['hardlink', existing]]) {
      const alias = path.join(dir, `${kind}-${path.basename(target)}`);
      if (kind === 'symlink') symlinkSync(target, alias);
      else linkSync(target, alias);
      const run = spawnSync(process.execPath, [path.join(here, 'node-timing.mjs'), input, '--out', alias],
        { encoding: 'utf8', env: childEnv() });
      assert.equal(run.status, 2, `must refuse ${kind} alias to ${target}`);
      assert.equal(run.stdout, '');
      assert.deepEqual(readFileSync(input), inputBytes);
      assert.deepEqual(readFileSync(existing), existingBytes);
      if (kind === 'symlink') assert.equal(lstatSync(alias).isSymbolicLink(), true);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

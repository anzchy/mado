import test, { after } from 'node:test';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { nodeLaneFiles, readExceptions, NODE_LANE_EXCEPTIONS } from '../../.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { buildPlan, compareEvidence, VERIFIED_LINUX_FILES } from './node-split.mjs';

const HEAD = 'a'.repeat(40);
const MAC = 'scripts/ci/app-compare.test.mjs';
const LINUX = 'scripts/ledger/build.test.mjs';
const footer = (mark, { tests, suites = 0, pass = tests, fail = 0, skipped = 0, cancelled = 0, todo = 0, duration_ms = 10 }) =>
  Object.entries({ tests, suites, pass, fail, cancelled, skipped, todo, duration_ms })
    .map(([key, value]) => `${mark} ${key} ${value}`).join('\n') + '\n';

test('1123 plan partitions only reviewed Linux files and preserves input order', () => {
  const files = [MAC, LINUX, 'scripts/ci/new.test.mjs'];
  const plan = buildPlan({ head: HEAD, files, excepted: ['scripts/ci/excepted.test.mjs'], linuxAllowlist: [LINUX] });
  assert.deepEqual(plan.files, files);
  assert.deepEqual(plan.mac, [MAC, 'scripts/ci/new.test.mjs']);
  assert.deepEqual(plan.linux, [LINUX]);
  assert.deepEqual(plan.exceptions, ['scripts/ci/excepted.test.mjs']);
  assert.deepEqual(plan.commands.mac.slice(-2), plan.mac);
  assert.ok(plan.linuxBatches[0].command.includes('repro'));
  assert.ok(plan.linuxBatches[0].command.includes(HEAD));
});

test('1123 plan refuses missing reviewed files, duplicate paths and unsafe command paths', () => {
  const args = { head: HEAD, files: [MAC], excepted: [], linuxAllowlist: [LINUX] };
  assert.throws(() => buildPlan(args), /allowlist|missing/i);
  assert.throws(() => buildPlan({ ...args, files: [MAC, MAC], linuxAllowlist: [] }), /duplicate/i);
  assert.throws(() => buildPlan({ ...args, files: ['scripts/ci/x;touch.test.mjs'], linuxAllowlist: [] }), /unsafe|path/i);
  assert.throws(() => buildPlan({ ...args, head: 'short', linuxAllowlist: [] }), /head|SHA/i);
});

const cli = fileURLToPath(new URL('./node-split.mjs', import.meta.url));
const selector = '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';
const exceptions = '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json';
const swift = 'scripts/tdd/swift-lane.test.mjs';
const fresh = 'scripts/perf/node-split.test.mjs';
const excluded = 'scripts/ci/integration/example.test.mjs';
const digest = text => createHash('sha256').update(text).digest('hex');
const run = (...args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });

function checkout(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'node-split-'));
  (t ? t.after.bind(t) : after)(() => fs.rmSync(root, { recursive: true, force: true }));
  const file = name => path.join(root, name);
  function write(name, value) {
    fs.mkdirSync(path.dirname(file(name)), { recursive: true });
    fs.writeFileSync(file(name), typeof value === 'string' ? value : JSON.stringify(value));
    return file(name);
  }
  for (const name of [MAC, ...VERIFIED_LINUX_FILES, swift, fresh, excluded]) write(name, '');
  const restore = name => write(name, fs.readFileSync(new URL('../../' + name, import.meta.url), 'utf8'));
  restore(selector);
  restore(exceptions);
  const git = (...args) => {
    const r = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8', env: { ...process.env,
      GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' } });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  function commit() {
    git('add', '.');
    git('-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'fixture');
    return git('rev-parse', 'HEAD');
  }
  git('init', '-q', '-b', 'main');
  const head = commit();
  const selection = () => nodeLaneFiles(root, null, readExceptions(NODE_LANE_EXCEPTIONS));
  const plan = buildPlan({ head, ...selection() });
  return { root, file, write, restore, head, commit, selection, plan };
}
const target = checkout();

test('1123 real selector, reviewed partition and commands match a committed checkout', () => {
  const { plan, selection, root, head } = target;
  const result = run('plan', '--worktree', root, '--head', head);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(JSON.parse(result.stdout), plan);
  const { files, excepted } = selection();
  assert.deepEqual(plan.files, files);
  assert.deepEqual(plan.exceptions, excepted);
  assert.deepEqual(excepted, [excluded]);
  assert.equal(plan.linux.length, 39);
  assert.ok(plan.linux.includes('.agents/skills/mado-delegator/scripts/agy-audit-dispatch.test.mjs'));
  assert.deepEqual(plan.mac, [MAC, fresh, swift]);
  assert.deepEqual(plan.linux, files.filter(name => VERIFIED_LINUX_FILES.includes(name)));
  assert.deepEqual(new Set([...plan.mac, ...plan.linux]), new Set(files));
  assert.equal(new Set([...plan.mac, ...plan.linux]).size, files.length);
  assert.deepEqual(plan.commands.mac, ['scripts/heavy-lock.sh', 'env', '-u', 'MADO_HEAVY_LOCK_HELD',
    '-u', 'MADO_HEAVY_CONTROL_FD', '-u', 'MADO_HEAVY_FLOCK_EXPECTED', '-u', 'MDPRO_HEAVY_LOCK_HELD',
    'node', '--test', '--test-concurrency=1', '--test-reporter=spec', ...plan.mac]);
  assert.equal(plan.linuxBatches.length, 3);
  assert.deepEqual(plan.linuxBatches.map(b => [b.id, b.files.length]), [['agents-device', 12], ['other', 12], ['tdd', 15]]);
  for (const batch of plan.linuxBatches)
    assert.deepEqual(batch.command, ['.agents/skills/ci-linux-preflight/scripts/preflight.sh', 'repro', head, '--cmd',
      'node --test ' + batch.files.join(' '), '--expect', 'pass', '--step-timeout', '900', '--deadline', '1150']);
  for (const wait of ['', '42']) {
    const r = spawnSync(process.execPath, [cli, 'plan', '--worktree', root, '--head', head],
      { encoding: 'utf8', env: { ...process.env, MADO_HEAVY_LOCK_WAIT_SECS: wait } });
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(JSON.parse(r.stdout).macEnv, { MADO_HEAVY_LOCK_WAIT_SECS: wait || '3600' });
  }
});

test('1123 selector tolerates a rename while the optional planner refuses missing reviewed paths or changed rules', t => {
  const { root, file, commit, selection, restore } = checkout(t);
  const plan = () => run('plan', '--worktree', root, '--head', commit());
  fs.appendFileSync(file(selector), '\n// target-only selector change\n');
  assert.match(plan().stderr, /selector|owner-gates-tools|mismatch|different/i);
  restore(selector);
  fs.appendFileSync(file(exceptions), '\n');
  assert.match(plan().stderr, /exception|mismatch|different/i);
  restore(exceptions);
  const renamed = 'scripts/ledger/renamed.test.mjs';
  fs.renameSync(file(LINUX), file(renamed));
  assert.ok(selection().files.includes(renamed));
  assert.match(plan().stderr, /allowlist|missing/i);
});

test('1123 planner emits no usable output on selector, exception or reviewed file drift', t => {
  const { root, file, commit, restore } = checkout(t);
  for (const name of [selector, exceptions, LINUX]) {
    if (name === LINUX) fs.renameSync(file(LINUX), file('scripts/ledger/renamed.test.mjs'));
    else fs.appendFileSync(file(name), '\n');
    const result = run('plan', '--worktree', root, '--head', commit());
    assert.equal(result.status, 2, name);
    assert.equal(result.stdout, '', name);
    if (name !== LINUX) restore(name);
  }
});

// Reduced from the R2 preflight's Node 22 suite. Keep YAML, child plan, wrapper and repeated names.
const suite = `# Subtest: ci-linux-preflight
    # Subtest: Linux case
    ok 1 - Linux case
      ---
      duration_ms: 3.110554
      type: 'test'
      ...
    # Subtest: Linux case
    ok 2 - Linux case
      ---
      duration_ms: 1.001
      type: 'test'
      ...
    1..2
ok 1 - ci-linux-preflight
  ---
  duration_ms: 7.43
  type: 'suite'
  ...
1..1
` + footer('#', { tests: 2, suites: 1, duration_ms: 1000 });

function sample({ root, head, plan } = target) {
  const referenceSpec = '✔ Mac case (1ms)\n▶ ci-linux-preflight\n  ✔ Linux case (1ms)\n  ✔ Linux case (2ms)\n' +
    '✔ ci-linux-preflight (3ms)\n✔ Other case (1ms)\n﹣ Optional (1ms) # platform\n' +
    footer('ℹ', { tests: 5, pass: 4, suites: 1, skipped: 1, duration_ms: 14000 });
  const referenceSummary = `head=${head}\nnode=0\napp=1\nDONE\n`;
  const macSpec = '✔ Mac case (1ms)\n' + footer('ℹ', { tests: 1 });
  const macStart = `start_epoch=1000\nhead=${head}\ntracked_clean=yes\npath_count=${plan.mac.length}\nnode_suites_exact_match=yes\npartition_disjoint_cover=yes\n`;
  const macFinish = `end_epoch=1010\nwall_seconds=10\nexit_code=0\nmac_sha256=${digest(macSpec)}\nreference_sha256=${digest(referenceSpec)}\nreference_summary_sha256=${digest(referenceSummary)}\n`;
  const payloads = [suite,
    'ok 1 - Other case\n1..1\n' + footer('#', { tests: 1, duration_ms: 1000 }),
    'ok 1 - Optional # SKIP platform\n1..1\n' + footer('#', { tests: 1, pass: 0, skipped: 1, duration_ms: 1000 })];
  const linuxRuns = plan.linuxBatches.map(({ id, files, command }, i) => {
    const summary = `mode=repro\nhead=${head}\nheads=${head}\ncommand=${command[4]}\nexpect=pass\noutcome=MATCH\nnode=v22.23.5\nresult:${head}:exit=0\nresult:${head}:secs=1.0\nresult:${head}:outcome=PASS\nDONE\n`;
    const tap = `sudo unavailable OK\nhead ${head}:\nTAP version 13\n${payloads[i]}\n\n`;
    return { summary, tap, record: { head, id, files, cmd: command, start: [1001, 1002, 1004][i], end: [1002, 1003, 1006][i],
      exit: 0, summarySha256: digest(summary), tapSha256: digest(tap) } };
  });
  return { worktree: root, plan: structuredClone(plan), referenceSpec, referenceSummary, macSpec, macStart, macFinish, linuxRuns };
}

test('1123 comparison accepts complete exact Node evidence including nested repeats and a skip', () => {
  const result = compareEvidence(sample());
  assert.equal(result.status, 'MATCH');
  assert.equal(result.head, target.head);
  assert.equal(result.reference.tests, 5);
  assert.equal(result.mac.wallSeconds, 10);
  assert.equal(result.linux.tests, 4);
  assert.equal(result.linux.suites, 1);
  assert.equal(result.linux.skipped, 1);
  assert.match(result.note, /supplementary|not.*gate/i);
});

test('1123 compare recomputes every plan field even for self-consistent omissions and unreviewed Linux moves', () => {
  const good = sample();
  for (const change of [
    p => p.schemaVersion++, p => p.kind = 'gate', p => p.head = HEAD, p => p.files.reverse(),
    p => p.exceptions.pop(), p => p.mac.reverse(), p => p.linux.reverse(),
    p => p.commands.mac.pop(), p => p.macEnv = {}, p => p.linuxBatches.reverse(),
    p => p.linuxBatches[1].id = 'tdd', p => p.linuxBatches[1].files.reverse(),
    p => p.linuxBatches[1].command.pop(),
  ]) {
    const plan = structuredClone(good.plan);
    change(plan);
    assert.throws(() => compareEvidence({ ...good, plan }), /plan|head|SHA/i);
  }
  for (const move of [true, false]) {
    const { files, excepted } = target.selection();
    const plan = buildPlan({ head: target.head, excepted,
      files: move ? files : files.filter(name => name !== swift),
      linuxAllowlist: move ? [...VERIFIED_LINUX_FILES, swift] : VERIFIED_LINUX_FILES });
    assert.throws(() => compareEvidence(sample({ ...target, plan })), /plan|worktree/i);
  }
  assert.throws(() => compareEvidence({ ...good, worktree: undefined }), /worktree/i);
});

test('1123 rejects missing, extra, wrong SHA, conflicting status, incomplete or changed logs and skip reasons', () => {
  const { head } = target;
  for (const [field, from, to, error] of [
    ['macSpec', 'ℹ tests 1\n', '', /footer|tests/i],
    ['macSpec', 'Mac case', 'Extra case', /missing|unexpected|multiset/i],
    ['macStart', head, HEAD, /head|SHA/i],
    ['macFinish', 'exit_code=0', 'exit_code=1', /exit/i],
    ['referenceSummary', head, HEAD, /head|SHA/i],
    ['referenceSummary', 'node=0', 'node=1\nnode=0', /conflict|summary/i],
    ['referenceSummary', 'node=0', 'head=' + HEAD + '\nnode=0', /conflict|summary/i],
    ['referenceSpec', 'Linux case', 'Missing case', /missing|unexpected|multiset/i],
    ['referenceSpec', 'platform', 'changed reason', /skip|missing|unexpected|multiset/i],
    ['referenceSpec', '  ✔ Linux case', '✔ Linux case', /multiset/i],
    ['referenceSpec', 'Linux case', 'Other case', /multiset/i],
    ['referenceSpec', '(1ms)', '(9ms)', /hash|digest|sha256/i],
    ['macSpec', '(1ms)', '(9ms)', /hash|digest|sha256/i],
    ['macFinish', 'mac_sha256=', 'absent=', /hash|digest|sha256/i],
  ]) {
    const data = sample();
    data[field] = data[field].replace(from, to);
    assert.throws(() => compareEvidence(data), error);
  }
  const dup = sample();
  dup.linuxRuns.push(dup.linuxRuns[0]);
  assert.throws(() => compareEvidence(dup), /batch|duplicate|count/i);
  for (const [field, from, to, error] of [
    ['summary', 'DONE\n', '', /DONE|summary/i],
    ['summary', 'head=' + head, 'head=' + HEAD, /head|SHA/i],
    ['summary', 'head=' + head, 'head=' + HEAD + '\nhead=' + head, /conflict|head|SHA/i],
    ['summary', 'outcome=MATCH', 'outcome=FAIL\noutcome=MATCH', /conflict|summary/i],
    ['summary', 'exit=0', 'exit=1\nresult:' + head + ':exit=0', /conflict|exit/i],
    ['tap', 'head ' + head, 'head ' + HEAD + ':\nhead ' + head, /TAP|SHA/i],
    ['tap', '1..1\n', '', /plan|TAP/i], ['tap', '    1..2', '    1..3', /plan|TAP/i],
    ['tap', '# tests 2', '# tests 3', /count|footer/i], ['tap', 'ok 2', 'ok 1', /number|TAP/i],
    ['tap', '    ok 1', 'ok 1', /plan|TAP/i], ['tap', 'ok 2 - Linux case', 'ok 2 - Other case', /multiset/i],
    ['tap', '# duration_ms 1000', '', /footer/i], ['tap', '7.43', '8.43', /hash|digest|sha256/i],
  ]) {
    const data = sample(), batch = data.linuxRuns[0];
    batch[field] = batch[field].replace(from, to);
    assert.throws(() => compareEvidence(data), error);
  }
  for (const [key, value] of Object.entries({ exit: 1, head: HEAD, files: [LINUX, LINUX], cmd: [], id: 'other', tapSha256: '' })) {
    const data = sample();
    data.linuxRuns[0].record[key] = value;
    assert.throws(() => compareEvidence(data), /exit|head|file|batch|command|hash|sha256/i);
  }
});

test('1123 UTF-16 limit excludes the wrapper and diagnoses repro output cut at 100000 units', () => {
  for (const length of [99999, 101000]) {
    const data = sample(), batch = data.linuxRuns[0];
    const [wrapper, rest] = batch.tap.split('TAP version 13\n');
    const payload = 'TAP version 13\n# ' + '😀'.repeat(40000) + '\n' + rest.slice(0, -1);
    const padded = payload.replace('# ', '# ' + 'a'.repeat(length - payload.length));
    assert.ok(Buffer.byteLength(padded) > 100000);
    batch.tap = wrapper + padded.slice(0, 100000) + '\n';
    batch.record.tapSha256 = digest(batch.tap);
    if (length < 100000) assert.equal(compareEvidence(data).status, 'MATCH');
    else assert.throws(() => compareEvidence(data), /100000.*UTF-16/i);
  }
});

test('1123 wall spans both windows, includes gaps, ignores time origin and rejects invalid clocks', () => {
  for (const [delta, macStart, macEnd, combined] of [[0,1000,1010,10], [7,1000,1010,13], [-4,1000,1010,13], [0,1002,1004,5], [500,1500,1510,10]]) {
    const data = sample();
    data.macStart = data.macStart.replace('1000', String(macStart));
    data.macFinish = data.macFinish.replace('1010', String(macEnd)).replace('wall_seconds=10', 'wall_seconds=' + (macEnd - macStart));
    for (const { record } of data.linuxRuns) { record.start += delta; record.end += delta; }
    const result = compareEvidence(data);
    assert.equal(result.linux.wallSeconds, 5);
    assert.equal(result.linux.overheadSeconds, 2);
    assert.equal(result.combinedWallSeconds, combined);
    assert.equal(result.observedSavedSeconds, 14 - combined);
  }
  for (const change of [
    d => d.macFinish = d.macFinish.replace('1010', '999'),
    d => d.linuxRuns[1].record.start = 1001.5,
    d => d.linuxRuns[0].record.end = 1000,
    d => d.linuxRuns.reverse(),
    d => { for (const {record} of d.linuxRuns) { record.start += 9; record.end += 9; } },
    d => { for (const {record} of d.linuxRuns) { record.start = 1000 + (record.start - 1000) / 2; record.end = 1000 + (record.end - 1000) / 2; } },
  ]) {
    const data = sample();
    change(data);
    assert.throws(() => compareEvidence(data), /time|clock|overlap|batch|overhead/i);
  }
});

test('1123 gaps cannot hide a Linux batch shorter than its TAP duration', () => {
  const short = sample();
  short.linuxRuns[0].record.end = 1001.1;
  assert.throws(() => compareEvidence(short), /Linux batch 1.*TAP/i);
  for (const index of [0, 1, 2]) {
    const data = sample();
    const { record } = data.linuxRuns[index];
    record.end = record.start + 0.999;
    assert.equal(compareEvidence(data).status, 'MATCH', 'allow exactly 1 ms of clock rounding');
    record.end = record.start + 0.998;
    assert.throws(() => compareEvidence(data), /Linux batch .*TAP/i);
  }
});

test('1123 local CLI binds validated raw logs to the clean checkout, retains failed batches and refuses drift', t => {
  const tree = checkout(t);
  const { root, head, file, write, restore, commit } = tree;
  const data = sample(tree);
  const planFile = write('plan.json', data.plan);
  const common = ['--worktree', root, '--plan', planFile];
  const mac = ['--reference', write('reference.log', data.referenceSpec), '--reference-summary', write('ref.txt', data.referenceSummary),
    '--mac-spec', write('mac.log', data.macSpec), '--mac-start', file('mac-start.txt'), '--mac-finish', file('mac-finish.txt')];
  const clock = ({ start, end, exit }) => ['--start', String(start), '--end', String(end), '--exit', String(exit)];
  const recordMac = ['record-mac', ...common, ...mac, ...clock({ start: 1000, end: 1010, exit: 0 })];
  const ok = (...args) => { const r = run(...args); assert.equal(r.status, 0, r.stderr); return r.stdout; };
  const refuse = (reason, ...args) => {
    const r = run(...args);
    assert.notEqual(r.status, 0, r.stdout);
    assert.match(r.stderr, reason);
    assert.doesNotMatch(r.stdout, /MATCH/);
  };
  ok(...recordMac);
  assert.equal(fs.readFileSync(file('mac.log'), 'utf8'), data.macSpec);
  assert.match(fs.readFileSync(file('mac-finish.txt'), 'utf8'), new RegExp(digest(data.macSpec)));
  refuse(/exist|overwrite/i, ...recordMac);
  const compare = ['compare', ...common, ...mac];
  for (const { record, summary, tap } of data.linuxRuns) {
    const out = file(record.id + '.json');
    const tapFile = write(record.id + '.log', tap);
    const summaryFile = write(record.id + '.txt', summary);
    const batch = ['record-linux', ...common, '--batch', record.id, '--summary', summaryFile, '--tap', tapFile];
    ok(...batch, ...clock(record), '--out', out);
    assert.deepEqual(JSON.parse(fs.readFileSync(out)), record);
    assert.equal(fs.readFileSync(tapFile, 'utf8'), tap);
    compare.push('--linux', out, summaryFile, tapFile);
    if (record.id === 'agents-device') {
      refuse(/time|clock/i, ...batch, ...clock({ ...record, end: record.start }), '--out', file('bad.json'));
      ok(...batch, ...clock({ ...record, exit: 1 }), '--out', file('failed.json'));
      assert.equal(JSON.parse(fs.readFileSync(file('failed.json'))).exit, 1);
    }
  }
  assert.equal(JSON.parse(ok(...compare)).status, 'MATCH');
  refuse(/linux|usage|missing/i, ...compare.slice(0, -1));
  refuse(/exit/i, ...compare.map(arg => arg === file('agents-device.json') ? file('failed.json') : arg));
  refuse(/ENOENT|missing/i, ...compare.map(arg => arg === file('mac.log') ? file('missing.log') : arg));
  const plan = ['plan', '--worktree', root, '--head', head];
  write(MAC, 'changed');
  for (const args of [plan, compare]) refuse(/tracked|dirty/i, ...args);
  write(MAC, '');
  write('scripts/ci/untracked.test.mjs', '');
  for (const args of [plan, compare]) refuse(/untracked|not tracked/i, ...args);
  fs.unlinkSync(file('scripts/ci/untracked.test.mjs'));
  assert.equal(JSON.parse(ok(...compare)).status, 'MATCH');
  refuse(/head|SHA/i, ...plan.slice(0, -1), HEAD);
  for (const name of [selector, exceptions]) {
    fs.appendFileSync(file(name), '\n');
    const newHead = commit();
    refuse(/head|SHA/i, ...compare);
    write('plan.json', buildPlan({ head: newHead, ...tree.selection() }));
    refuse(/selector|exception|different|differs/i, ...compare);
    restore(name);
  }
});

// Give each invocation fresh paths. Rebind hashes after mutations to exercise parsing
// independently of the log-change checks.
function evidenceCLI(data, { plan = JSON.stringify(data.plan), recordJSON = JSON.stringify } = {}) {
  const dir = fs.mkdtempSync(path.join(target.root, 'evidence-'));
  const file = name => path.join(dir, name);
  const write = (name, text) => { fs.writeFileSync(file(name), text); return file(name); };
  const common = ['--worktree', target.root, '--plan', write('plan.json', plan)];
  const mac = ['--reference', write('ref', data.referenceSpec), '--reference-summary', write('summary', data.referenceSummary),
    '--mac-spec', write('mac', data.macSpec)];
  const start = data.macStart.match(/^start_epoch=(.+)$/m)[1], end = data.macFinish.match(/^end_epoch=(.+)$/m)[1];
  const recordMac = ['record-mac', ...common, ...mac, '--mac-start', file('new-start'), '--mac-finish', file('new-finish'),
    '--start', start, '--end', end, '--exit', '0'];
  const finish = data.macFinish.replace(/^mac_sha256=.+$/m, 'mac_sha256=' + digest(data.macSpec))
    .replace(/^reference_sha256=.+$/m, 'reference_sha256=' + digest(data.referenceSpec));
  const compare = ['compare', ...common, ...mac, '--mac-start', write('start', data.macStart),
    '--mac-finish', write('finish', finish), '--out', file('match.json')];
  const linux = data.linuxRuns.map(({ record, summary, tap }) => {
    const json = recordJSON({ ...record, tapSha256: digest(tap) });
    const raw = write(record.id + '.log', tap), meta = write(record.id + '.txt', summary);
    compare.push('--linux', write(record.id + '.json', json), meta, raw);
    return ['record-linux', ...common, '--tap', raw, '--summary', meta, '--batch', record.id,
      '--start', String(record.start), '--end', String(record.end), '--exit', String(record.exit), '--out', file('new-' + record.id)];
  });
  return { recordMac, recordLinux: linux[0], compare };
}

function checkCLI(args, refusal) {
  const result = run(...args);
  if (!refusal) {
    assert.equal(result.status, 0, result.stderr);
    if (args[0] === 'compare') return JSON.parse(result.stdout);
    return;
  }
  assert.equal(result.status, 2, args[0]);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, refusal);
  for (const flag of args[0] === 'record-mac' ? ['--mac-start', '--mac-finish'] : ['--out'])
    assert.equal(fs.existsSync(args[args.indexOf(flag) + 1]), false);
}

test('1123 ambiguous JSON keys are rejected before last-value-wins decoding at any object depth', () => {
  const data = sample();
  const pretty = JSON.stringify(data.plan, null, 2);
  for (const plan of [pretty, JSON.stringify(data.plan)]) {
    const clean = evidenceCLI(data, { plan });
    checkCLI(clean.recordMac);
    checkCLI(clean.recordLinux);
    assert.equal(checkCLI(clean.compare).status, 'MATCH');
    for (const ambiguous of [plan.replace('{', '{"head":"' + HEAD + '",'),
      plan.replace('"id"', '"\\u0069d":"other","id"')]) {
      const bad = evidenceCLI(data, { plan: ambiguous });
      checkCLI(bad.recordMac, /duplicate.*(head|id)/i);
      checkCLI(bad.compare, /duplicate.*(head|id)/i);
    }
  }
  for (const key of ['exit', '\\u0065xit']) {
    const recordJSON = record => JSON.stringify(record, null, 2).replace('{', '{"' + key + '":1,');
    checkCLI(evidenceCLI(data, { recordJSON }).compare, /duplicate.*exit/i);
  }
  assert.equal(checkCLI(evidenceCLI(data).compare).status, 'MATCH');
});

test('1123 both spec logs require a terminated duration even when a truncated number still parses', () => {
  for (const field of ['macSpec', 'referenceSpec']) {
    const data = sample();
    data[field] = data[field].slice(0, -2);
    const invocation = evidenceCLI(data);
    for (const args of [invocation.recordMac, invocation.compare]) checkCLI(args, /footer|terminat|truncat/i);
  }
});

test('1123 Linux requires separate payload footer and wrapper terminators', () => {
  for (const tail of ['1000', '1000\n', '10', '10\n']) {
    const data = sample();
    const run = data.linuxRuns[0];
    run.tap = run.tap.replace(/1000\n+$/, tail);
    const invocation = evidenceCLI(data);
    for (const args of [invocation.recordLinux, invocation.compare]) checkCLI(args, /footer|terminat|truncat|wrapper/i);
  }
});

test('1123 Linux setup may include Git hints but cannot contain TAP or malformed head markers', () => {
  const data = sample(), first = data.linuxRuns[0];
  first.tap = 'HEAD is now at abc1234 fixture\n' + first.tap;
  const original = 'warning: You appear to have cloned an empty repository.\nhint: Using main\nnode v22 OK\n' + first.tap;
  for (const prefix of ['TAP version 13', '  not ok 1 - stale', 'ok 1 - stale', '1..1', '# fail 1',
    '# Subtest: stale', 'Bail out! stale',
    'HEAD bad:',
    'head bad:', '  head ' + target.head + ':', 'head ' + target.head + ':']) {
    first.tap = prefix + '\n' + original;
    const invocation = evidenceCLI(data);
    for (const args of [invocation.recordLinux, invocation.compare]) checkCLI(args, /prefix|head|TAP/i);
  }
  first.tap = original;
  const restored = evidenceCLI(data);
  checkCLI(restored.recordLinux);
  assert.equal(checkCLI(restored.compare).status, 'MATCH');
  first.record.exit = 1;
  first.tap = original.replace('ok 1 - Linux case', 'not ok 1 - Linux case');
  const failed = evidenceCLI(data);
  checkCLI(failed.recordLinux);
  checkCLI(failed.compare, /exit/i);
});

test('1123 Mac clocks permit whole-second rounding only when both timestamps have whole seconds', () => {
  for (const [start, end, limit] of [[1000,1813,814000], [1000.25,1813.25,813001],
    [1000,1813.25,813251], [1000.75,1814,813251]]) {
    for (const duration of [limit, limit + 1, ...(start === 1000 && end === 1813 ? [813326.4045] : [])]) {
      const data = sample();
      data.macStart = data.macStart.replace('start_epoch=1000', 'start_epoch=' + start);
      data.macFinish = data.macFinish.replace('end_epoch=1010', 'end_epoch=' + end)
        .replace('wall_seconds=10', 'wall_seconds=' + (end - start));
      data.macSpec = data.macSpec.replace('duration_ms 10', 'duration_ms ' + duration);
      const invocation = evidenceCLI(data);
      const refusal = duration > limit ? /Mac.*(time|clock|duration)/i : undefined;
      checkCLI(invocation.recordMac, refusal);
      const result = checkCLI(invocation.compare, refusal);
      if (!refusal) assert.equal(result.observedSavedSeconds, 14 - (end - start));
      data.macFinish = data.macFinish.replace(/^mac_sha256=.+$/m, 'mac_sha256=' + digest(data.macSpec));
      data.macStart = data.macStart.replace('start_epoch=' + start, 'start_epoch=' + (start + 500));
      data.macFinish = data.macFinish.replace('end_epoch=' + end, 'end_epoch=' + (end + 500));
      for (const {record} of data.linuxRuns) { record.start += 500; record.end += 500; }
      if (refusal) assert.throws(() => compareEvidence(data), refusal);
      else assert.equal(compareEvidence(data).observedSavedSeconds, result.observedSavedSeconds);
    }
  }
});

test('1123 suite ancestry distinguishes reparented cases, skip reasons and repetitions while allowing reorder', () => {
  const data = sample();
  const first = data.linuxRuns[0];
  const ref = [
    '✔ Mac case (1ms)', '▶ A', '  ▶ shared', '    ✔ x (1ms)', '    ✔ x (1ms)', '    ✔ y (1ms)',
    '    ✔ alpha (1ms)', '    ﹣ pending (1ms) # left', '  ✔ shared (1ms)', '✔ A (1ms)',
    '▶ B', '  ▶ shared', '    ✔ y (1ms)', '    ✔ y (1ms)', '    ✔ x (1ms)',
    '    ✔ beta (1ms)', '    ﹣ pending (1ms) # right', '  ✔ shared (1ms)', '✔ B (1ms)',
    '✔ Other case (1ms)', '﹣ Optional (1ms) # platform',
  ];
  data.referenceSpec = ref.join('\n') + '\n' + footer('ℹ', { tests: 13, pass: 10, suites: 4, skipped: 3, duration_ms: 14000 });
  data.macFinish = data.macFinish.replace(/^reference_sha256=.+$/m, 'reference_sha256=' + digest(data.referenceSpec));
  const group = (name, i, titles) => [
    '# Subtest: ' + name, '    # Subtest: shared',
    ...titles.map((title, j) => '        ok ' + (j + 1) + ' - ' + title),
    '        1..5', '    ok 1 - shared', '    1..1', 'ok ' + i + ' - ' + name,
  ];
  const left = ['alpha', 'pending # SKIP left', 'y', 'x', 'x'];
  const right = ['beta', 'pending # SKIP right', 'x', 'y', 'y'];
  for (const swap of [null, 0, 1, 4]) {
    const a = [...left], b = [...right];
    if (swap !== null) [a[swap], b[swap]] = [b[swap], a[swap]];
    first.tap = ['head ' + target.head + ':', 'TAP version 13', ...group('B', 1, b), ...group('A', 2, a),
      '1..2', footer('#', { tests: 10, pass: 8, suites: 4, skipped: 2, duration_ms: 1000 }), ''].join('\n');
    first.record.tapSha256 = digest(first.tap);
    if (swap === null) assert.equal(compareEvidence(data).status, 'MATCH');
    else assert.throws(() => compareEvidence(data), /multiset/i);
  }
});

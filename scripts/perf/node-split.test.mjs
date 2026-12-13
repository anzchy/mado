import test from 'node:test';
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

function sample() {
  const command = ['.agents/skills/ci-linux-preflight/scripts/preflight.sh', 'repro', HEAD, '--cmd', `node --test ${LINUX}`, '--expect', 'pass', '--step-timeout', '900', '--deadline', '1150'];
  const plan = { schemaVersion: 1, head: HEAD, files: [MAC, LINUX], exceptions: [], mac: [MAC], linux: [LINUX],
    linuxBatches: [{ id: 'other', files: [LINUX], command }], commands: { mac: ['scripts/heavy-lock.sh', 'env'] } };
  return {
    plan,
    referenceSpec: '✔ Mac case (1ms)\n✔ Linux case (1ms)\n' + footer('ℹ', { tests: 2 }),
    referenceSummary: `head=${HEAD}\nnode=0\nDONE\n`,
    macSpec: '✔ Mac case (1ms)\n' + footer('ℹ', { tests: 1 }),
    macStart: `start_epoch=1000\nhead=${HEAD}\ntracked_clean=yes\npath_count=1\nnode_suites_exact_match=yes\npartition_disjoint_cover=yes\n`,
    macFinish: 'end_epoch=1010\nwall_seconds=10\nexit_code=0\n',
    linuxRuns: [{ record: { start: 1001, end: 1005, exit: 0, files: [LINUX], cmd: command },
      summary: `mode=repro\nhead=${HEAD}\nheads=${HEAD}\ncommand=node --test ${LINUX}\nexpect=pass\noutcome=MATCH\nresult:${HEAD}:exit=0\nresult:${HEAD}:outcome=PASS\nDONE\n`,
      tap: `TAP version 13\nhead ${HEAD}: pass\nok 1 - Linux case\n1..1\n` + footer('#', { tests: 1 }) }],
  };
}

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

test('1123 comparison accepts complete, exact supplementary evidence', () => {
  const result = compareEvidence(sample());
  assert.equal(result.status, 'MATCH');
  assert.equal(result.head, HEAD);
  assert.equal(result.reference.tests, 2);
  assert.equal(result.mac.wallSeconds, 10);
  assert.equal(result.linux.wallSeconds, 4);
  assert.match(result.note, /supplementary|not.*gate/i);
});

test('1123 comparison rejects incomplete, wrong SHA, nonzero and duplicate evidence', () => {
  const good = sample();
  const bad = [
    [{ ...good, macSpec: good.macSpec.replace('ℹ tests 1\n', '') }, /footer|tests/i],
    [{ ...good, macStart: good.macStart.replace(HEAD, 'b'.repeat(40)) }, /head|SHA/i],
    [{ ...good, referenceSummary: good.referenceSummary.replace(HEAD, 'b'.repeat(40)) }, /head|SHA/i],
    [{ ...good, macFinish: good.macFinish.replace('exit_code=0', 'exit_code=1') }, /exit/i],
    [{ ...good, linuxRuns: [{ ...good.linuxRuns[0], record: { ...good.linuxRuns[0].record, exit: 1 } }] }, /exit/i],
    [{ ...good, linuxRuns: [{ ...good.linuxRuns[0], summary: good.linuxRuns[0].summary.replace('DONE\n', '') }] }, /DONE|summary/i],
    [{ ...good, linuxRuns: [{ ...good.linuxRuns[0], summary: good.linuxRuns[0].summary.replace(`head=${HEAD}`, `head=${'b'.repeat(40)}`) }] }, /head|SHA/i],
    [{ ...good, linuxRuns: [{ ...good.linuxRuns[0], tap: good.linuxRuns[0].tap.replace('1..1\n', '') }] }, /plan|TAP/i],
    [{ ...good, linuxRuns: [...good.linuxRuns, good.linuxRuns[0]] }, /batch|duplicate|count/i],
  ];
  for (const [evidence, reason] of bad) assert.throws(() => compareEvidence(evidence), reason);
});

test('1123 comparison rejects missing, extra and changed skip reasons', () => {
  const good = sample();
  assert.throws(() => compareEvidence({ ...good, referenceSpec: good.referenceSpec.replace('Linux case', 'Missing case') }), /missing|unexpected|multiset/i);
  assert.throws(() => compareEvidence({ ...good, macSpec: good.macSpec.replace('Mac case', 'Extra case') }), /missing|unexpected|multiset/i);
  const skipRef = '﹣ Mac case (1ms) # expected reason\n✔ Linux case (1ms)\n' + footer('ℹ', { tests: 2, pass: 1, skipped: 1 });
  const skipMac = '﹣ Mac case (1ms) # changed reason\n' + footer('ℹ', { tests: 1, pass: 0, skipped: 1 });
  assert.throws(() => compareEvidence({ ...good, referenceSpec: skipRef, macSpec: skipMac }), /skip|missing|unexpected|multiset/i);
  assert.throws(() => compareEvidence({ ...good, linuxRuns: [{ ...good.linuxRuns[0], record: { ...good.linuxRuns[0].record, files: [LINUX, LINUX] } }] }), /file|duplicate|batch/i);
});

test('1123 comparison rejects contradictory summary fields and TAP heads', () => {
  const good = sample();
  const wrong = 'b'.repeat(40);
  const failures = [
    { ...good, referenceSummary: good.referenceSummary.replace('node=0\n', `head=${wrong}\nnode=0\n`) },
    { ...good, referenceSummary: good.referenceSummary.replace('node=0\n', 'node=1\nnode=0\n') },
    { ...good, linuxRuns: [{ ...good.linuxRuns[0], summary: good.linuxRuns[0].summary.replace('outcome=MATCH\n', 'outcome=FAIL\noutcome=MATCH\n') }] },
    { ...good, linuxRuns: [{ ...good.linuxRuns[0], summary: good.linuxRuns[0].summary.replace(`head=${HEAD}\n`, `head=${wrong}\nhead=${HEAD}\n`) }] },
    { ...good, linuxRuns: [{ ...good.linuxRuns[0], summary: good.linuxRuns[0].summary.replace(`result:${HEAD}:exit=0\n`, `result:${HEAD}:exit=1\nresult:${HEAD}:exit=0\n`) }] },
    { ...good, linuxRuns: [{ ...good.linuxRuns[0], tap: good.linuxRuns[0].tap.replace(`head ${HEAD}: pass\n`, `head ${wrong}: pass\nhead ${HEAD}: pass\n`) }] },
  ];
  for (const evidence of failures) assert.throws(() => compareEvidence(evidence), /conflict|duplicate|head|SHA|summary|TAP|outcome|exit/i);
});

test('1123 comparison CLI writes a JSON result and rejects incomplete input', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'node-split-cli-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const good = sample();
  const write = (name, value) => { const file = path.join(dir, name); fs.writeFileSync(file, typeof value === 'string' ? value : JSON.stringify(value)); return file; };
  const plan = write('plan.json', good.plan), ref = write('ref.log', good.referenceSpec), refSummary = write('ref-summary.txt', good.referenceSummary), mac = write('mac.log', good.macSpec);
  const start = write('start.txt', good.macStart), finish = write('finish.txt', good.macFinish);
  const record = write('linux.json', good.linuxRuns[0].record), summary = write('summary.txt', good.linuxRuns[0].summary), tap = write('tap.log', good.linuxRuns[0].tap);
  const args = ['compare', '--plan', plan, '--reference', ref, '--reference-summary', refSummary, '--mac-spec', mac, '--mac-start', start, '--mac-finish', finish,
    '--linux', record, summary, tap];
  const ok = spawnSync(process.execPath, [new URL('./node-split.mjs', import.meta.url).pathname, ...args], { encoding: 'utf8' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(JSON.parse(ok.stdout).status, 'MATCH');
  const bad = spawnSync(process.execPath, [new URL('./node-split.mjs', import.meta.url).pathname, ...args.slice(0, -1)], { encoding: 'utf8' });
  assert.notEqual(bad.status, 0);
  assert.match(bad.stderr, /linux|usage|missing/i);
});

test('1123 plan CLI refuses a target worktree with different selector or exception rules', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'node-split-target-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  for (const file of VERIFIED_LINUX_FILES) {
    const target = path.join(dir, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, '');
  }
  const selector = '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';
  const exceptions = '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json';
  for (const file of [selector, exceptions]) {
    const target = path.join(dir, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.copyFileSync(new URL(`../../${file}`, import.meta.url), target);
  }
  const git = (...args) => {
    const r = spawnSync('git', ['-C', dir, ...args], { encoding: 'utf8', env: { ...process.env,
      GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' } });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const commit = () => { git('add', '.'); git('commit', '-q', '--allow-empty', '-m', 'fixture'); return git('rev-parse', 'HEAD'); };
  git('init', '-q', '-b', 'main');
  const cli = new URL('./node-split.mjs', import.meta.url).pathname;
  const run = head => spawnSync(process.execPath, [cli, 'plan', '--worktree', dir, '--head', head], { encoding: 'utf8' });
  const first = run(commit());
  assert.equal(first.status, 0, first.stderr);
  assert.equal(JSON.parse(first.stdout).linux.length, 39);
  fs.appendFileSync(path.join(dir, selector), '\n// target-only selector change\n');
  const changedSelector = run(commit());
  assert.notEqual(changedSelector.status, 0, changedSelector.stdout);
  assert.match(changedSelector.stderr, /selector|owner-gates-tools|mismatch|different/i);
  fs.copyFileSync(new URL(`../../${selector}`, import.meta.url), path.join(dir, selector));
  fs.appendFileSync(path.join(dir, exceptions), '\n');
  const changedExceptions = run(commit());
  assert.notEqual(changedExceptions.status, 0, changedExceptions.stdout);
  assert.match(changedExceptions.stderr, /exception|mismatch|different/i);
});

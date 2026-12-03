import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

// Issue 1005 WI-4: stage 3 of the audit pipeline. `dispatch-agy-audit.sh <round> --check --head <sha>` reads only the
// final dispatch record's latest attempt for that head and its report (never a stage-1 record or report), and prints
// the final COUNT line the delegator acts on. Valid = the report exists, is not older than the attempt's dispatched_at
// (same second counts), has exactly one `Report-Task: <round>-agyN`, exactly one VERDICT line naming head7, exactly one
// valid COUNT line, and a STAGE1 line naming the two stored stage-1 basenames (gpt= then opus=).
// Matrix: .claude/tdd-guardian/tests-20261203-031238-i1005.md (C1-C11, addendum A7, A8).
// Never the real herdr or agy: bin/ with the fakes comes first on PATH and MADO_AGY_BIN names the fake.
const here = path.dirname(fileURLToPath(import.meta.url));
const helper = path.join(here, 'dispatch-agy-audit.sh');
const fakeDir = path.join(here, 'fixtures', 'dispatch-agy-audit');
const ROUND = 'i1005-r1';
const BRANCH = 'task/1005-demo';
const PANE = 'w1:p7';
const AUDITORS = ['gpt-auditor', 'opus-auditor'];
const COUNT1 = 'COUNT C1 H0 M2 L3 BLOCKING C1 H0';
const RETRY = '; retry once with dispatch-agy-audit.sh';
const ASK = '; stop and ask the owner';
const sha = seed => crypto.createHash('sha1').update(seed).digest('hex');
const HEAD = sha('i1005 head one');
const HEAD2 = sha('i1005 head two');
const OTHER = sha('i1005 some other commit');

const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_') && !key.startsWith('MADO_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
const underTmp = p => ['/tmp', '/private/tmp'].some(t => p === t || p.startsWith(t + '/'));
const out = r => `exit ${r.status}${r.signal ? ` signal ${r.signal}` : ''}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
const isoSecs = secs => new Date(secs * 1000).toISOString().replace('.000Z', 'Z');
const alive = pid => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
async function waitFor(pred, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (pred()) return true; await sleep(20); }
  return pred();
}
function mulberry32(seed) {
  let a = seed;
  return () => {
    a |= 0; a = a + 0x6D2B79F5 | 0;
    let t = Math.imul(a ^ a >>> 15, 1 | a);
    t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
    return ((t ^ t >>> 14) >>> 0) / 4294967296;
  };
}
function listing(root) {
  const entries = [];
  const walk = rel => {
    const abs = rel ? path.join(root, rel) : root;
    let st;
    try { st = rel ? fs.lstatSync(abs) : fs.statSync(abs); } catch { return; }
    if (st.isDirectory()) {
      if (rel) entries.push([`${rel}/`, 'dir']);
      for (const name of fs.readdirSync(abs).sort()) walk(rel ? path.join(rel, name) : name);
    } else if (st.isSymbolicLink()) entries.push([rel, 'link', fs.readlinkSync(abs)]);
    else entries.push([rel, st.size, st.mtimeMs, crypto.createHash('sha256').update(fs.readFileSync(abs)).digest('hex')]);
  };
  walk('');
  return entries;
}
const realTmpDir = prefix => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), prefix)));
  assert.ok(!underTmp(dir), `fixture dir ${dir} is under /tmp; set TMPDIR to a directory outside /tmp`);
  return dir;
};
const finalLines = (head, count = COUNT1, verdict = `VERDICT APPROVE-WITH-FIXES @ ${head.slice(0, 7)}`) =>
  `final ${ROUND} @ ${head.slice(0, 7)}: ${count}\nverdict: ${verdict}\n`;
const NOT_DONE = tail => new RegExp(`^NOT DONE ${ROUND}: agy-auditor report .+${tail.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm');

// A hand-built round in the shape dispatch-agy-audit.sh writes: stage-1 files (which --check must never read), the
// final dispatch record with its attempts, and per attempt the report, .exit and .log in the agy-auditor folder.
function round(t, { stage1Names = ['i1005-r1.md', 'i1005-r1.md'] } = {}) {
  const dir = realTmpDir('mado-i1005-ac-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  fs.symlinkSync(path.join(fakeDir, 'fake-agy.cjs'), path.join(bin, 'agy'));
  const statePath = path.join(dir, 'herdr-state.json');
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], pids: [] }));
  const herdrDir = path.join(dir, 'herdr');
  const agyDir = path.join(herdrDir, 'agy-auditor');
  const records = path.join(dir, 'records');
  for (const d of [agyDir, records, path.join(herdrDir, 'delegator'), ...AUDITORS.map(a => path.join(herdrDir, a))]) fs.mkdirSync(d, { recursive: true });
  const T = Math.floor(Date.now() / 1000) - 120;
  const stage1 = { gpt: path.join(herdrDir, 'gpt-auditor', stage1Names[0]), opus: path.join(herdrDir, 'opus-auditor', stage1Names[1]) };
  const stage1Path = path.join(records, `${ROUND}-dispatch.json`);
  for (const [short, file] of Object.entries(stage1)) {
    fs.writeFileSync(file, `VERDICT STAGE1TOKEN-${short} @ ${HEAD.slice(0, 7)}\nReport-Task: ${ROUND}\nCOUNT C9 H8 M7 L6 BLOCKING C9 H8\n`);
  }
  fs.writeFileSync(stage1Path, JSON.stringify({ task: ROUND, head: HEAD, done: true, auditors: {
    'gpt-auditor': { request: path.join(herdrDir, 'delegator', 'req-gpt.md'), report: stage1.gpt, dispatched_at: isoSecs(T - 600), acked: true },
    'opus-auditor': { request: path.join(herdrDir, 'delegator', 'req-opus.md'), report: stage1.opus, dispatched_at: isoSecs(T - 600), acked: true } } }, null, 2));
  const finalPath = path.join(records, `${ROUND}-final-dispatch.json`);
  const files = n => {
    const stem = path.join(agyDir, `${ROUND}-agy${n}`);
    return { report: `${stem}.md`, exit: `${stem}.md.exit`, log: `${stem}.md.log`, started: `${stem}.md.started`,
      request: `${stem}-request.md`, settings: `${stem}-settings.json`, diff: `${stem}-diff.patch`, prompt: `${stem}-prompt.txt` };
  };
  const entry = (n, head = HEAD) => {
    const f = files(n);
    return { head, report: f.report, report_task: `${ROUND}-agy${n}`, stage1: { ...stage1 }, request: f.request, settings: f.settings,
      diff: f.diff, prompt: f.prompt, pane: PANE, dispatched_at: isoSecs(T), acked: true, acked_at: isoSecs(T + 1) };
  };
  const writeRecord = attempts => fs.writeFileSync(finalPath, JSON.stringify({ task: ROUND, head: attempts.at(-1)?.head ?? HEAD,
    worktree: path.join(dir, '1005-demo'), branch: BRANCH, attempts }, null, 2) + '\n');
  const reportText = (n, { head = HEAD, count = COUNT1, stage1Line = `STAGE1 gpt=${stage1Names[0]} opus=${stage1Names[1]}` } = {}) => [
    '# agy-auditor final report', `VERDICT APPROVE-WITH-FIXES @ ${head.slice(0, 7)}`, `Report-Task: ${ROUND}-agy${n}`, stage1Line, '',
    '| # | Source | Severity | Status | Evidence |', '|---|---|---|---|---|', '| 1 | both | Critical | CONFIRMED | src/a.txt:1 |', '', count, ''].join('\n');
  const writeReport = (n, text, mtime = T + 5) => {
    const f = files(n);
    fs.writeFileSync(f.report, text);
    fs.utimesSync(f.report, mtime, mtime);
  };
  const finishRun = (n, code = 0) => {
    const f = files(n);
    fs.writeFileSync(f.started, `Report-Task: ${ROUND}-agy${n}\npid: 4242\nstarted: ${isoSecs(T + 1)}\n`);
    fs.writeFileSync(f.log, 'agy-out\n');
    fs.writeFileSync(f.exit, `${code}\n`);
  };
  const env = { ...env0, HOME: path.join(dir, 'home'), PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY: '{}', MADO_FIXTURE_AGY_STATE: statePath,
    MADO_FAKE_AGY: '{}', MADO_FAKE_AGY_LOG: path.join(dir, 'agy-log.jsonl'), MADO_AGY_BIN: path.join(bin, 'agy') };
  const runArgs = list => spawnSync('/bin/bash', [helper, ...list], { env, encoding: 'utf8', timeout: 30000 });
  const check = (head = HEAD) => runArgs([ROUND, '--check', '--head', head, '--record-dir', records]);
  const herdrCalls = () => JSON.parse(fs.readFileSync(statePath, 'utf8')).calls;
  // C1: one valid acknowledged attempt with a finished run.
  const valid = () => { writeRecord([entry(1)]); writeReport(1, reportText(1)); finishRun(1, 0); };
  return { dir, agyDir, records, T, stage1, stage1Path, finalPath, files, entry, writeRecord, reportText, writeReport, finishRun, check, runArgs, herdrCalls, valid };
}
const same = (a, b, label) => assert.deepEqual([a.status, a.stdout, a.stderr], [b.status, b.stdout, b.stderr], label);

test('i1005 C1 a valid final report: exit 0, exactly the final COUNT line and the verdict line', t => {
  const s = round(t);
  s.valid();
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
});

test('i1005 C1b --check after a real dispatch agrees with the record dispatch wrote', async t => {
  const dir = realTmpDir('mado-i1005-acd-');
  const statePath = path.join(dir, 'herdr-state.json');
  t.after(async () => {
    let pids = [];
    try { pids = JSON.parse(fs.readFileSync(statePath, 'utf8')).pids.filter(p => Number.isInteger(p) && p > 1); } catch { pids = []; }
    for (const pid of pids) if (!(await waitFor(() => !alive(pid), 20000))) { try { process.kill(-pid, 'SIGKILL'); } catch { /* gone */ } }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  fs.symlinkSync(path.join(fakeDir, 'fake-agy.cjs'), path.join(bin, 'agy'));
  const repo = path.join(dir, 'home-repo');
  fs.mkdirSync(path.join(repo, 'src'), { recursive: true });
  git(repo, 'init', '-q', '-b', 'main');
  fs.writeFileSync(path.join(repo, 'src', 'a.txt'), 'one\n');
  git(repo, 'add', 'src/a.txt');
  git(repo, 'commit', '-q', '-m', 'base');
  const base = git(repo, 'rev-parse', 'HEAD');
  git(repo, 'switch', '-q', '--detach');
  git(repo, 'worktree', 'add', '-q', '-b', BRANCH, path.join(dir, '1005-demo'), 'main');
  const wt = fs.realpathSync(path.join(dir, '1005-demo'));
  fs.writeFileSync(path.join(wt, 'src', 'a.txt'), 'two\n');
  git(wt, 'commit', '-q', '-am', 'fix a');
  const head = git(wt, 'rev-parse', 'HEAD');
  const herdrDir = path.join(dir, 'herdr');
  const agyDir = path.join(herdrDir, 'agy-auditor');
  const records = path.join(dir, 'records');
  for (const d of [agyDir, records, path.join(herdrDir, 'delegator'), ...AUDITORS.map(a => path.join(herdrDir, a))]) fs.mkdirSync(d, { recursive: true });
  const T = Math.floor(Date.now() / 1000) - 120;
  const auditors = {};
  for (const name of AUDITORS) {
    const request = path.join(herdrDir, 'delegator', `${ROUND}-request-${name}.md`);
    const report = path.join(herdrDir, name, `${ROUND}.md`);
    fs.writeFileSync(request, `Audit ${ROUND} at head ${head}.\n`);
    fs.writeFileSync(report, `VERDICT STAGE1TOKEN-${name} @ ${head.slice(0, 7)}\nReport-Task: ${ROUND}\nCOUNT C9 H8 M7 L6 BLOCKING C9 H8\n`);
    fs.utimesSync(report, T + 5, T + 5);
    auditors[name] = { pane: 'w1:p5', request, report, head, dispatched_at: isoSecs(T), acked: true };
  }
  fs.writeFileSync(path.join(records, `${ROUND}-dispatch.json`), JSON.stringify({ task: ROUND, head, done: true, auditors }));
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], pids: [] }));
  const env = { ...env0, HOME: path.join(dir, 'home'), PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY: '{}', MADO_FIXTURE_AGY_STATE: statePath,
    MADO_FAKE_AGY: '{}', MADO_FAKE_AGY_LOG: path.join(dir, 'agy-log.jsonl'), MADO_AGY_BIN: path.join(bin, 'agy'),
    MADO_DISPATCH_START_SECS: '0.8', MADO_DISPATCH_POLL_SECS: '0.02' };
  const run = list => spawnSync('/bin/bash', [helper, ...list], { env, encoding: 'utf8', timeout: 60000 });
  const dispatched = run([ROUND, '--worktree', wt, '--branch', BRANCH, '--head', head, '--base', base, '--agy-pane', PANE,
    '--agy-dir', agyDir, '--record-dir', records]);
  assert.equal(dispatched.status, 0, out(dispatched));
  const report = path.join(agyDir, `${ROUND}-agy1.md`);
  assert.ok(await waitFor(() => fs.existsSync(`${report}.exit`), 20000), 'the runner never finished');
  const r = run([ROUND, '--check', '--head', head, '--record-dir', records]);
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(head, 'COUNT C0 H0 M0 L0 BLOCKING C0 H0', `VERDICT APPROVE @ ${head.slice(0, 7)}`), out(r));
});

// C2 (+ A8): each single-clause mutation of C1's valid report is NOT DONE (attempt 1: retry once).
const replaceLine = (text, re, line) => text.replace(re, line);
const INVALID = [
  { name: 'report missing', prep: s => fs.rmSync(s.files(1).report) },
  { name: 'mtime T-0.001', prep: s => fs.utimesSync(s.files(1).report, s.T - 0.001, s.T - 0.001) },
  { name: 'zero Report-Task lines', edit: x => replaceLine(x, /^Report-Task: .*\n/m, '') },
  { name: 'two Report-Task lines', edit: x => `${x}Report-Task: ${ROUND}-agy1\n` },
  { name: 'Report-Task of the wrong attempt', edit: x => replaceLine(x, /^Report-Task: .*$/m, `Report-Task: ${ROUND}-agy2`) },
  { name: 'Report-Task prefix collision', edit: x => replaceLine(x, /^Report-Task: .*$/m, `Report-Task: ${ROUND}-agy11`) },
  { name: 'zero VERDICT lines', edit: x => replaceLine(x, /^VERDICT .*\n/m, '') },
  { name: 'two VERDICT lines', edit: x => `${x}VERDICT APPROVE @ ${HEAD.slice(0, 7)}\n` },
  { name: 'VERDICT without head7', edit: x => x.split(HEAD.slice(0, 7)).join(OTHER.slice(0, 7)) },
  { name: 'A8 VERDICT names another head, head7 only in a finding row', reason: /VERDICT|head/,
    edit: x => replaceLine(x.split(HEAD.slice(0, 7)).join(OTHER.slice(0, 7)), /^\| 1 .*$/m, `| 1 | both | Critical | CONFIRMED | seen at ${HEAD.slice(0, 7)} |`) },
  { name: 'zero COUNT lines', edit: x => replaceLine(x, /^COUNT .*\n/m, '') },
  { name: 'two COUNT lines', edit: x => `${x}COUNT C0 H0 M0 L0 BLOCKING C0 H0\n` },
  { name: 'malformed COUNT', edit: x => replaceLine(x, /^COUNT .*$/m, 'COUNT C1 H0 M2 L3') },
  { name: 'no STAGE1 line', edit: x => replaceLine(x, /^STAGE1 .*\n/m, '') },
  { name: 'STAGE1 names only gpt', edit: x => replaceLine(x, /^STAGE1 .*$/m, 'STAGE1 gpt=i1005-r1.md') },
  { name: 'STAGE1 with a wrong basename', edit: x => replaceLine(x, /^STAGE1 .*$/m, 'STAGE1 gpt=x.md opus=i1005-r1.md') },
];
const applyRow = (s, row) => {
  s.valid();
  if (row.edit) s.writeReport(1, row.edit(s.reportText(1)));
  if (row.prep) row.prep(s);
};
for (const row of INVALID) {
  test(`i1005 C2 invalid final report is NOT DONE (retry once): ${row.name}`, t => {
    const s = round(t);
    applyRow(s, row);
    const r = s.check();
    assert.equal(r.status, 1, `${row.name}\n${out(r)}`);
    assert.match(r.stderr, NOT_DONE(RETRY), `${row.name}\n${out(r)}`);
    if (row.reason) assert.match(r.stderr, row.reason, row.name);
    assert.doesNotMatch(r.stdout, /^final /m, row.name);
  });
}

test('i1005 C3 lines that satisfy no clause anchor never change the outcome (20 seeded insertion sets)', t => {
  const s = round(t);
  s.valid();
  const baseline = s.check();
  assert.equal(baseline.status, 0, out(baseline));
  assert.equal(baseline.stdout, finalLines(HEAD), out(baseline));
  const rand = mulberry32(1005);
  const NOISE = ['This finding was checked against the worktree.', '  COUNT C9 H9 M9 L9 BLOCKING C9 H9', `Note: Report-Task: ${ROUND}-agy1 is mine`,
    '| 9 | agy | Low | NEW | src/x.txt:3 |', 'verdict pending', '  VERDICT REQUEST-CHANGES @ 0000000', '  STAGE1 gpt=x.md opus=y.md'];
  for (let i = 0; i < 20; i++) {
    const lines = s.reportText(1).split('\n');
    const inserted = [];
    for (let k = 0, m = 1 + Math.floor(rand() * 5); k < m; k++) {
      const line = NOISE[Math.floor(rand() * NOISE.length)];
      const at = 1 + Math.floor(rand() * (lines.length - 1));
      lines.splice(at, 0, line);
      inserted.push([at, line]);
    }
    s.writeReport(1, lines.join('\n'));
    same(s.check(), baseline, `insertion set ${i}: ${JSON.stringify(inserted)}`);
  }
});

for (const [label, offset, ok] of [['(a) exactly dispatched_at', 0, true], ['(b) dispatched_at + 0.999 s', 0.999, true], ['(c) dispatched_at - 0.001 s', -0.001, false]]) {
  test(`i1005 C4 final report mtime at ${label}: ${ok ? 'valid' : 'NOT DONE'}`, t => {
    const s = round(t);
    s.valid();
    fs.utimesSync(s.files(1).report, s.T + offset, s.T + offset);
    const r = s.check();
    if (ok) {
      assert.equal(r.status, 0, out(r));
      assert.equal(r.stdout, finalLines(HEAD), out(r));
    } else {
      assert.equal(r.status, 1, out(r));
      assert.match(r.stderr, NOT_DONE(RETRY));
    }
  });
}

test('i1005 C5 the NOT DONE advice depends on the attempt: retry once after 1, ask the owner after 2', t => {
  const one = round(t);
  one.writeRecord([one.entry(1)]);
  one.finishRun(1, 0);
  const r1 = one.check();
  assert.equal(r1.status, 1, out(r1));
  assert.match(r1.stderr, NOT_DONE(RETRY));

  const two = round(t);
  two.writeRecord([two.entry(1), two.entry(2)]);
  two.finishRun(1, 0);
  two.finishRun(2, 0);
  const r2 = two.check();
  assert.equal(r2.status, 1, out(r2));
  assert.match(r2.stderr, NOT_DONE(ASK));
  assert.doesNotMatch(r2.stderr, /retry/);
});

test('i1005 C6 STAGE1 must name the stored gpt and opus basenames in that order (distinct names)', t => {
  const s = round(t, { stage1Names: ['gpt-i1005-r1.md', 'opus-i1005-r1.md'] });
  s.valid();
  const ok = s.check();
  assert.equal(ok.status, 0, out(ok));
  assert.equal(ok.stdout, finalLines(HEAD), out(ok));
  s.writeReport(1, s.reportText(1, { stage1Line: 'STAGE1 gpt=opus-i1005-r1.md opus=gpt-i1005-r1.md' }));
  const swapped = s.check();
  assert.equal(swapped.status, 1, out(swapped));
  assert.match(swapped.stderr, NOT_DONE(RETRY));
  assert.match(swapped.stderr, /STAGE1/);
});

test('i1005 C7 a run that exited non-zero without a valid report names the exit code and the log', t => {
  const s = round(t);
  s.writeRecord([s.entry(1)]);
  s.finishRun(1, 3);
  const r = s.check();
  assert.equal(r.status, 1, out(r));
  assert.match(r.stderr, NOT_DONE(RETRY));
  assert.ok(r.stderr.includes('exit 3'), out(r));
  assert.ok(r.stderr.includes(s.files(1).log), out(r));
});

test('i1005 A7 a valid report whose run exited non-zero is final, with a note naming the exit and the log', t => {
  const s = round(t);
  s.valid();
  fs.writeFileSync(s.files(1).exit, '3\n');
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, `${finalLines(HEAD)}note: agy-auditor exited 3 (log ${s.files(1).log})\n`, out(r));
});

test('i1005 C8 only the latest attempt counts (no fallback to an earlier valid report, no stale invalid one)', t => {
  const a = round(t);
  a.writeRecord([a.entry(1), a.entry(2)]);
  a.writeReport(1, a.reportText(1));
  a.finishRun(1, 0);
  a.finishRun(2, 0);
  const ra = a.check();
  assert.equal(ra.status, 1, out(ra));
  assert.match(ra.stderr, NOT_DONE(ASK));
  assert.doesNotMatch(ra.stdout, /^final /m);

  const b = round(t);
  b.writeRecord([b.entry(1), b.entry(2)]);
  b.writeReport(1, b.reportText(1).replace(/^COUNT .*\n/m, ''));
  b.writeReport(2, b.reportText(2, { count: 'COUNT C0 H1 M0 L0 BLOCKING C0 H1' }));
  b.finishRun(1, 0);
  b.finishRun(2, 0);
  const rb = b.check();
  assert.equal(rb.status, 0, out(rb));
  assert.equal(rb.stdout, finalLines(HEAD, 'COUNT C0 H1 M0 L0 BLOCKING C0 H1'), out(rb));
});

test('i1005 C9 deleting the stage-1 record and reports changes nothing (valid and invalid), and no stage-1 COUNT is printed', t => {
  for (const [label, expectStatus, edit] of [['valid', 0, null], ['no STAGE1 line', 1, x => x.replace(/^STAGE1 .*\n/m, '')]]) {
    const s = round(t);
    s.valid();
    if (edit) s.writeReport(1, edit(s.reportText(1)));
    const before = s.check();
    assert.equal(before.status, expectStatus, `${label}\n${out(before)}`);
    if (expectStatus === 0) assert.equal(before.stdout, finalLines(HEAD), out(before));
    else assert.match(before.stderr, NOT_DONE(RETRY), out(before));
    fs.rmSync(s.stage1Path);
    for (const file of Object.values(s.stage1)) fs.rmSync(file);
    same(s.check(), before, `${label}: output changed without the stage-1 files`);
    assert.doesNotMatch(`${before.stdout}${before.stderr}`, /C9 H8|STAGE1TOKEN/, label);
  }
});

test('i1005 C10 --check is idempotent and read-only, and never calls herdr', t => {
  const cases = [
    ['valid', 0, s => s.valid()],
    ['report missing', 1, s => { s.valid(); fs.rmSync(s.files(1).report); }],
    ['no record', 2, s => { s.valid(); fs.rmSync(s.finalPath); }],
  ];
  for (const [label, expectStatus, prep] of cases) {
    const s = round(t);
    prep(s);
    const before = listing(s.dir);
    const runs = [s.check(), s.check(), s.check()];
    assert.equal(runs[0].status, expectStatus, `${label}\n${out(runs[0])}`);
    if (expectStatus === 0) assert.equal(runs[0].stdout, finalLines(HEAD), out(runs[0]));
    if (expectStatus === 1) assert.match(runs[0].stderr, NOT_DONE(RETRY), out(runs[0]));
    if (expectStatus === 2) assert.match(runs[0].stderr, /^dispatch-agy-audit: refused: no agy-auditor dispatch for /m, out(runs[0]));
    same(runs[1], runs[0], `${label}: second run`);
    same(runs[2], runs[0], `${label}: third run`);
    assert.deepEqual(listing(s.dir), before, `${label}: --check changed a file`);
    assert.deepEqual(s.herdrCalls(), [], `${label}: --check called herdr`);
  }
});

test('i1005 C11 guards: usage errors, no record for the round, no attempt for the head', t => {
  const s = round(t);
  s.valid();
  // Control: the same round checks fine with a well-formed call, so the guards below are not a blanket usage error.
  const control = s.check();
  assert.equal(control.status, 0, `control\n${out(control)}`);
  assert.equal(control.stdout, finalLines(HEAD), out(control));

  const noHead = s.runArgs([ROUND, '--check', '--record-dir', s.records]);
  assert.equal(noHead.status, 2, out(noHead));
  assert.match(noHead.stderr, /usage: dispatch-agy-audit\.sh|invalid/);
  const badRound = s.runArgs(['../x', '--check', '--head', HEAD, '--record-dir', s.records]);
  assert.equal(badRound.status, 2, out(badRound));
  assert.match(badRound.stderr, /usage: dispatch-agy-audit\.sh|invalid/);

  const otherHead = s.check(HEAD2);
  assert.equal(otherHead.status, 2, out(otherHead));
  assert.equal(otherHead.stderr.trim(), `dispatch-agy-audit: refused: no agy-auditor dispatch for ${ROUND} at ${HEAD2}`);
  assert.equal(otherHead.stdout, '');

  fs.rmSync(s.finalPath);
  const noRecord = s.check();
  assert.equal(noRecord.status, 2, out(noRecord));
  assert.equal(noRecord.stderr.trim(), `dispatch-agy-audit: refused: no agy-auditor dispatch for ${ROUND} at ${HEAD}`);
  assert.equal(noRecord.stdout, '');
});

// ---------------------------------------------------------------------------------------------------------------
// Review fix round 1 (Issue 1005): a run still in progress, and the ack flag never judged.
const notReady = n => `NOT DONE ${ROUND}: agy-auditor report not ready (attempt ${n} still running); wait for the listener\n`;
const startOnly = (s, n) => fs.writeFileSync(s.files(n).started, `Report-Task: ${ROUND}-agy${n}\npid: 4242\nstarted: ${isoSecs(s.T + 1)}\n`);

test('i1005 C12 the latest attempt still running without a report: not ready, wait for the listener', t => {
  const one = round(t);
  one.writeRecord([one.entry(1)]);
  startOnly(one, 1);
  const r1 = one.check();
  assert.equal(r1.status, 1, out(r1));
  assert.equal(r1.stdout, '', out(r1));
  assert.equal(r1.stderr, notReady(1), out(r1));
  assert.doesNotMatch(r1.stderr, /retry once|ask the owner/);

  const two = round(t);
  two.writeRecord([two.entry(1), two.entry(2)]);
  two.finishRun(1, 1);
  startOnly(two, 2);
  const r2 = two.check();
  assert.equal(r2.status, 1, out(r2));
  assert.equal(r2.stdout, '', out(r2));
  assert.equal(r2.stderr, notReady(2), out(r2));
  assert.doesNotMatch(r2.stderr, /retry once|ask the owner/);
});

test('i1005 C12(b) a valid report wins over a run still in progress', t => {
  const s = round(t);
  s.writeRecord([s.entry(1)]);
  s.writeReport(1, s.reportText(1));
  startOnly(s, 1);
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
});

test('i1005 C13 a valid report on an unacknowledged attempt is final (the ack flag is never judged)', t => {
  const s = round(t);
  const e = s.entry(1);
  e.acked = false;
  delete e.acked_at;
  s.writeRecord([e]);
  s.writeReport(1, s.reportText(1));
  s.finishRun(1, 0);
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
  assert.equal(r.stderr, '', out(r));
});

import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// Issue 1005 WI-4: stage 3 of the audit pipeline. `dispatch-agy-audit.sh <round> --check --head <sha>` reads only the
// final dispatch record's latest attempt for that head and its report (never a stage-1 record or report), and prints
// the final COUNT line the delegator acts on. Valid = the report exists, is not older than the attempt's dispatched_at
// (same second counts), has exactly one `Report-Task: <round>-agyN`, exactly one VERDICT line naming head7, exactly one
// valid COUNT line, and a STAGE1 line naming the two stored stage-1 basenames (gpt= then opus=).
// Matrix: .claude/tdd-guardian/tests-20261203-031238-i1005.md (C1-C11, addendum A7, A8).
// fix1 (persistent pane): the report lies in <agy dir>/reports/, the round inputs in <agy dir>/rounds/<round>-agyN/; there
// is no runner, so no .started, .exit or .log: stray files with those names next to the report are ignored.
// Never the real herdr or agy: bin/herdr is the fake interactive pane (fake-herdr-pane.cjs), which records every call.
const here = path.dirname(fileURLToPath(import.meta.url));
const helper = path.join(here, 'dispatch-agy-audit.sh');
const starter = path.join(here, 'start-agy-auditor.sh');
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
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr-pane.cjs'), path.join(bin, 'herdr'));
  const statePath = path.join(dir, 'herdr-state.json');
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], panes: {}, scenario: {} }));
  const herdrDir = path.join(dir, 'herdr');
  const agyDir = path.join(herdrDir, 'agy-auditor');
  const records = path.join(dir, 'records');
  for (const d of [path.join(agyDir, 'reports'), path.join(agyDir, 'rounds'), records, path.join(herdrDir, 'delegator'), ...AUDITORS.map(a => path.join(herdrDir, a))]) fs.mkdirSync(d, { recursive: true });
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
    const round = path.join(agyDir, 'rounds', `${ROUND}-agy${n}`);
    const report = path.join(agyDir, 'reports', `${ROUND}-agy${n}.md`);
    return { report, round, request: path.join(round, 'request.md'), diff: path.join(round, 'diff.patch'), prompt: path.join(round, 'prompt.txt'),
      tree: path.join(round, 'tree'), strayExit: `${report}.exit`, strayStarted: `${report}.started`, strayLog: `${report}.log` };
  };
  const entry = (n, head = HEAD) => {
    const f = files(n);
    return { head, report: f.report, report_task: `${ROUND}-agy${n}`, stage1: { ...stage1 }, round_dir: f.round, request: f.request,
      diff: f.diff, tree: f.tree, prompt: f.prompt, pane: PANE, dispatched_at: isoSecs(T), acked: true, acked_at: isoSecs(T + 1) };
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
  // Files the removed runner used to write; --check must not read them (fix1).
  const strayRunFiles = (n, code = 3) => {
    const f = files(n);
    fs.writeFileSync(f.strayStarted, `Report-Task: ${ROUND}-agy${n}\npid: 4242\nstarted: ${isoSecs(T + 1)}\n`);
    fs.writeFileSync(f.strayLog, 'agy-out\n');
    if (code !== null) fs.writeFileSync(f.strayExit, `${code}\n`);
  };
  const env = { ...env0, HOME: path.join(dir, 'home'), PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY_STATE: statePath };
  const runArgs = list => spawnSync('/bin/bash', [helper, ...list], { env, encoding: 'utf8', timeout: 30000 });
  const check = (head = HEAD) => runArgs([ROUND, '--check', '--head', head, '--record-dir', records]);
  const herdrCalls = () => JSON.parse(fs.readFileSync(statePath, 'utf8')).calls;
  // C1: one valid acknowledged attempt.
  const valid = () => { writeRecord([entry(1)]); writeReport(1, reportText(1)); };
  return { dir, agyDir, records, T, stage1, stage1Path, finalPath, files, entry, writeRecord, reportText, writeReport, strayRunFiles, check, runArgs, herdrCalls, valid };
}
const same = (a, b, label) => assert.deepEqual([a.status, a.stdout, a.stderr], [b.status, b.stdout, b.stderr], label);

test('i1005 C1 a valid final report: exit 0, exactly the final COUNT line and the verdict line', t => {
  const s = round(t);
  s.valid();
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
});

test('i1005 C1b --check after a real dispatch to the pane agrees with the record dispatch wrote', t => {
  const dir = realTmpDir('mado-i1005-acd-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const statePath = path.join(dir, 'herdr-state.json');
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr-pane.cjs'), path.join(bin, 'herdr'));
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
  const paneHome = path.join(dir, 'picsee-wt', 'agy-auditor');
  for (const d of [agyDir, records, paneHome, path.join(herdrDir, 'delegator'), ...AUDITORS.map(a => path.join(herdrDir, a))]) fs.mkdirSync(d, { recursive: true });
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
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], scenario: {}, panes: { [PANE]: { cwd: paneHome, agent: null, argv: [], mode: '', input: '', conversation: [], prompt: null } } }));
  const env = { ...env0, HOME: path.join(dir, 'home'), PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY_STATE: statePath,
    MADO_DISPATCH_START_SECS: '0.8', MADO_DISPATCH_CLEAR_SECS: '0.8', MADO_DISPATCH_POLL_SECS: '0.02' };
  const run = (script, list) => spawnSync('/bin/bash', [script, ...list], { env, encoding: 'utf8', timeout: 60000 });
  const started = run(starter, [PANE, '--agy-dir', agyDir]);
  assert.equal(started.status, 0, out(started));
  const dispatched = run(helper, [ROUND, '--worktree', wt, '--branch', BRANCH, '--head', head, '--base', base, '--agy-pane', PANE,
    '--agy-dir', agyDir, '--record-dir', records]);
  assert.equal(dispatched.status, 0, out(dispatched));
  const report = path.join(agyDir, 'reports', `${ROUND}-agy1.md`);
  assert.ok(dispatched.stdout.includes(`report: agy-auditor ${report}`), out(dispatched));
  const before = run(helper, [ROUND, '--check', '--head', head, '--record-dir', records]);
  assert.equal(before.status, 1, out(before));
  assert.match(before.stderr, NOT_DONE(RETRY));
  // What agy writes at the end of its turn.
  fs.writeFileSync(report, [`VERDICT APPROVE @ ${head.slice(0, 7)}`, `Report-Task: ${ROUND}-agy1`, `STAGE1 gpt=${ROUND}.md opus=${ROUND}.md`,
    'COUNT C0 H0 M0 L0 BLOCKING C0 H0', ''].join('\n'));
  const r = run(helper, [ROUND, '--check', '--head', head, '--record-dir', records]);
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
  { name: 'fix2 VERDICT head field is another head; head7 only in its range field', reason: /VERDICT|head/,
    edit: x => replaceLine(x, /^VERDICT .*$/m, `VERDICT APPROVE @ ${OTHER.slice(0, 7)} (range ${OTHER.slice(0, 7)}..${HEAD.slice(0, 7)})`) },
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
  const r1 = one.check();
  assert.equal(r1.status, 1, out(r1));
  assert.match(r1.stderr, NOT_DONE(RETRY));

  const two = round(t);
  two.writeRecord([two.entry(1), two.entry(2)]);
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

test('i1005 C7 stray runner files (.started, .exit, .log) next to the report are ignored: valid stays clean, invalid gets the usual advice', t => {
  const ok = round(t);
  ok.valid();
  ok.strayRunFiles(1, 3);
  const r = ok.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
  assert.equal(r.stderr, '', out(r));

  const bad = round(t);
  bad.writeRecord([bad.entry(1)]);
  bad.strayRunFiles(1, 3);
  const rb = bad.check();
  assert.equal(rb.status, 1, out(rb));
  assert.match(rb.stderr, NOT_DONE(RETRY));
  assert.doesNotMatch(rb.stderr, /exit 3|\.log|still running/, out(rb));
});

test('i1005 C8 only the latest attempt counts (no fallback to an earlier valid report, no stale invalid one)', t => {
  const a = round(t);
  a.writeRecord([a.entry(1), a.entry(2)]);
  a.writeReport(1, a.reportText(1));
  const ra = a.check();
  assert.equal(ra.status, 1, out(ra));
  assert.match(ra.stderr, NOT_DONE(ASK));
  assert.doesNotMatch(ra.stdout, /^final /m);

  const b = round(t);
  b.writeRecord([b.entry(1), b.entry(2)]);
  b.writeReport(1, b.reportText(1).replace(/^COUNT .*\n/m, ''));
  b.writeReport(2, b.reportText(2, { count: 'COUNT C0 H1 M0 L0 BLOCKING C0 H1' }));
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
// fix1: there is no runner state, so a missing report is never "still running": the listener reports when the pane's
// turn ends, and --check then judges the report alone.

test('i1005 C12 a missing report with a stray .started is NOT DONE with the retry or ask-owner advice, never "still running"', t => {
  const one = round(t);
  one.writeRecord([one.entry(1)]);
  one.strayRunFiles(1, null);
  const r1 = one.check();
  assert.equal(r1.status, 1, out(r1));
  assert.equal(r1.stdout, '', out(r1));
  assert.match(r1.stderr, NOT_DONE(RETRY));
  assert.doesNotMatch(r1.stderr, /still running|not ready/);

  const two = round(t);
  two.writeRecord([two.entry(1), two.entry(2)]);
  two.strayRunFiles(2, null);
  const r2 = two.check();
  assert.equal(r2.status, 1, out(r2));
  assert.match(r2.stderr, NOT_DONE(ASK));
  assert.doesNotMatch(r2.stderr, /still running|not ready/);
});

test('i1005 C13 a valid report on an unacknowledged attempt is final (the ack flag is never judged)', t => {
  const s = round(t);
  const e = s.entry(1);
  e.acked = false;
  delete e.acked_at;
  s.writeRecord([e]);
  s.writeReport(1, s.reportText(1));
  const r = s.check();
  assert.equal(r.status, 0, out(r));
  assert.equal(r.stdout, finalLines(HEAD), out(r));
  assert.equal(r.stderr, '', out(r));
});

// #1136: compile the dispatcher's embedded Python and exercise its real Screen/wait/send/clear functions.
// Only monotonic time and the external Herdr calls are adapted; no pane or real Herdr is touched.
const controlledPython = String.raw`
import json, os, sys
script = open(sys.argv[1], encoding='utf-8').read()
source = script.split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
source = source.rsplit('\ntry:\n    sys.exit(main())', 1)[0]
ns = {'__name__': 'isolated_dispatch'}
exec(compile(source, sys.argv[1], 'exec'), ns)
spec = json.load(sys.stdin)
clock = [0.0]
events = []
screens = iter(spec['screens'])
statuses = iter(spec['statuses'])
views = {
    'empty': '────\n> \n────\nfooter',
    'typed': '────\n> audit\n────\nfooter',
    'typedClear': '────\n> /clear\n────\nfooter',
    'match': '> audit\n────\n> \n────\nfooter',
    'other': '> other\n────\n> \n────\nfooter',
    'different': '> different\n────\n> \n────\nfooter',
    'card': 'Requesting permission\n────\n> \n────\nfooter',
    'uncleared': '> old\n────\n> \n────\nfooter',
}
def tick(amount):
    clock[0] = round(clock[0] + amount, 9)
def monotonic():
    return clock[0]
def sleep(amount):
    events.append({'kind': 'sleep', 'at': monotonic(), 'budget': amount})
    tick(amount)
def screen(pane, error, source='recent', timeout=20):
    entry = next(screens)
    events.append({'kind': 'screen', 'at': monotonic(), 'budget': timeout, 'source': source})
    tick(entry.get('dt', 0))
    if entry.get('error'):
        raise error(entry['error'])
    return ns['Screen'](views[entry['view']])
def herdr_json(args, error=ns['Refused'], timeout=20):
    entry = next(statuses)
    events.append({'kind': 'get', 'at': monotonic(), 'budget': timeout})
    tick(entry.get('dt', 0))
    if entry.get('error'):
        raise error(entry['error'])
    return {'agent': {'agent_status': entry['status']}}
def run_herdr(args, error=ns['Refused'], timeout=20):
    events.append({'kind': 'key', 'at': monotonic(), 'args': args, 'budget': timeout})
    return ''
ns['time'].monotonic = monotonic
ns['time'].sleep = sleep
ns.update(screen=screen, herdr_json=herdr_json, run_herdr=run_herdr, START=0.8, CLEAR=0.8, POLL=0.02)
try:
    if spec['operation'] == 'send':
        ns['send']('w1:pF', 'audit')
    elif spec['operation'] == 'clear':
        ns['clear']('w1:pF', False)
    else:
        view, status, ok = ns['wait']('w1:pF', 0.8, lambda v, st: st == 'working' and v.shows('audit'))
        result = {'view': next((k for k, text in views.items() if view.lines == ns['Screen'](text).lines), '?'), 'status': status, 'ok': ok}
except (ns['NotAcked'], ns['Refused'], ns['Stopped']) as exc:
    result = {'error': type(exc).__name__, 'message': str(exc)}
else:
    if spec['operation'] != 'wait':
        result = {'ok': True}
print(json.dumps({'result': result, 'events': events, 'now': monotonic()}))
`;

const controlled = spec => {
  const r = spawnSync('python3', ['-B', '-c', controlledPython, helper], {
    input: JSON.stringify(spec), encoding: 'utf8',
    env: { ...env0, MADO_DISPATCH_DIR: here }, timeout: 10000,
  });
  assert.equal(r.status, 0, out(r));
  return JSON.parse(r.stdout);
};
const S = (view, dt = 0, error) => ({ view, dt, error });
const G = (status, dt = 0, error) => ({ status, dt, error });
const sendScreens = (...waitScreens) => [S('empty'), S('typed'), ...waitScreens];
const clearScreens = (...waitScreens) => [S('empty'), S('typedClear'), ...waitScreens];
const withGuards = (...waitStatuses) => [G('idle'), G('idle'), ...waitStatuses];
const keys = run => run.events.filter(e => e.kind === 'key').map(e => e.args);
const reads = run => run.events.filter(e => e.kind === 'screen' || e.kind === 'get');
const expectedSendKeys = [['pane', 'send-text', 'w1:pF', 'audit'], ['pane', 'send-keys', 'w1:pF', 'Enter']];
const expectedClearKeys = [['pane', 'send-text', 'w1:pF', '/clear'], ['pane', 'send-keys', 'w1:pF', 'Enter']];
const bounded = run => {
  for (const event of run.events) {
    if (event.kind === 'screen' || event.kind === 'get') {
      assert.ok(event.at < 0.8, JSON.stringify(event));
      assert.ok(event.budget > 0 && event.budget <= Math.min(20, 0.8 - event.at) + 1e-9, JSON.stringify(event));
    }
    if (event.kind === 'sleep') assert.ok(event.budget >= 0 && event.budget <= Math.min(0.02, 0.8 - event.at) + 1e-9, JSON.stringify(event));
  }
};

test('i1136 first screen crossing retains latest card for send and latest empty for clear', () => {
  const sent = controlled({ operation: 'send', screens: sendScreens(S('card', 0.8)), statuses: withGuards() });
  assert.deepEqual(sent.result, { error: 'NotAcked', message: 'a permission prompt is waiting on w1:pF (status None); answer it by hand (never with Enter) or press Escape' });
  assert.deepEqual(keys(sent), expectedSendKeys);
  assert.deepEqual(reads(sent).map(e => e.kind), ['get', 'screen', 'get', 'screen', 'screen']);
  bounded(sent);
  const cleared = controlled({ operation: 'clear', screens: clearScreens(S('empty', 0.8)), statuses: withGuards() });
  assert.deepEqual(cleared.result, { error: 'Refused', message: '/clear did not empty the agy-auditor conversation on w1:pF within 0.8s (status None); nothing was sent' });
  assert.deepEqual(keys(cleared), expectedClearKeys);
  bounded(cleared);
});

test('i1136 later screen crossing retains latest screen and last observed working in send and clear', () => {
  const sent = controlled({ operation: 'send', screens: sendScreens(S('other'), S('card', 0.78)), statuses: withGuards(G('working')) });
  assert.deepEqual(sent.result, { error: 'NotAcked', message: 'a permission prompt is waiting on w1:pF (status working); answer it by hand (never with Enter) or press Escape' });
  assert.deepEqual(keys(sent), expectedSendKeys);
  assert.deepEqual(reads(sent).map(e => e.kind), ['get', 'screen', 'get', 'screen', 'screen', 'get', 'screen']);
  bounded(sent);
  const missing = controlled({ operation: 'send', screens: sendScreens(S('other'), S('different', 0.78)), statuses: withGuards(G('working')) });
  assert.deepEqual(missing.result, { error: 'NotAcked', message: 'the conversation on w1:pF does not show the prompt within 0.8s (status working)' });
  assert.deepEqual(keys(missing), expectedSendKeys);
  bounded(missing);
  const stale = controlled({ operation: 'send', screens: sendScreens(S('other'), S('match', 0.78)), statuses: withGuards(G('working')) });
  assert.deepEqual(stale.result, { error: 'NotAcked', message: 'agy-auditor did not reach working within 0.8s (status working)' });
  assert.deepEqual(keys(stale), expectedSendKeys);
  bounded(stale);
  const cleared = controlled({ operation: 'clear', screens: clearScreens(S('uncleared'), S('empty', 0.78)), statuses: withGuards(G('working')) });
  assert.deepEqual(cleared.result, { error: 'Refused', message: '/clear did not empty the agy-auditor conversation on w1:pF within 0.8s (status working); nothing was sent' });
  assert.deepEqual(keys(cleared), expectedClearKeys);
  bounded(cleared);
});

test('i1136 status get crossing and NotAcked crossing refuse with completed observations', () => {
  const status = controlled({ operation: 'wait', screens: [S('match')], statuses: [G('working', 0.8)] });
  assert.deepEqual(status.result, { view: 'match', status: 'working', ok: false });
  bounded(status);
  const lateGet = controlled({ operation: 'wait', screens: [S('other'), S('different', 0.6)], statuses: [G('working'), G(null, 0.2, 'get failed')] });
  assert.deepEqual(lateGet.result, { view: 'different', status: 'working', ok: false });
  bounded(lateGet);
  const lateScreen = controlled({ operation: 'wait', screens: [S('other'), S(null, 0.78, 'screen failed')], statuses: [G('working')] });
  assert.deepEqual(lateScreen.result, { view: 'other', status: 'working', ok: false });
  bounded(lateScreen);
  const early = controlled({ operation: 'wait', screens: [S(null, 0.1, 'screen failed')], statuses: [] });
  assert.deepEqual(early.result, { error: 'NotAcked', message: 'screen failed' });
  bounded(early);
});

test('i1136 timely send and clear still succeed and timely clear card still stops', () => {
  const sent = controlled({ operation: 'send', screens: sendScreens(S('match', 0.3)), statuses: withGuards(G('working')) });
  assert.deepEqual(sent.result, { ok: true });
  assert.deepEqual(keys(sent), expectedSendKeys);
  bounded(sent);
  const cleared = controlled({ operation: 'clear', screens: clearScreens(S('empty', 0.3)), statuses: withGuards(G('idle')) });
  assert.deepEqual(cleared.result, { ok: true });
  assert.deepEqual(keys(cleared), expectedClearKeys);
  bounded(cleared);
  const card = controlled({ operation: 'clear', screens: clearScreens(S('card', 0.3)), statuses: withGuards(G('idle')) });
  assert.deepEqual(card.result, { error: 'Stopped', message: 'a permission prompt appeared on w1:pF after /clear; nothing more sent (answer it by hand, never with Enter)' });
  assert.deepEqual(keys(card), expectedClearKeys);
  bounded(card);
});

test('i1136 a later completed None status replaces previously observed working', () => {
  const run = controlled({ operation: 'wait', screens: [S('other'), S('different', 0.6)], statuses: [G('working'), G(null, 0.2)] });
  assert.deepEqual(run.result, { view: 'different', status: null, ok: false });
  assert.deepEqual(reads(run).map(e => e.kind), ['screen', 'get', 'screen', 'get']);
  bounded(run);
});

test('i1136 an early status read error propagates unchanged', () => {
  const run = controlled({ operation: 'wait', screens: [S('other', 0.1)], statuses: [G(null, 0.1, 'get failed early')] });
  assert.deepEqual(run.result, { error: 'NotAcked', message: 'get failed early' });
  assert.deepEqual(reads(run).map(e => e.kind), ['screen', 'get']);
  bounded(run);
});

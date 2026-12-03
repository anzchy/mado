import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

// Issue 1005 WI-2/WI-3: stage 2 of the audit pipeline. dispatch-agy-audit.sh sends agy-auditor both stage-1 reports of
// a round only when both are valid for that round and head, writes the round's files (diff, filled synthesis request,
// filled permission settings, prompt) into the agy-auditor folder, and launches agy-audit-run.sh in the agy-auditor
// pane. The runner writes <report>.started before agy and <report>.exit after it, and runs agy headless with the
// narrow settings file and never the skip-permissions flag. Two attempts per head, then the owner is asked.
// Matrix: .claude/tdd-guardian/tests-20261203-031238-i1005.md (T1-T3, D1-D17, R1-R8, addendum A1-A6).
// Never the real herdr or agy: bin/ with the fakes comes first on PATH and MADO_AGY_BIN names the fake.
const here = path.dirname(fileURLToPath(import.meta.url));
const skill = path.resolve(here, '..');
const helper = path.join(here, 'dispatch-agy-audit.sh');
const runner = path.join(here, 'agy-audit-run.sh');
const fakeDir = path.join(here, 'fixtures', 'dispatch-agy-audit');
const templatePath = path.join(skill, 'references', 'templates', 'agy-synthesis-request.md');
const permissionsPath = path.join(skill, 'references', 'agy-auditor-permissions.json');
// The flag is built from two parts so this file never carries it.
const SKIP_FLAG = '--dangerously-' + 'skip-permissions';
const ROUND = 'i1005-r1';
const BRANCH = 'task/1005-demo';
const PANE = 'w1:p7';
const MODEL = 'gemini-4-neon-medium';
const AUDITORS = ['gpt-auditor', 'opus-auditor'];
const PLACEHOLDERS = ['ROUND', 'HEAD', 'BASE', 'WORKTREE', 'AUDIT_REQUEST', 'GPT_REPORT', 'OPUS_REPORT', 'DIFF', 'REPORT', 'REPORT_TASK'];
const START_SECS = '0.8';

const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_') && !key.startsWith('MADO_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const underTmp = p => ['/tmp', '/private/tmp'].some(t => p === t || p.startsWith(t + '/'));
const out = r => `exit ${r.status}${r.signal ? ` signal ${r.signal}` : ''}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
const isoSecs = secs => new Date(secs * 1000).toISOString().replace('.000Z', 'Z');
const alive = pid => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; } };
const validPid = pid => Number.isInteger(pid) && pid > 1;
async function waitFor(pred, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (pred()) return true; await sleep(20); }
  return pred();
}
// Reads that assert presence first, so a missing artifact is an assertion failure that names what is missing.
function readText(file, what) {
  assert.ok(fs.existsSync(file), `${what} was not written (${file})`);
  return fs.readFileSync(file, 'utf8');
}
function readJSON(file, what) {
  const text = readText(file, what);
  try { return JSON.parse(text); } catch (e) { return assert.fail(`${what} (${file}) is not JSON: ${e.message}`); }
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
// Sorted recursive listing: files as [rel, size, mtimeMs, sha256], symlinks as [rel, 'link', target]; directories by
// name only (a probe file created and removed changes a directory's mtime but leaves nothing behind).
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
const noLeak = (r, label = '') => {
  const leaked = `${r.stdout}\n${r.stderr}`.split('\n').filter(line => /C9 H8|STAGE1TOKEN/.test(line));
  assert.deepEqual(leaked, [], `${label} a stage-1 verdict or COUNT leaked into the dispatch output`);
};

const realTmpDir = prefix => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), prefix)));
  assert.ok(!underTmp(dir), `fixture dir ${dir} is under /tmp; set TMPDIR to a directory outside /tmp (the agy dir may not be under /tmp)`);
  return dir;
};

// The shared scenario of the matrix: a task worktree at base -> c1 (`add b`) -> head (`fix a`), a done stage-1 record
// with both reports (same basename, the real layout), an agy-auditor folder, a fake herdr and a fake agy.
function scenario(t, opts = {}) {
  const dir = realTmpDir('mado-i1005-ad-');
  const holds = [];
  const cleanups = [];
  const statePath = path.join(dir, 'herdr-state.json');
  t.after(async () => {
    for (const hold of holds) { try { fs.writeFileSync(hold, ''); } catch { /* fixture already gone */ } }
    let pids = [];
    try { pids = JSON.parse(fs.readFileSync(statePath, 'utf8')).pids.filter(validPid); } catch { pids = []; }
    for (const pid of pids) {
      if (!(await waitFor(() => !alive(pid), 20000))) { try { process.kill(-pid, 'SIGKILL'); } catch { /* gone */ } }
    }
    for (const fn of cleanups.reverse()) { try { fn(); } catch { /* best effort */ } }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  // Issue 891: link the checked-in fakes (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  fs.symlinkSync(path.join(fakeDir, 'fake-agy.cjs'), path.join(bin, 'agy'));
  const home = path.join(dir, 'home');
  fs.mkdirSync(home);
  const repo = path.join(dir, 'opus-imple-9');
  fs.mkdirSync(path.join(repo, 'src'), { recursive: true });
  git(repo, 'init', '-q', '-b', 'main');
  fs.writeFileSync(path.join(repo, 'src', 'a.txt'), 'one\n');
  git(repo, 'add', 'src/a.txt');
  git(repo, 'commit', '-q', '-m', 'base');
  const base = git(repo, 'rev-parse', 'HEAD');
  git(repo, 'switch', '-q', '--detach');
  const wtParent = opts.wtParent ? path.join(dir, opts.wtParent) : dir;
  fs.mkdirSync(wtParent, { recursive: true });
  git(repo, 'worktree', 'add', '-q', '-b', BRANCH, path.join(wtParent, '1005-demo'), 'main');
  const wt = fs.realpathSync(path.join(wtParent, '1005-demo'));
  fs.writeFileSync(path.join(wt, 'src', 'b.txt'), 'x\n');
  git(wt, 'add', 'src/b.txt');
  git(wt, 'commit', '-q', '-m', 'add b');
  const c1 = git(wt, 'rev-parse', 'HEAD');
  fs.writeFileSync(path.join(wt, 'src', 'a.txt'), 'two\n');
  git(wt, 'commit', '-q', '-am', 'fix a');
  const head = git(wt, 'rev-parse', 'HEAD');

  const herdrDir = path.join(dir, 'herdr');
  for (const name of ['delegator', ...AUDITORS]) fs.mkdirSync(path.join(herdrDir, name), { recursive: true });
  const agyDir = opts.agyParent ? path.join(dir, opts.agyParent, 'agy-auditor') : path.join(herdrDir, 'agy-auditor');
  fs.mkdirSync(agyDir, { recursive: true });
  const records = path.join(dir, 'records');
  fs.mkdirSync(records);
  const T = Math.floor(Date.now() / 1000) - 120;
  const dispatchedAt = isoSecs(T);
  const requests = Object.fromEntries(AUDITORS.map(name => [name, path.join(herdrDir, 'delegator', `${ROUND}-request-${name}.md`)]));
  for (const name of AUDITORS) fs.writeFileSync(requests[name], `Audit ${ROUND} at head ${head}. Report: ${path.join(herdrDir, name, `${ROUND}.md`)}\n`);
  const reports = Object.fromEntries(AUDITORS.map(name => [name, path.join(herdrDir, name, `${ROUND}.md`)]));
  const stage1Text = (name, h = head) => [`# ${name} report`, `VERDICT STAGE1TOKEN-${name} @ ${h.slice(0, 7)}`, `Report-Task: ${ROUND}`, '',
    '| # | Severity | Finding |', '|---|---|---|', `| 1 | Critical | stage-1 finding by ${name} |`, '', 'COUNT C9 H8 M7 L6 BLOCKING C9 H8', ''].join('\n');
  const writeReport = (name, text, mtimeSecs = T + 5) => {
    fs.writeFileSync(reports[name], text);
    fs.utimesSync(reports[name], mtimeSecs, mtimeSecs);
  };
  const stage1Record = (h = head) => ({ task: ROUND, worktree: wt, branch: BRANCH, head: h, done: true, auditors: Object.fromEntries(AUDITORS.map((name, i) => [name,
    { pane: `w1:p${5 + i}`, request: requests[name], report: reports[name], head: h, dispatched_at: dispatchedAt, acked: true, acked_at: isoSecs(T + 1) }])) });
  const stage1Path = path.join(records, `${ROUND}-dispatch.json`);
  const writeStage1 = (record, file = stage1Path) => fs.writeFileSync(file, JSON.stringify(record, null, 2) + '\n');
  for (const name of AUDITORS) writeReport(name, stage1Text(name));
  writeStage1(stage1Record());
  fs.writeFileSync(statePath, JSON.stringify({ calls: [], pids: [] }));
  const agyLogPath = path.join(dir, 'agy-log.jsonl');
  const env = { ...env0, HOME: home, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY: JSON.stringify(opts.herdr || {}), MADO_FIXTURE_AGY_STATE: statePath,
    MADO_FAKE_AGY: JSON.stringify(opts.agy || {}), MADO_FAKE_AGY_LOG: agyLogPath, MADO_AGY_BIN: path.join(bin, 'agy'),
    MADO_DISPATCH_START_SECS: START_SECS, MADO_DISPATCH_POLL_SECS: '0.02' };
  const flags = { worktree: '--worktree', branch: '--branch', head: '--head', base: '--base', agyPane: '--agy-pane', agyDir: '--agy-dir', recordDir: '--record-dir' };
  const args = (over = {}) => {
    const v = { round: ROUND, worktree: wt, branch: BRANCH, head, base, agyPane: PANE, agyDir, recordDir: records, ...over };
    const list = [v.round];
    for (const [key, flag] of Object.entries(flags)) if (v[key] !== null && v[key] !== undefined) list.push(flag, v[key]);
    return list;
  };
  const runArgs = list => spawnSync('/bin/bash', [helper, ...list], { env, encoding: 'utf8', timeout: 60000 });
  const run = (over = {}) => runArgs(args(over));
  const herdrState = () => JSON.parse(fs.readFileSync(statePath, 'utf8'));
  const stateChanging = () => herdrState().calls.filter(c => !(c.argv[0] === 'agent' && c.argv[1] === 'list'));
  const attempt = (n, dirOf = agyDir) => {
    const stem = path.join(dirOf, `${ROUND}-agy${n}`);
    return { report: `${stem}.md`, started: `${stem}.md.started`, exit: `${stem}.md.exit`, log: `${stem}.md.log`,
      diff: `${stem}-diff.patch`, request: `${stem}-request.md`, settings: `${stem}-settings.json`, prompt: `${stem}-prompt.txt` };
  };
  const finalPath = path.join(records, `${ROUND}-final-dispatch.json`);
  return {
    dir, bin, home, repo, wt, base, c1, head, herdrDir, agyDir, records, T, dispatchedAt, requests, reports, env, statePath,
    stage1Path, finalPath, agyLogPath, args, run, runArgs, attempt, stage1Text, writeReport, stage1Record, writeStage1, stateChanging,
    setHerdr: value => { env.MADO_FIXTURE_AGY = JSON.stringify(value); },
    setAgy: value => { env.MADO_FAKE_AGY = JSON.stringify(value); },
    finalRecord: () => readJSON(finalPath, 'the final dispatch record'),
    agyLog: () => (fs.existsSync(agyLogPath) ? fs.readFileSync(agyLogPath, 'utf8').split('\n').filter(Boolean).map(l => JSON.parse(l)) : []),
    snapshot: (dirOf = agyDir) => ({ agy: listing(dirOf), records: listing(records), herdr: stateChanging().map(c => c.argv.join(' ')) }),
    hold: name => { const file = path.join(dir, name); holds.push(file); return file; },
    cleanup: fn => cleanups.push(fn),
    waitExit: (report, ms = 20000) => waitFor(() => fs.existsSync(`${report}.exit`), ms),
  };
}

function assertDispatched(s, r, n, { head = s.head, dirOf = s.agyDir } = {}) {
  assert.equal(r.status, 0, out(r));
  assert.deepEqual(r.stdout.trim().split('\n'), [
    `dispatched ${ROUND} @ ${head}: agy-auditor acknowledged (attempt ${n} of 2)`,
    `report: agy-auditor ${s.attempt(n, dirOf).report}`,
    `report-task: ${ROUND}-agy${n}`,
  ], out(r));
}
async function dispatchAndFinish(s, n, over = {}, { dirOf = s.agyDir } = {}) {
  const r = s.run(over);
  assertDispatched(s, r, n, { head: over.head ?? s.head, dirOf });
  assert.ok(await s.waitExit(s.attempt(n, dirOf).report), `the runner never wrote ${s.attempt(n, dirOf).report}.exit`);
  return r;
}
function assertRefused(r, reason, { usage = false, label = '' } = {}) {
  assert.equal(r.status, 2, `${label}\n${out(r)}`);
  if (!usage) assert.match(r.stderr, /^dispatch-agy-audit: refused: /m, `${label}\n${out(r)}`);
  assert.match(r.stderr, reason, `${label}\n${out(r)}`);
  assert.doesNotMatch(r.stdout, /^dispatched /m, label);
}
const NOT_DONE = new RegExp(`^NOT DONE ${ROUND}: agy-auditor not acknowledged \\((.+)\\)$`, 'm');
// Refused before any write: agy-dir, record-dir and herdr's state-changing calls are the same before and after (D5).
function assertConserved(s, run, reason, { usage = false, label = '', dirOf = s.agyDir } = {}) {
  const before = s.snapshot(dirOf);
  const r = run();
  assertRefused(r, reason, { usage, label });
  assert.deepEqual(s.snapshot(dirOf), before, `${label}: a refusal changed the agy dir, the record dir or the pane`);
  noLeak(r, label);
  return r;
}

// ---------------------------------------------------------------------------------------------------------------
// WI-2: the synthesis request template.

test('i1005 T1 the synthesis template has exactly the ten placeholders, each at least once', () => {
  const text = readText(templatePath, 'the synthesis template');
  const found = [...new Set((text.match(/\{\{[^}]*\}\}/g) || []).map(p => p.slice(2, -2)))].sort();
  assert.deepEqual(found, [...PLACEHOLDERS].sort());
});

test('i1005 T2 the filled request round-trips to the template (no placeholder left, none swapped)', async t => {
  const s = scenario(t);
  await dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const filled = readText(a.request, 'the filled synthesis request');
  assert.ok(!filled.includes('{{'), 'a placeholder was left unfilled');
  const values = { ROUND, HEAD: s.head, BASE: s.base, WORKTREE: s.wt, AUDIT_REQUEST: s.requests['gpt-auditor'], GPT_REPORT: s.reports['gpt-auditor'],
    OPUS_REPORT: s.reports['opus-auditor'], DIFF: a.diff, REPORT: a.report, REPORT_TASK: `${ROUND}-agy1` };
  let back = filled;
  for (const [key, value] of Object.entries(values).sort((x, y) => y[1].length - x[1].length)) back = back.split(value).join(`{{${key}}}`);
  assert.equal(back, readText(templatePath, 'the synthesis template'));
});

test('i1005 T3 the filled request carries the rules and the report shape', async t => {
  const s = scenario(t);
  await dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const text = readText(a.request, 'the filled synthesis request').replace(/\s+/g, ' ');
  for (const re of [/CONFIRMED/, /REFUTED/, /UNVERIFIABLE/, /docs\/agents\/audit-dimensions\.md/, /no shell commands/i, /file read tool/i,
    new RegExp(`Report-Task: ${ROUND}-agy1\\b`), /STAGE1 gpt=/, /COUNT C/, /BLOCKING C/, /VERDICT/, new RegExp(`\\bonly\\b.{0,80}${esc(a.report)}`, 'i')]) {
    assert.match(text, re);
  }
  assert.ok(text.includes(s.reports['gpt-auditor']) && text.includes(s.reports['opus-auditor']), 'both stage-1 reports are named');
});

// ---------------------------------------------------------------------------------------------------------------
// WI-3: dispatch mode.

test('i1005 D1 happy path: artifacts, the pane command, the acknowledgment and the record', async t => {
  const s = scenario(t);
  const r = await dispatchAndFinish(s, 1);
  noLeak(r, 'D1');
  const a = s.attempt(1);
  assert.deepEqual(fs.readdirSync(s.agyDir).sort(), [`${ROUND}-agy1-diff.patch`, `${ROUND}-agy1-prompt.txt`, `${ROUND}-agy1-request.md`, `${ROUND}-agy1-settings.json`,
    `${ROUND}-agy1.md`, `${ROUND}-agy1.md.exit`, `${ROUND}-agy1.md.log`, `${ROUND}-agy1.md.started`].sort());
  const prompt = readText(a.prompt, 'the prompt');
  assert.ok(!prompt.endsWith('\n'), 'the prompt ends without a newline (G3: $(cat) would strip it)');
  assert.match(prompt, new RegExp(`^Report-Task: ${ROUND}-agy1$`, 'm'));
  assert.ok(prompt.includes(a.request) && prompt.includes(a.report), prompt);
  assert.match(readText(a.started, 'the .started file'), new RegExp(`^Report-Task: ${ROUND}-agy1$`, 'm'));
  assert.equal(readText(a.exit, 'the .exit file').trim(), '0');
  const rec = s.finalRecord();
  assert.equal(rec.attempts.length, 1);
  const at = rec.attempts[0];
  assert.equal(at.head, s.head);
  assert.equal(at.report, a.report);
  assert.equal(at.report_task, `${ROUND}-agy1`);
  assert.deepEqual(at.stage1, { gpt: s.reports['gpt-auditor'], opus: s.reports['opus-auditor'] });
  assert.match(at.dispatched_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.equal(at.acked, true);
  // The pane was renamed, then given exactly one command: the runner with the round's four paths.
  const calls = s.stateChanging();
  assert.equal(calls.length, 2, JSON.stringify(calls));
  assert.deepEqual(calls[0].argv, ['pane', 'rename', PANE, 'agy-auditor']);
  assert.deepEqual(calls[1].argv.slice(0, 3), ['pane', 'run', PANE]);
  const words = calls[1].words;
  assert.ok(Array.isArray(words) && words.length === 6, `pane run command: ${calls[1].argv[3]}`);
  assert.equal(words[0], 'bash');
  assert.equal(fs.realpathSync(words[1]), fs.realpathSync(runner));
  assert.deepEqual(words.slice(2), [a.settings, a.prompt, s.wt, a.report]);
  // The real runner ran agy in the worktree with the prompt file's exact text.
  const log = s.agyLog();
  assert.equal(log.length, 1);
  assert.equal(log[0].cwd, s.wt);
  assert.equal(log[0].startedExisted, true);
  assert.deepEqual(log[0].argv, ['--model', MODEL, '--settings', a.settings, '--print-timeout', '45m', '-p', prompt]);
});

test('i1005 D2 the diff artifact is the real range and a configured diff.external never runs', async t => {
  const s = scenario(t);
  const ext = path.join(s.dir, 'ext.sh');
  const marker = path.join(s.dir, 'MARKER');
  fs.writeFileSync(ext, `#!/bin/sh\ntouch '${marker}'\necho EXT\n`, { mode: 0o755 });
  git(s.wt, 'config', 'diff.external', ext);
  await dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff artifact');
  assert.ok(patch.includes('fix a'), 'the log of the range is in the artifact');
  assert.ok(patch.includes('src/a.txt'));
  assert.match(patch, /^-one$/m);
  assert.match(patch, /^\+two$/m);
  assert.ok(!patch.includes('EXT'), 'the external diff tool output is in the artifact');
  assert.equal(fs.existsSync(marker), false, 'the external diff tool ran');
});

test('i1005 A3 the diff artifact covers base..head, every commit of the range and only it', async t => {
  const s = scenario(t);
  await dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff artifact');
  for (const text of ['add b', 'fix a', 'src/b.txt', 'src/a.txt']) assert.ok(patch.includes(text), text);
  assert.match(patch, /^\+x$/m);

  const narrow = scenario(t);
  await dispatchAndFinish(narrow, 1, { base: narrow.c1 });
  const inner = readText(narrow.attempt(1).diff, 'the diff artifact');
  assert.ok(inner.includes('fix a') && inner.includes('src/a.txt'), inner);
  assert.ok(!inner.includes('src/b.txt') && !inner.includes('add b'), 'a commit before --base is in the artifact');
});

const templateJSON = () => readJSON(permissionsPath, 'the permission template');
function checkSettings(s, expectedAllow, dropOpusRequest) {
  const a = s.attempt(1);
  const raw = readText(a.settings, 'the filled settings');
  assert.ok(!raw.includes('{{'), 'a placeholder was left in the settings');
  const settings = JSON.parse(raw);
  const template = templateJSON();
  assert.deepEqual([...settings.permissions.allow].sort(), [...expectedAllow].sort());
  for (const entry of settings.permissions.allow) {
    const m = /^(read_file|write_file)\((.*)\)$/.exec(entry);
    assert.ok(m, entry);
    if (m[1] === 'read_file') {
      assert.ok(path.isAbsolute(m[2]) && fs.existsSync(m[2]) && fs.statSync(m[2]).isFile(), `read_file target is not an absolute existing file: ${m[2]}`);
      assert.equal(fs.realpathSync(m[2]), m[2], `read_file target is not a real path: ${m[2]}`);
    }
  }
  const writes = settings.permissions.allow.filter(e => e.startsWith('write_file('));
  assert.deepEqual(writes, [`write_file(${a.report})`]);
  assert.equal(path.dirname(a.report), s.agyDir);
  assert.ok(Object.hasOwn(settings, 'agentMode') && settings.agentMode === '', 'agentMode must be present and ""');
  assert.equal(settings.toolPermission, 'request-review');
  for (const key of Object.keys(settings)) assert.ok(Object.hasOwn(template, key), `extra settings key ${key}`);
  for (const key of Object.keys(settings.permissions)) assert.ok(['allow', 'ask', 'deny'].includes(key), `extra permissions key ${key}`);
  for (const list of ['ask', 'deny']) assert.deepEqual(settings.permissions[list] ?? [], template.permissions[list] ?? [], list);
  // A6: replacing the filled values with their placeholders gives the template back.
  const values = { REQUEST: a.request, AUDIT_REQUEST: s.requests['gpt-auditor'], OPUS_AUDIT_REQUEST: s.requests['opus-auditor'],
    GPT_REPORT: s.reports['gpt-auditor'], OPUS_REPORT: s.reports['opus-auditor'], DIFF: a.diff, REPORT: a.report };
  const ordered = Object.entries(values).sort((x, y) => y[1].length - x[1].length);
  const back = settings.permissions.allow.map(entry => ordered.reduce((e, [key, value]) => e.split(value).join(`{{${key}}}`), entry));
  const expected = template.permissions.allow.filter(e => !(dropOpusRequest && e === 'read_file({{OPUS_AUDIT_REQUEST}})'));
  assert.deepEqual([...back].sort(), [...expected].sort());
}

test('i1005 D3(a) the filled settings allow exactly the round files (distinct stage-1 requests)', async t => {
  const s = scenario(t);
  await dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  checkSettings(s, [`read_file(${a.request})`, `read_file(${s.requests['gpt-auditor']})`, `read_file(${s.requests['opus-auditor']})`,
    `read_file(${s.reports['gpt-auditor']})`, `read_file(${s.reports['opus-auditor']})`, `read_file(${a.diff})`, `write_file(${a.report})`], false);
});

test('i1005 D3(b) one shared stage-1 request is allowed once', async t => {
  const s = scenario(t);
  const rec = s.stage1Record();
  rec.auditors['opus-auditor'].request = s.requests['gpt-auditor'];
  s.writeStage1(rec);
  s.requests['opus-auditor'] = s.requests['gpt-auditor'];
  await dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  checkSettings(s, [`read_file(${a.request})`, `read_file(${s.requests['gpt-auditor']})`,
    `read_file(${s.reports['gpt-auditor']})`, `read_file(${s.reports['opus-auditor']})`, `read_file(${a.diff})`, `write_file(${a.report})`], true);
});

// D4 + D5: every refusal exits 2 before any write or state-changing herdr call.
const USAGE = /usage: dispatch-agy-audit\.sh/;
const editRecord = (s, fn) => { const rec = s.stage1Record(); fn(rec); s.writeStage1(rec); };
const editReport = (s, name, fn, mtime) => s.writeReport(name, fn(s.stage1Text(name)), mtime);
const tmpAgyDir = (s, prefix) => {
  const dir = fs.mkdtempSync(prefix);
  s.cleanup(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
};
const REFUSALS = [
  { name: 'args: no --agy-pane', usage: true, prep: () => ({ over: { agyPane: null } }), reason: USAGE },
  { name: 'args: pane p7 (not wN:pX)', usage: true, prep: () => ({ over: { agyPane: 'p7' } }), reason: USAGE },
  { name: 'args: round ../x', usage: true, prep: () => ({ over: { round: '../x' } }), reason: USAGE },
  { name: 'args: unknown flag', usage: true, prep: s => ({ argv: [...s.args(), '--bogus', '1'] }), reason: USAGE },
  { name: 'args: -x in place of the round', usage: true, prep: s => ({ argv: ['-x', ...s.args().slice(1)] }), reason: USAGE },
  { name: 'args: no --base', usage: true, prep: () => ({ over: { base: null } }), reason: USAGE },
  { name: 'args: no --head', usage: true, prep: () => ({ over: { head: null } }), reason: USAGE },
  { name: 'preconditions: wrong branch', prep: s => { git(s.wt, 'switch', '-q', '-c', 'other'); return {}; }, reason: /expected task\/1005-demo/ },
  { name: 'preconditions: --head is not the worktree HEAD', prep: s => ({ over: { head: s.base } }), reason: /head mismatch/ },
  { name: 'base: not an ancestor (orphan commit)', prep: s => {
    const tree = spawnSync('git', ['mktree'], { cwd: s.wt, env: env0, input: '', encoding: 'utf8' }).stdout.trim();
    return { over: { base: git(s.wt, 'commit-tree', tree, '-m', 'orphan') } };
  }, reason: /not an ancestor/ },
  { name: 'base: no such commit', prep: () => ({ over: { base: '0'.repeat(40) } }), reason: /not a commit|not an ancestor/ },
  { name: 'stage-1 record: missing', prep: s => { fs.rmSync(s.stage1Path); return {}; }, reason: /stage-1 record|dispatch\.json/ },
  { name: 'stage-1 record: invalid JSON', prep: s => { fs.writeFileSync(s.stage1Path, '{not json'); return {}; }, reason: /stage-1 record|dispatch\.json/ },
  { name: 'stage-1 record: task is another round', prep: s => { editRecord(s, r => { r.task = 'i1005-r2'; }); return {}; }, reason: /task .*i1005-r2/ },
  { name: 'stage-1 record: head is another head', prep: s => { editRecord(s, r => { r.head = s.base; }); return {}; }, reason: /head/ },
  { name: 'stage-1 record: done false', prep: s => { editRecord(s, r => { r.done = false; }); return {}; }, reason: /done/ },
  { name: 'A4 stage-1 record: no opus-auditor entry', prep: s => { editRecord(s, r => { delete r.auditors['opus-auditor']; }); return {}; }, reason: /opus-auditor/ },
  { name: 'A4 stage-1 record: no gpt-auditor entry', prep: s => { editRecord(s, r => { delete r.auditors['gpt-auditor']; }); return {}; }, reason: /gpt-auditor/ },
  { name: 'A4 stage-1 record: auditors {}', prep: s => { editRecord(s, r => { r.auditors = {}; }); return {}; }, reason: /gpt-auditor|opus-auditor/ },
  ...AUDITORS.flatMap(name => [
    { name: `${name}: no report key in the record`, prep: s => { editRecord(s, r => { delete r.auditors[name].report; }); return {}; }, reason: new RegExp(`${name}.*report`) },
    { name: `${name}: report file deleted`, prep: s => { fs.rmSync(s.reports[name]); return {}; }, reason: new RegExp(`${name}.*report`) },
    { name: `${name}: report older than its dispatched_at`, prep: s => { fs.utimesSync(s.reports[name], s.T - 1, s.T - 1); return {}; }, reason: new RegExp(`${name}.*(mtime|older|stale)`) },
    { name: `${name}: no Report-Task line`, prep: s => { editReport(s, name, x => x.replace(`Report-Task: ${ROUND}\n`, '')); return {}; }, reason: new RegExp(`${name}.*Report-Task`) },
    { name: `${name}: two Report-Task lines`, prep: s => { editReport(s, name, x => `${x}Report-Task: ${ROUND}\n`); return {}; }, reason: new RegExp(`${name}.*Report-Task`) },
    { name: `${name}: Report-Task of a prefix-colliding round`, prep: s => { editReport(s, name, x => x.replace(`Report-Task: ${ROUND}\n`, `Report-Task: ${ROUND}0\n`)); return {}; }, reason: new RegExp(`${name}.*Report-Task`) },
    { name: `${name}: malformed COUNT`, prep: s => { editReport(s, name, x => x.replace(/^COUNT .*$/m, 'COUNT C1 H0 M0')); return {}; }, reason: new RegExp(`${name}.*COUNT`) },
    { name: `${name}: two COUNT lines`, prep: s => { editReport(s, name, x => `${x}COUNT C0 H0 M0 L0 BLOCKING C0 H0\n`); return {}; }, reason: new RegExp(`${name}.*COUNT`) },
    { name: `${name}: no VERDICT line`, prep: s => { editReport(s, name, x => x.replace(/^VERDICT .*\n/m, '')); return {}; }, reason: new RegExp(`${name}.*VERDICT`) },
    { name: `${name}: VERDICT names another head, head7 absent`, prep: s => { editReport(s, name, x => x.split(s.head.slice(0, 7)).join(s.base.slice(0, 7))); return {}; }, reason: new RegExp(`${name}.*(head|VERDICT)`) },
  ]),
  { name: 'agy-dir: relative', prep: () => ({ over: { agyDir: 'herdr/agy-auditor' } }), reason: /absolute/ },
  { name: 'agy-dir: missing', prep: s => ({ over: { agyDir: path.join(s.dir, 'nope', 'agy-auditor') } }), reason: /not a directory|does not exist|missing/ },
  { name: 'agy-dir: not writable (0555)', prep: s => {
    const locked = path.join(s.dir, 'locked-agy');
    fs.mkdirSync(locked);
    fs.chmodSync(locked, 0o555);
    s.cleanup(() => fs.chmodSync(locked, 0o755));
    return { over: { agyDir: locked }, dirOf: locked, after: () => assert.deepEqual(fs.readdirSync(locked), [], 'no probe or file left in the locked dir') };
  }, reason: /not writable/ },
  { name: 'agy-dir: under /tmp', prep: s => { const d = tmpAgyDir(s, '/tmp/mado-i1005-x-'); return { over: { agyDir: d }, dirOf: d }; }, reason: /under \/(private\/)?tmp/ },
  { name: 'agy-dir: under /private/tmp', prep: s => { const d = tmpAgyDir(s, '/private/tmp/mado-i1005-y-'); return { over: { agyDir: d }, dirOf: d }; }, reason: /under \/(private\/)?tmp/ },
  { name: 'agy-dir: a symlink that resolves into /tmp', prep: s => {
    const d = tmpAgyDir(s, '/tmp/mado-i1005-z-');
    const link = path.join(s.dir, 'agy-link');
    fs.symlinkSync(d, link);
    return { over: { agyDir: link }, dirOf: d };
  }, reason: /under \/(private\/)?tmp/ },
  { name: 'attempt report already exists', prep: s => { fs.writeFileSync(s.attempt(1).report, 'old\n'); return {}; }, reason: /already exists/ },
];
for (const row of REFUSALS) {
  test(`i1005 D4/D5 refused, nothing written or launched: ${row.name}`, t => {
    const s = scenario(t);
    const { over, argv, dirOf, after } = row.prep(s);
    assertConserved(s, () => (argv ? s.runArgs(argv) : s.run(over)), row.reason, { usage: row.usage, label: row.name, dirOf });
    assert.equal(fs.existsSync(s.finalPath), false, `${row.name}: a final record was written`);
    if (after) after();
  });
}

for (const [label, offset, ok] of [['(a) exactly dispatched_at', 0, true], ['(b) dispatched_at + 0.999 s', 0.999, true], ['(c) dispatched_at - 0.001 s', -0.001, false]]) {
  test(`i1005 D6 gpt report mtime at ${label}: ${ok ? 'dispatched' : 'refused'}`, async t => {
    const s = scenario(t);
    fs.utimesSync(s.reports['gpt-auditor'], s.T + offset, s.T + offset);
    if (ok) await dispatchAndFinish(s, 1);
    else assertConserved(s, () => s.run(), /mtime|older|stale/, { label });
  });
}

test('i1005 D6(d) opus report a second before its dispatched_at: refused', t => {
  const s = scenario(t);
  fs.utimesSync(s.reports['opus-auditor'], s.T - 1, s.T - 1);
  assertConserved(s, () => s.run(), /mtime|older|stale/, { label: 'D6(d)' });
});

test('i1005 D7 attempts go 1 -> 2 -> refused (ask the owner); a new head starts again at 1', async t => {
  const s = scenario(t, { agy: { exit: 3, report: 'none' } });
  await dispatchAndFinish(s, 1);
  const second = await dispatchAndFinish(s, 2);
  noLeak(second, 'D7 run 2');
  const before = fs.readFileSync(s.finalPath);
  const third = s.run();
  assertRefused(third, /ask the owner/, { label: 'D7 run 3' });
  noLeak(third, 'D7 run 3');
  assert.deepEqual(fs.readFileSync(s.finalPath), before, 'a refused third attempt changed the record');
  assert.deepEqual(s.finalRecord().attempts.map(a => a.report_task), [`${ROUND}-agy1`, `${ROUND}-agy2`]);
  for (const n of [1, 2]) assert.ok(fs.existsSync(s.attempt(n).request) && fs.existsSync(s.attempt(n).exit), `attempt ${n} artifacts kept`);

  fs.writeFileSync(path.join(s.wt, 'src', 'a.txt'), 'three\n');
  git(s.wt, 'commit', '-q', '-am', 'fix2');
  const head2 = git(s.wt, 'rev-parse', 'HEAD');
  s.writeStage1(s.stage1Record(head2));
  for (const name of AUDITORS) s.writeReport(name, s.stage1Text(name, head2));
  s.setAgy({});
  const runsBefore = s.agyLog().length;
  const moved = s.run({ head: head2 });
  assertDispatched(s, moved, 1, { head: head2 });
  assert.ok(await s.waitExit(s.attempt(1).report), 'the head2 runner never finished');
  assert.equal(s.agyLog().length, runsBefore + 1, 'the head2 attempt really ran agy');
  const rec = s.finalRecord();
  assert.equal(rec.attempts.length, 1);
  assert.ok(rec.attempts.every(a => a.head === head2), JSON.stringify(rec.attempts));
  assert.ok(readText(s.attempt(1).request, 'the head2 request').includes(head2), 'the head2 request names head2');
});

test('i1005 D8 attempt numbering follows the oracle over generated outcome sequences (busy never counts)', async t => {
  const OUTCOMES = ['acked', 'noStart', 'runFails', 'busy'];
  const herdrFor = { acked: {}, noStart: { noStart: true }, runFails: { runFails: true }, busy: { busy: true } };
  for (let seed = 1; seed <= 6; seed++) {
    const rand = mulberry32(seed);
    const seq = Array.from({ length: 4 }, () => OUTCOMES[Math.floor(rand() * OUTCOMES.length)]);
    const s = scenario(t);
    let count = 0;
    for (const [i, outcome] of seq.entries()) {
      const label = `seed ${seed} sequence ${seq.join(',')} step ${i} (${outcome})`;
      s.setHerdr(herdrFor[outcome]);
      const before = fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null;
      const r = s.run();
      if (outcome === 'busy' || count >= 2) {
        assert.equal(r.status, 2, `${label}\n${out(r)}`);
        if (outcome !== 'busy') assert.match(r.stderr, /ask the owner/, label);
        assert.deepEqual(fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null, before, `${label}: the record changed`);
        continue;
      }
      count += 1;
      if (outcome === 'acked') {
        assertDispatched(s, r, count);
        assert.ok(await s.waitExit(s.attempt(count).report), `${label}: the runner never finished`);
      } else {
        assert.equal(r.status, 1, `${label}\n${out(r)}`);
        assert.match(r.stderr, NOT_DONE, label);
      }
      const attempts = s.finalRecord().attempts;
      assert.equal(attempts.length, count, label);
      assert.equal(attempts.at(-1).report_task, `${ROUND}-agy${count}`, label);
      assert.equal(attempts.at(-1).acked, outcome === 'acked', label);
    }
  }
});

for (const [label, herdr, reason] of [['(a) the runner never starts', { noStart: true }, /started/], ['(b) pane run fails', { runFails: true }, /pane run/],
  ['(c) the runner starts after the window', { startDelaySecs: 2 }, /started/]]) {
  test(`i1005 D9 not acknowledged ${label}: NOT DONE, artifacts kept, acked false`, async t => {
    const s = scenario(t, { herdr });
    const r = s.run();
    assert.equal(r.status, 1, out(r));
    const m = NOT_DONE.exec(r.stderr);
    assert.ok(m, out(r));
    assert.match(m[1], reason);
    assert.doesNotMatch(r.stdout, /^dispatched /m);
    noLeak(r, `D9 ${label}`);
    const a = s.attempt(1);
    for (const file of [a.diff, a.request, a.settings, a.prompt]) assert.ok(fs.existsSync(file), `${file} kept`);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1);
    assert.equal(at[0].acked, false);
    assert.equal(typeof at[0].reason, 'string');
    assert.ok(at[0].reason.length > 0);
    if (herdr.startDelaySecs) assert.ok(await s.waitExit(a.report), 'the late runner never finished');
  });
}

test('i1005 D10(a) an acknowledged attempt still running blocks the next one until it exits', async t => {
  const s = scenario(t);
  const release = s.hold('release');
  s.setAgy({ holdUntil: release });
  assertDispatched(s, s.run(), 1);
  const a1 = s.attempt(1);
  assert.ok(await waitFor(() => fs.existsSync(a1.started), 10000), 'attempt 1 never started');
  assert.equal(fs.existsSync(a1.exit), false);
  assertConserved(s, () => s.run(), /still running/, { label: 'D10(a)' });
  fs.writeFileSync(release, '');
  assert.ok(await s.waitExit(a1.report), 'attempt 1 never finished after the release');
  await dispatchAndFinish(s, 2);
});

test('i1005 D10(b) a late runner from an unacknowledged attempt also blocks the next one', async t => {
  const s = scenario(t, { herdr: { startDelaySecs: 1.2 } });
  const release = s.hold('release');
  s.setAgy({ holdUntil: release });
  const first = s.run();
  assert.equal(first.status, 1, out(first));
  assert.match(first.stderr, NOT_DONE);
  const a1 = s.attempt(1);
  assert.ok(await waitFor(() => fs.existsSync(a1.started), 10000), 'the late runner never started');
  s.setHerdr({});
  assertConserved(s, () => s.run(), /still running/, { label: 'D10(b)' });
  fs.writeFileSync(release, '');
  assert.ok(await s.waitExit(a1.report), 'the late runner never finished');
});

test('i1005 D11 a .started without the attempt\'s own Report-Task is no acknowledgment', t => {
  const s = scenario(t, { herdr: { fakeStarted: `Report-Task: ${ROUND}-agy11\npid 1\n` } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  assert.match(r.stderr, NOT_DONE);
  assert.doesNotMatch(r.stdout, /^dispatched /m);
  assert.equal(s.finalRecord().attempts[0].acked, false);
});

test('i1005 D12/A2 a leftover .started at the attempt path is refused, never an acknowledgment', t => {
  const s = scenario(t, { herdr: { noStart: true } });
  const started = s.attempt(1).started;
  fs.writeFileSync(started, `Report-Task: ${ROUND}-agy1\npid 99999\n`);
  const old = Date.now() / 1000 - 3600;
  fs.utimesSync(started, old, old);
  const r = assertConserved(s, () => s.run(), /started/, { label: 'D12' });
  assert.doesNotMatch(r.stdout, /^dispatched /m);
  assert.equal(fs.existsSync(s.finalPath), false);
  assert.deepEqual(s.stateChanging(), []);
});

test('i1005 D13 a busy agy-auditor pane is refused and does not count as an attempt', async t => {
  const s = scenario(t, { herdr: { busy: true } });
  assertConserved(s, () => s.run(), /(busy|agent).*w1:p7|w1:p7.*(busy|agent)/, { label: 'D13(a)' });
  assert.equal(fs.existsSync(s.finalPath), false);
  s.setHerdr({});
  await dispatchAndFinish(s, 1);
});

test('i1005 D13(b)/A5 an agent on another pane (w1:p9, w1:p70) does not make w1:p7 busy', async t => {
  await dispatchAndFinish(scenario(t, { herdr: { busyOther: true } }), 1);
  await dispatchAndFinish(scenario(t, { herdr: { agents: [{ pane_id: 'w1:p70', agent: 'agy', name: 'x', agent_status: 'idle' }] } }), 1);
});

test('i1005 A5 any agent on the pane (claude too) is busy', t => {
  const s = scenario(t, { herdr: { agents: [{ pane_id: PANE, agent: 'claude', name: 'someone', agent_status: 'idle' }] } });
  assertConserved(s, () => s.run(), /(busy|agent).*w1:p7|w1:p7.*(busy|agent)/, { label: 'A5' });
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D14/A1 a failing herdr agent list refuses (exit 2), and the next dispatch is attempt 1', async t => {
  const s = scenario(t, { herdr: { listFails: true } });
  assertConserved(s, () => s.run(), /agent list/, { label: 'A1' });
  assert.equal(fs.existsSync(s.finalPath), false);
  s.setHerdr({});
  await dispatchAndFinish(s, 1);
});

test('i1005 D15 paths with a space, a quote and a $ survive the pane command', async t => {
  const s = scenario(t, { wtParent: "w t'1$x", agyParent: "a b'c$d" });
  await dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const log = s.agyLog();
  assert.equal(log.length, 1);
  assert.equal(log[0].cwd, s.wt);
  assert.equal(log[0].argv[3], a.settings);
  assert.ok(fs.existsSync(a.started));
  assert.equal(s.stateChanging().find(c => c.argv[1] === 'run').words.at(-1), a.report);
  for (const stray of ['a', "b'c$d", 'w', "t'1$x", '1$x']) assert.equal(fs.existsSync(path.join(s.dir, stray)), false, `stray ${stray}`);
});

test('i1005 D16 the default agy dir is realpath(HOME/.mado)/herdr/agy-auditor', async t => {
  const s = scenario(t);
  const realMado = path.join(s.dir, 'real-mado');
  const agyDir = path.join(realMado, 'herdr', 'agy-auditor');
  fs.mkdirSync(agyDir, { recursive: true });
  fs.symlinkSync(realMado, path.join(s.home, '.mado'));
  await dispatchAndFinish(s, 1, { agyDir: null }, { dirOf: agyDir });
  const a = s.attempt(1, agyDir);
  const settings = readJSON(a.settings, 'the filled settings');
  assert.deepEqual(settings.permissions.allow.filter(e => e.startsWith('write_file(')), [`write_file(${a.report})`]);
  assert.equal(s.finalRecord().attempts[0].report, a.report);
  assert.ok(!a.report.includes('/.mado/'));
});

test('i1005 D16b the default record dir is realpath(HOME/.mado)/herdr/delegator/dispatch', async t => {
  const s = scenario(t);
  const realMado = path.join(s.dir, 'real-mado');
  const agyDir = path.join(realMado, 'herdr', 'agy-auditor');
  const recordDir = path.join(realMado, 'herdr', 'delegator', 'dispatch');
  fs.mkdirSync(agyDir, { recursive: true });
  fs.mkdirSync(recordDir, { recursive: true });
  fs.symlinkSync(realMado, path.join(s.home, '.mado'));
  s.writeStage1(s.stage1Record(), path.join(recordDir, `${ROUND}-dispatch.json`));
  fs.rmSync(s.stage1Path);
  await dispatchAndFinish(s, 1, { agyDir: null, recordDir: null }, { dirOf: agyDir });
  const rec = readJSON(path.join(recordDir, `${ROUND}-final-dispatch.json`), 'the final record in the default dir');
  assert.equal(rec.attempts[0].report, s.attempt(1, agyDir).report);
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D17 no stage-1 verdict or COUNT leaks into dispatch output (acked, not acked, refused)', async t => {
  const s = scenario(t);
  noLeak(await dispatchAndFinish(s, 1), 'acked');
  s.setHerdr({ noStart: true });
  const notAcked = s.run();
  assert.equal(notAcked.status, 1, out(notAcked));
  assert.match(notAcked.stderr, NOT_DONE);
  noLeak(notAcked, 'not acked');
  const owner = s.run();
  assertRefused(owner, /ask the owner/);
  noLeak(owner, 'ask the owner');
});

// ---------------------------------------------------------------------------------------------------------------
// WI-3: the runner, run directly.

function runnerScenario(t) {
  const dir = realTmpDir('mado-i1005-ar-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync(path.join(fakeDir, 'fake-agy.cjs'), path.join(bin, 'agy'));
  const wt = path.join(dir, 'wt');
  const agyDir = path.join(dir, 'agy-auditor');
  fs.mkdirSync(wt);
  fs.mkdirSync(agyDir);
  let n = 0;
  const make = (promptText, agy = {}) => {
    n += 1;
    const c = { report: path.join(agyDir, `r${n}.md`), prompt: path.join(agyDir, `r${n}-prompt.txt`), settings: path.join(agyDir, `r${n}-settings.json`),
      log: path.join(dir, `agy-log-${n}.jsonl`), promptText, agy };
    fs.writeFileSync(c.prompt, promptText);
    fs.writeFileSync(c.settings, JSON.stringify({ agentMode: '', toolPermission: 'request-review',
      permissions: { allow: [`read_file(${c.prompt})`, `write_file(${c.report})`] } }, null, 2));
    return c;
  };
  const run = (c, envOver = {}, worktree = wt) => {
    const env = { ...env0, HOME: path.join(dir, 'home'), PATH: `${bin}:${process.env.PATH}`, MADO_AGY_BIN: path.join(bin, 'agy'),
      MADO_FAKE_AGY: JSON.stringify(c.agy), MADO_FAKE_AGY_LOG: c.log, ...envOver };
    for (const [key, value] of Object.entries(env)) if (value === undefined) delete env[key];
    return spawnSync('/bin/bash', [runner, c.settings, c.prompt, worktree, c.report], { env, encoding: 'utf8', timeout: 30000 });
  };
  const log = c => (fs.existsSync(c.log) ? fs.readFileSync(c.log, 'utf8').split('\n').filter(Boolean).map(l => JSON.parse(l)) : []);
  return { dir, bin, wt, agyDir, make, run, log };
}
const PROMPT = `Synthesize audit round ${ROUND}.\nReport-Task: ${ROUND}-agy1\nRead the request and write the report.`;

test('i1005 R1 the runner writes .started before agy, runs agy in the worktree, then .exit 0 and the log', t => {
  const rs = runnerScenario(t);
  const c = rs.make(PROMPT);
  const r = rs.run(c);
  const log = rs.log(c);
  assert.equal(log.length, 1, out(r));
  assert.equal(log[0].startedExisted, true, '.started existed before agy started');
  assert.match(log[0].startedText, new RegExp(`^Report-Task: ${ROUND}-agy1$`, 'm'));
  assert.equal(log[0].cwd, rs.wt);
  const started = readText(`${c.report}.started`, 'the .started file');
  assert.match(started, new RegExp(`^Report-Task: ${ROUND}-agy1$`, 'm'));
  assert.match(started, /pid[:= ]\s*\d+/);
  assert.match(started, /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d/);
  assert.equal(readText(`${c.report}.exit`, 'the .exit file').trim(), '0');
  const agyOut = readText(`${c.report}.log`, 'the .log file');
  assert.ok(agyOut.includes('agy-out') && agyOut.includes('agy-err'), agyOut);
  assert.ok(fs.existsSync(c.report), 'the fake agy wrote its report');
});

test('i1005 R2 a non-zero agy exit is recorded in .exit', t => {
  const rs = runnerScenario(t);
  const c = rs.make(PROMPT, { exit: 3, report: 'none' });
  const r = rs.run(c);
  assert.equal(readText(`${c.report}.exit`, 'the .exit file').trim(), '3', out(r));
  assert.ok(readText(`${c.report}.log`, 'the .log file').includes('agy-out'));
  assert.equal(fs.existsSync(c.report), false);
});

test('i1005 R3 agy gets exactly --model --settings --print-timeout 45m -p and never the skip-permissions flag', t => {
  const rs = runnerScenario(t);
  const c = rs.make(PROMPT);
  const r = rs.run(c);
  const log = rs.log(c);
  assert.equal(log.length, 1, out(r));
  assert.deepEqual(log[0].argv, ['--model', MODEL, '--settings', c.settings, '--print-timeout', '45m', '-p', PROMPT]);
  assert.equal(log[0].argv.includes(SKIP_FLAG), false);
  assert.equal(log[0].argv.some(a => a.startsWith('--dangerously')), false);
});

test('i1005 R4 model and binary overrides; empty values fall back to the defaults', t => {
  const rs = runnerScenario(t);
  const a = rs.make(PROMPT);
  const ra = rs.run(a, { MADO_AGY_MODEL: 'gemini-x' });
  assert.equal(rs.log(a)[0]?.argv[1], 'gemini-x', out(ra));
  const b = rs.make(PROMPT);
  const rb = rs.run(b, { MADO_AGY_MODEL: '' });
  assert.equal(rs.log(b)[0]?.argv[1], MODEL, out(rb));
  const c = rs.make(PROMPT);
  const rc = rs.run(c, { MADO_AGY_BIN: undefined });
  assert.equal(rs.log(c).length, 1, `agy from PATH was not run\n${out(rc)}`);
  const d = rs.make(PROMPT);
  const rd = rs.run(d, { MADO_AGY_BIN: '' });
  assert.equal(rs.log(d).length, 1, `agy from PATH was not run for an empty MADO_AGY_BIN\n${out(rd)}`);
});

test('i1005 R5 the prompt reaches agy byte for byte over 30 generated prompts', t => {
  const rs = runnerScenario(t);
  const rand = mulberry32(1005);
  const ALPHABET = [...'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789', ' ', "'", '"', '$', '`', '\\', '!', '*', '?', ';', '&', '|',
    '<', '>', '(', ')', '{', '}', '\t', '\n', '界', '-'];
  for (let i = 0; i < 30; i++) {
    const len = 1 + Math.floor(rand() * 400);
    let text = Array.from({ length: len }, () => ALPHABET[Math.floor(rand() * ALPHABET.length)]).join('');
    const dashed = rand() < 0.25;
    if (dashed) text = `--${text}`;
    const lines = text.split('\n');
    lines.splice(Math.max(dashed ? 1 : 0, Math.floor(rand() * (lines.length + 1))), 0, 'Report-Task: p-agy1');
    text = lines.join('\n');
    if (text.endsWith('\n')) text = `${text.slice(0, -1)}z`;
    const c = rs.make(text);
    const r = rs.run(c);
    const got = rs.log(c)[0]?.argv[7];
    assert.equal(got, text, `prompt ${i} ${JSON.stringify(text)}\n${out(r)}`);
  }
});

test('i1005 R6 a trailing newline of the prompt file is stripped (G3)', t => {
  const rs = runnerScenario(t);
  const c = rs.make('X\nReport-Task: p-agy1\n\n');
  const r = rs.run(c);
  assert.equal(rs.log(c)[0]?.argv[7], 'X\nReport-Task: p-agy1', out(r));
});

test('i1005 R7 a missing worktree means agy never runs (and an existing one runs it)', t => {
  const rs = runnerScenario(t);
  const control = rs.make(PROMPT);
  const rc = rs.run(control);
  assert.equal(rs.log(control).length, 1, `control: agy did not run in an existing worktree\n${out(rc)}`);
  const c = rs.make(PROMPT);
  const r = rs.run(c, {}, path.join(rs.dir, 'gone'));
  assert.notEqual(r.status, 0, out(r));
  assert.equal(fs.existsSync(c.log), false, 'agy ran without its worktree');
});

test('i1005 R8 a missing agy binary still leaves .started and .exit 127', t => {
  const rs = runnerScenario(t);
  const c = rs.make(PROMPT);
  const r = rs.run(c, { MADO_AGY_BIN: path.join(rs.dir, 'nope') });
  assert.ok(fs.existsSync(`${c.report}.started`), `.started missing\n${out(r)}`);
  assert.equal(readText(`${c.report}.exit`, 'the .exit file').trim(), '127');
});

// ---------------------------------------------------------------------------------------------------------------
// Review fix round 1 (Issue 1005): the runner on a signal, and the synthesis request naming both stage-1 requests.
// ESM hoists this import; it sits here so no recorded line above changes.
import { spawn } from 'node:child_process';

// Every live descendant of `root` as [pid, args], from one `ps` listing.
function descendants(root) {
  const r = spawnSync('ps', ['-A', '-o', 'pid=,ppid=,args='], { encoding: 'utf8' });
  assert.equal(r.status, 0, `ps failed: ${r.stderr}`);
  const rows = r.stdout.split('\n').map(line => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line)).filter(Boolean).map(m => [Number(m[1]), Number(m[2]), m[3]]);
  const found = [];
  const queue = [root];
  while (queue.length) {
    const parent = queue.shift();
    for (const [pid, ppid, args] of rows) if (ppid === parent && pid !== parent) { found.push([pid, args]); queue.push(pid); }
  }
  return found;
}

for (const [signal, code] of [['SIGTERM', 143], ['SIGHUP', 129]]) {
  test(`i1005 R9 a ${signal} to the runner while agy runs still writes .exit ${code} and leaves no agy behind`, async t => {
    const rs = runnerScenario(t);
    const hold = path.join(rs.dir, 'agy-hold');
    const c = rs.make(PROMPT, { holdUntil: hold, report: 'none' });
    const agyBin = path.join(rs.bin, 'agy');
    const env = { ...env0, HOME: path.join(rs.dir, 'home'), PATH: `${rs.bin}:${process.env.PATH}`, MADO_AGY_BIN: agyBin,
      MADO_FAKE_AGY: JSON.stringify(c.agy), MADO_FAKE_AGY_LOG: c.log };
    const child = spawn('/bin/bash', [runner, c.settings, c.prompt, rs.wt, c.report], { env, stdio: ['ignore', 'ignore', 'ignore'] });
    const exited = new Promise(resolve => child.once('exit', (status, sig) => resolve({ status, sig })));
    let seen = [];
    t.after(async () => {
      // Release the fake agy, then make sure nothing this test started outlives it.
      try { fs.writeFileSync(hold, ''); } catch { /* fixture already gone */ }
      for (const [pid] of [[child.pid], ...seen]) {
        if (!(await waitFor(() => !alive(pid), 5000))) { try { process.kill(pid, 'SIGKILL'); } catch { /* gone */ } }
      }
    });
    assert.ok(await waitFor(() => rs.log(c).length === 1, 15000), 'the fake agy never started');
    assert.ok(await waitFor(() => descendants(child.pid).some(([, args]) => args.includes(agyBin)), 5000), 'no agy process under the runner');
    seen = descendants(child.pid);
    const agyPids = seen.filter(([, args]) => args.includes(agyBin)).map(([pid]) => pid);
    assert.ok(agyPids.length >= 1, `agy pids: ${JSON.stringify(seen)}`);
    assert.equal(fs.existsSync(`${c.report}.exit`), false, '.exit was written before the signal');

    process.kill(child.pid, signal);
    const done = await Promise.race([exited, sleep(10000).then(() => null)]);
    assert.ok(done, `the runner did not exit within 10 s of ${signal}`);
    assert.ok(await waitFor(() => fs.existsSync(`${c.report}.exit`), 2000), `.exit was not written after ${signal}`);
    assert.equal(fs.readFileSync(`${c.report}.exit`, 'utf8').trim(), String(code));
    assert.ok(await waitFor(() => agyPids.every(pid => !alive(pid)), 3000),
      `agy outlived the runner after ${signal}: ${agyPids.filter(alive).join(' ')}`);
    assert.equal(fs.existsSync(hold), false, 'the hold was released, so agy did not just finish on its own');
  });
}

test('i1005 D18(b) one shared stage-1 request: the filled synthesis request names it, no placeholder left', async t => {
  const s = scenario(t);
  const rec = s.stage1Record();
  rec.auditors['opus-auditor'].request = s.requests['gpt-auditor'];
  s.writeStage1(rec);
  await dispatchAndFinish(s, 1);
  const filled = readText(s.attempt(1).request, 'the filled synthesis request');
  assert.ok(!filled.includes('{{'), 'a placeholder was left unfilled');
  assert.ok(filled.includes(fs.realpathSync(s.requests['gpt-auditor'])), 'the filled request does not name the shared request');
});

test('i1005 R10 the runner\'s .log exists before .started is visible, even when tee starts late (gates D10(b) race)', t => {
  const rs = runnerScenario(t);
  // A tee that starts a second late: before the fix the runner's .log appeared only when tee ran, after .started,
  // so a refusal snapshot could see the late runner create a file. The log must already be there.
  const tee = path.join(rs.bin, 'tee');
  fs.writeFileSync(tee, '#!/bin/bash\nsleep 1\nexec /usr/bin/tee "$@"\n', { mode: 0o755 });
  const c = rs.make(PROMPT);
  const r = rs.run(c);
  const log = rs.log(c);
  assert.equal(log.length, 1, out(r));
  assert.equal(log[0].startedExisted, true, '.started existed before agy started');
  assert.equal(log[0].logExisted, true, 'the .log did not exist yet when agy started (it must exist before .started)');
  assert.equal(readText(`${c.report}.exit`, 'the .exit file').trim(), '0');
  const agyOut = readText(`${c.report}.log`, 'the .log file');
  assert.ok(agyOut.includes('agy-out') && agyOut.includes('agy-err'), agyOut);
});

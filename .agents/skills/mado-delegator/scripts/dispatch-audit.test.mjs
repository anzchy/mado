import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// #930 item 3: an audit or confirm round goes to BOTH auditors through one helper, which records each auditor's
// acknowledgment (its agent reached `working` on a prompt naming the head) bound to the head, and reports done only
// when both acknowledged (retro 2026-11-27..29: a confirm request went to one auditor only). gpt-auditor goes through
// start-fresh-codex.sh (/new, the #804 path); opus-auditor is cleared with /clear and must show Context 0% first.
const here = path.dirname(fileURLToPath(import.meta.url));
const helper = path.join(here, 'dispatch-audit.sh');
const freshDir = path.join(here, 'fixtures/fresh-codex');
const fakeDir = path.join(here, 'fixtures/dispatch-audit');
const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env0, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env: env0, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};

function scenario(t, { gpt = { dialog: true }, opus = {}, opusStatus = 'idle' } = {}) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-da-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  // #891: link the checked-in fake (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(path.join(fakeDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  // The implementer's task worktree, on its branch at the audited head.
  const home = path.join(dir, 'opus-imple-9');
  fs.mkdirSync(home);
  git(home, 'init', '-q', '-b', 'main');
  git(home, 'commit', '-q', '--allow-empty', '-m', 'base');
  git(home, 'switch', '-q', '--detach');
  const wt = path.join(dir, '930-demo');
  git(home, 'worktree', 'add', '-q', '-b', 'task/930-demo', wt, 'main');
  git(wt, 'commit', '-q', '--allow-empty', '-m', 'task work');
  const head = git(wt, 'rev-parse', 'HEAD');
  const auditorWt = path.join(dir, 'gpt-auditor');
  fs.mkdirSync(auditorWt);
  const herdrDir = path.join(dir, 'herdr');
  for (const name of ['delegator', 'gpt-auditor', 'opus-auditor']) fs.mkdirSync(path.join(herdrDir, name), { recursive: true });
  const request = name => {
    const file = path.join(herdrDir, 'delegator', `i930-r1-request-${name}.md`);
    fs.writeFileSync(file, `Audit #930 at head ${head}. Report: ${path.join(herdrDir, name, 'i930-r1.md')}\n`);
    return file;
  };
  const gptState = path.join(dir, 'gpt-state.json');
  const opusState = path.join(dir, 'opus-state.json');
  fs.writeFileSync(gptState, JSON.stringify({ phase: 'old', name: 'gpt-auditor', status: 'idle', cwd: auditorWt, reads: 0, prompts: 0, events: [] }));
  fs.writeFileSync(opusState, JSON.stringify({ phase: 'old', name: 'opus-auditor', status: opusStatus, cwd: auditorWt, prompts: 0, events: [] }));
  const records = path.join(dir, 'records');
  const config = path.join(dir, 'codex-config.toml');
  fs.writeFileSync(config, `[sandbox_workspace_write]\nwritable_roots = [\n  "${herdrDir}",\n]\n`);
  const env = { ...env0, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_SCENARIO: JSON.stringify(gpt), MADO_FIXTURE_STATE: gptState,
    MADO_FIXTURE_DIR: freshDir, MADO_FIXTURE_OPUS: JSON.stringify(opus), MADO_FIXTURE_OPUS_STATE: opusState, MADO_FIXTURE_CODEX_NAME: 'gpt-auditor',
    MADO_FRESH_START_SECS: '0.8', MADO_FRESH_CONFIRM_SECS: '0.25', MADO_FRESH_POLL_SECS: '0.02',
    MADO_DISPATCH_START_SECS: '0.8', MADO_DISPATCH_CONFIRM_SECS: '0.25', MADO_DISPATCH_POLL_SECS: '0.02', MADO_CODEX_CONFIG: config };
  const base = () => ['i930-r1', '--worktree', wt, '--branch', 'task/930-demo', '--head', head,
    '--gpt-pane', 'w1:p5', '--gpt-cwd', auditorWt, '--gpt-request', request('gpt-auditor'), '--gpt-report', path.join(herdrDir, 'gpt-auditor', 'i930-r1.md'),
    '--opus-pane', 'w1:p6', '--opus-request', request('opus-auditor'), '--opus-report', path.join(herdrDir, 'opus-auditor', 'i930-r1.md'),
    '--record-dir', records];
  const run = (...extra) => spawnSync('/bin/bash', [helper, ...base(), ...extra], { env, encoding: 'utf8', timeout: 20000 });
  const runArgs = args => spawnSync('/bin/bash', [helper, ...args], { env, encoding: 'utf8', timeout: 20000 });
  const gptS = () => JSON.parse(fs.readFileSync(gptState, 'utf8'));
  const opusS = () => JSON.parse(fs.readFileSync(opusState, 'utf8'));
  const record = () => JSON.parse(fs.readFileSync(path.join(records, 'i930-r1-dispatch.json'), 'utf8'));
  const setGpt = value => { env.MADO_FIXTURE_SCENARIO = JSON.stringify(value); const s = gptS(); Object.assign(s, { phase: 'old', status: 'idle' }); fs.writeFileSync(gptState, JSON.stringify(s)); };
  const setOpus = (value, status = 'idle') => { env.MADO_FIXTURE_OPUS = JSON.stringify(value); const s = opusS(); Object.assign(s, { phase: 'old', status }); fs.writeFileSync(opusState, JSON.stringify(s)); };
  return { dir, wt, head, home, herdrDir, auditorWt, records, run, runArgs, base, gptS, opusS, record, setGpt, setOpus, env };
}
const untouched = s => {
  assert.equal(s.gptS().prompts, 0);
  assert.deepEqual(s.gptS().events, []);
  assert.deepEqual(s.opusS().events, []);
};

test('#930 both auditors acknowledge: done is reported once, with a record bound to the head', t => {
  const s = scenario(t);
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'));
  const rec = s.record();
  assert.equal(rec.task, 'i930-r1');
  assert.equal(rec.head, s.head);
  assert.equal(rec.branch, 'task/930-demo');
  assert.equal(rec.done, true);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    assert.equal(rec.auditors[name].acked, true, name);
    assert.equal(rec.auditors[name].head, s.head, name);
    assert.match(rec.auditors[name].acked_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/, name);
  }
  // gpt-auditor went through /new (#804 helper); its one prompt names the head, the request and the report.
  assert.ok(s.gptS().events.includes('send-new'));
  assert.equal(s.gptS().prompts, 1);
  // opus-auditor was cleared before its one prompt.
  const opus = s.opusS();
  // #1019 fix1: a read-only screen read (the pre-/clear fingerprint) precedes the keys; their order is unchanged.
  assert.deepEqual(opus.events.filter(e => !e.startsWith('pane read')).slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
  assert.equal(opus.prompts, 1);
  assert.ok(opus.lastPrompt.includes(s.head) && opus.lastPrompt.includes('i930-r1-request-opus-auditor.md') && opus.lastPrompt.includes(path.join(s.herdrDir, 'opus-auditor', 'i930-r1.md')), opus.lastPrompt);
  assert.ok(opus.lastPrompt.includes('Report-Task: i930-r1'), opus.lastPrompt);
});

test('#930 one auditor that never starts: NOT DONE names it, the other is still dispatched, the record keeps both states', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  const r = s.run();
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.doesNotMatch(r.stdout, /^dispatched /m);
  assert.match(r.stderr, /^NOT DONE i930-r1: opus-auditor not acknowledged \(.*working.*\)$/m);
  const rec = s.record();
  assert.equal(rec.done, false);
  assert.equal(rec.auditors['gpt-auditor'].acked, true);
  assert.equal(rec.auditors['opus-auditor'].acked, false);
  assert.match(rec.auditors['opus-auditor'].reason, /working/);
  // A prompt that was accepted (the screen left Context 0%) is not sent twice.
  assert.equal(s.opusS().prompts, 1);

  const g = scenario(t, { gpt: { dialog: true, neverStarts: true } });
  const rg = g.run();
  assert.equal(rg.status, 1);
  assert.match(rg.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(.*start-fresh-codex.*\)$/m);
  assert.equal(g.record().auditors['opus-auditor'].acked, true);
  assert.equal(g.record().auditors['gpt-auditor'].acked, false);
});

test('#930 a swallowed opus prompt is retried once; a /clear that never shows Context 0% gets no prompt; a busy pane is not cleared', t => {
  const s = scenario(t, { opus: { swallowFirst: true } });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(s.opusS().prompts, 2);

  const c = scenario(t, { opus: { clearIgnored: true } });
  const rc = c.run();
  assert.equal(rc.status, 1);
  assert.match(rc.stderr, /opus-auditor not acknowledged \(.*Context 0%.*\)/);
  assert.equal(c.opusS().prompts, 0);

  const b = scenario(t, { opusStatus: 'working' });
  const rb = b.run();
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /opus-auditor not acknowledged \(.*working, not idle.*\)/);
  assert.deepEqual(b.opusS().events, []);
});

test('#930 --only redispatches one auditor; acknowledgments for another head never count', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  assert.equal(s.run().status, 1);
  const prompts = s.gptS().prompts;
  s.setOpus({});
  const again = s.run('--only', 'opus');
  assert.equal(again.status, 0, again.stderr + again.stdout);
  assert.match(again.stdout, /^dispatched i930-r1 @ .*: gpt-auditor acknowledged, opus-auditor acknowledged$/m);
  assert.equal(s.gptS().prompts, prompts, 'gpt-auditor was not dispatched again');
  assert.equal(s.record().done, true);
  // An acknowledged auditor is not dispatched twice for one head.
  const twice = s.run('--only', 'gpt');
  assert.equal(twice.status, 2);
  assert.match(twice.stderr, /gpt-auditor already acknowledged i930-r1 at /);

  // The head moves (a fix commit): the old record's acknowledgments are dropped, so one auditor is not done.
  git(s.wt, 'commit', '-q', '--allow-empty', '-m', 'fix');
  const head2 = git(s.wt, 'rev-parse', 'HEAD');
  const args = s.base().map(a => a === s.head ? head2 : a);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const file = args[args.indexOf(name === 'gpt-auditor' ? '--gpt-request' : '--opus-request') + 1];
    fs.writeFileSync(file, `Audit #930 at head ${head2}.\n`);
  }
  s.setOpus({});
  const moved = s.runArgs([...args, '--only', 'opus']);
  assert.equal(moved.status, 1, moved.stderr + moved.stdout);
  assert.match(moved.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(not dispatched for this head\)$/m);
  assert.equal(s.record().head, head2);
  assert.equal(s.record().auditors['gpt-auditor'].acked, false);
});

test('#930 refusals before any pane is touched: preconditions, a request that does not name the head, bad arguments', t => {
  const s = scenario(t);
  git(s.wt, 'switch', '-q', 'main');
  const branch = s.run();
  assert.equal(branch.status, 2);
  assert.match(branch.stderr, /is on branch main, expected task\/930-demo/);
  untouched(s);
  git(s.wt, 'switch', '-q', 'task/930-demo');

  const args = s.base();
  const req = args[args.indexOf('--opus-request') + 1];
  const noHead = s.runArgs(args.map(a => a === req ? path.join(s.dir, 'other.md') : a));
  assert.equal(noHead.status, 2);
  assert.match(noHead.stderr, /request .*other\.md is not a file/);
  fs.writeFileSync(path.join(s.dir, 'other.md'), 'Audit #930 at some older head.\n');
  const stale = s.runArgs(args.map(a => a === req ? path.join(s.dir, 'other.md') : a));
  assert.equal(stale.status, 2);
  assert.match(stale.stderr, new RegExp(`request .*other\\.md does not name the head ${s.head}`));
  for (const bad of [args.slice(1), [...args, '--only', 'both'], args.filter((a, i) => i !== args.indexOf('--gpt-report') && i !== args.indexOf('--gpt-report') + 1),
    ['-x', ...args.slice(1)], ['../i930', ...args.slice(1)]]) {
    const r = s.runArgs(bad);
    assert.equal(r.status, 2, bad.join(' '));
    assert.match(r.stderr, /usage: dispatch-audit\.sh|invalid task/, bad.join(' '));
  }
  untouched(s);
});

// #930 item 4 (from #941): the report path must be one the gpt-auditor's Codex sandbox can write. ~/.mado is a symlink
// to ~/.picsee and the writable roots list only the real path, so the helper resolves the report's directory, refuses
// a report outside the roots of the Codex config (MADO_CODEX_CONFIG, default ~/.codex/config.toml) and under /tmp, and
// names the real path in the prompt and the record. At least six reports landed in /tmp before (#941).
test('#930 a report through a symlinked directory is dispatched with its real path, and printed for the listener', t => {
  const s = scenario(t);
  const link = path.join(s.dir, 'mado');
  fs.symlinkSync(s.herdrDir, link);
  const args = s.base();
  for (const key of ['--gpt-report', '--opus-report']) {
    const at = args.indexOf(key) + 1;
    args[at] = args[at].replace(s.herdrDir, link);
  }
  const r = s.runArgs(args);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const real = name => path.join(s.herdrDir, name, 'i930-r1.md');
  assert.match(r.stdout, new RegExp(`^report: gpt-auditor ${real('gpt-auditor').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  assert.match(r.stdout, new RegExp(`^report: opus-auditor ${real('opus-auditor').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  assert.ok(s.opusS().lastPrompt.includes(real('opus-auditor')), s.opusS().lastPrompt);
  assert.ok(!s.opusS().lastPrompt.includes(link), s.opusS().lastPrompt);
  assert.equal(s.record().auditors['gpt-auditor'].report, real('gpt-auditor'));
});

test('#930 a report outside the writable roots, under /tmp, already present or in a missing directory is refused before any pane', t => {
  const s = scenario(t);
  const args = s.base();
  const at = args.indexOf('--gpt-report') + 1;
  const withReport = file => args.map((a, i) => i === at ? file : a);
  fs.mkdirSync(path.join(s.dir, 'elsewhere'));
  const outside = s.runArgs(withReport(path.join(s.dir, 'elsewhere', 'i930-r1.md')));
  assert.equal(outside.status, 2);
  assert.match(outside.stderr, /gpt-auditor report .*elsewhere\/i930-r1\.md is outside the Codex writable roots/);
  const tmp = fs.mkdtempSync('/tmp/mado-i930-report-');
  t.after(() => fs.rmSync(tmp, { recursive: true, force: true }));
  const inTmp = s.runArgs(withReport(path.join(tmp, 'i930-r1.md')));
  assert.equal(inTmp.status, 2);
  assert.match(inTmp.stderr, /gpt-auditor report .* is under \/tmp; no \/tmp fallback/);
  const existing = path.join(s.herdrDir, 'gpt-auditor', 'i930-r1.md');
  fs.writeFileSync(existing, 'Report-Task: i930-r1\n');
  const stale = s.runArgs(withReport(existing));
  assert.equal(stale.status, 2);
  assert.match(stale.stderr, /gpt-auditor report .* already exists; a round writes a new report/);
  fs.rmSync(existing);
  const missing = s.runArgs(withReport(path.join(s.herdrDir, 'nobody', 'i930-r1.md')));
  assert.equal(missing.status, 2);
  assert.match(missing.stderr, /report directory .*nobody is not a directory/);
  // The opus-auditor report obeys the same rule (one rule for both report paths).
  const ot = args.indexOf('--opus-report') + 1;
  const opusOutside = s.runArgs(args.map((a, i) => i === ot ? path.join(s.dir, 'elsewhere', 'o.md') : a));
  assert.equal(opusOutside.status, 2);
  assert.match(opusOutside.stderr, /opus-auditor report .* is outside the Codex writable roots/);
  untouched(s);
});

test('#930 a missing or unreadable Codex config, or one without writable roots, refuses (fail closed)', t => {
  const s = scenario(t);
  for (const [content, pattern] of [[null, /Codex config .* is not readable/], ['[other]\nx = 1\n', /no \[sandbox_workspace_write\] writable_roots/]]) {
    const config = path.join(s.dir, 'cfg.toml');
    fs.rmSync(config, { force: true });
    if (content !== null) fs.writeFileSync(config, content);
    s.env.MADO_CODEX_CONFIG = config;
    const r = s.run();
    assert.equal(r.status, 2, String(content));
    assert.match(r.stderr, pattern, String(content));
  }
  untouched(s);
});

test('#930 fix1 (gpt H2) a report directory under a writable root that this user cannot write is refused before any pane', t => {
  const s = scenario(t);
  const locked = path.join(s.herdrDir, 'gpt-auditor', 'locked');
  fs.mkdirSync(locked);
  fs.chmodSync(locked, 0o555);
  t.after(() => { if (fs.existsSync(locked)) fs.chmodSync(locked, 0o755); }); // runs after the fixture is removed
  const args = s.base();
  const at = args.indexOf('--gpt-report') + 1;
  const r = s.runArgs(args.map((a, i) => i === at ? path.join(locked, 'i930-r1.md') : a));
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.match(r.stderr, /gpt-auditor report directory .*\/gpt-auditor\/locked is not writable/);
  assert.deepEqual(fs.readdirSync(locked), [], 'no probe or report left behind');
  untouched(s);
  // The writable directory beside it still dispatches, and the probe leaves nothing behind.
  const ok = s.run();
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
  assert.deepEqual(fs.readdirSync(path.join(s.herdrDir, 'gpt-auditor')).sort(), ['locked']);
});

test('#930 fix1 (gpt M1) a MADO_CODEX_CONFIG override prints a warning line; the real ~/.codex/config.toml prints none', t => {
  const s = scenario(t);
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const config = s.env.MADO_CODEX_CONFIG;
  const warning = `dispatch-audit: warning: MADO_CODEX_CONFIG=${config} replaces ~/.codex/config.toml for the report-root check; unset it outside tests`;
  assert.deepEqual(r.stderr.split('\n').filter(line => line.includes('MADO_CODEX_CONFIG')), [warning]);
  // A refused round warns too: the override decides which roots the refusal names.
  const refused = s.runArgs(s.base().map(a => a === s.head ? 'not-a-sha' : a));
  assert.equal(refused.status, 2);
  assert.ok(refused.stderr.includes(warning), refused.stderr);
  // Without the override the roots come from ~/.codex/config.toml, with no warning.
  const home = path.join(s.dir, 'home');
  fs.mkdirSync(path.join(home, '.codex'), { recursive: true });
  fs.copyFileSync(config, path.join(home, '.codex', 'config.toml'));
  delete s.env.MADO_CODEX_CONFIG;
  s.env.HOME = home;
  for (const name of ['gpt-auditor', 'opus-auditor']) fs.rmSync(path.join(s.herdrDir, name, 'i930-r1.md'), { force: true });
  s.setGpt({ dialog: true });
  s.setOpus({});
  const plain = s.runArgs([...s.base().map(a => a === 'i930-r1' ? 'i930-r2' : a)]);
  assert.doesNotMatch(plain.stderr, /MADO_CODEX_CONFIG/);
  assert.equal(plain.status, 0, plain.stderr + plain.stdout);
});

// #1019 (owner 2026-12-05 「dispatch-audit.sh 还是要修复下」): after /clear the live opus-auditor HUD read
// `[Sonnet 5.5] │ opus-auditor git:(HEAD*)` with no `Context N%`, so the Context 0% wait never ended and nothing was sent
// although the session was clear. The /clear gate now waits at most min(MADO_DISPATCH_CLEAR_SECS (default 10),
// MADO_DISPATCH_START_SECS) for: Context 0%, or, when the HUD shows no Context, an empty input box (listen-notify.py's
// classifier, dim suggestion = empty) with the agent idle or done. A HUD showing Context above 0% is never accepted.
// These tests send opus-auditor only: a record with gpt-auditor already acknowledged for the head, then --only opus.
// #1019 fix1 (L1): both /clear timeout reasons name the bound and the variables that set it.
const BOUND_NOTE = '(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS)';
const contextReason = bound => `/clear did not reach Context 0% on w1:p6 within ${bound}s ${BOUND_NOTE}; no prompt sent`;
const CONTEXT_PREFIX = '/clear did not reach Context 0% on w1:p6';
const seedGptAcked = s => {
  fs.mkdirSync(s.records, { recursive: true });
  fs.writeFileSync(path.join(s.records, 'i930-r1-dispatch.json'), JSON.stringify({ task: 'i930-r1', head: s.head,
    auditors: { 'gpt-auditor': { head: s.head, acked: true, acked_at: '2026-12-05T00:00:00Z' } } }));
};
const opusOnly = (t, opus, env = {}) => {
  const s = scenario(t, { opus });
  seedGptAcked(s);
  Object.assign(s.env, env);
  const started = performance.now();
  const r = s.run('--only', 'opus');
  return { s, r, ms: performance.now() - started, opus: s.opusS(), rec: s.record() };
};
const opusReason = r => (/^NOT DONE i930-r1: opus-auditor not acknowledged \((.*)\)$/m.exec(r.stderr) || [])[1];
const assertOpusAcked = ({ s, r, opus, rec }, label = '') => {
  assert.equal(r.status, 0, `${label}\n${r.stderr}${r.stdout}`);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'), label);
  assert.equal(opus.prompts, 1, label);
  assert.equal(rec.auditors['opus-auditor'].acked, true, label);
  assert.equal(rec.auditors['opus-auditor'].reason, undefined, label);
};
const assertOpusRefused = ({ r, opus, rec }, label = '') => {
  assert.equal(r.status, 1, `${label}\n${r.stderr}${r.stdout}`);
  assert.equal(r.signal, null, label);
  assert.equal(opus.prompts, 0, `${label}: a prompt was sent into a session not shown clear`);
  assert.ok(!opus.events.some(e => e.startsWith('agent prompt')), label);
  assert.equal(rec.auditors['opus-auditor'].acked, false, label);
  const reason = opusReason(r);
  assert.ok(reason, `${label}: no NOT DONE line for opus-auditor\n${r.stderr}`);
  assert.equal(rec.auditors['opus-auditor'].reason, reason, label);
  return reason;
};

test('#1019 F1 the fake opus screens classify as listen-notify.py says (empty, dim, typing, stuck /clear, no box, dialog)', t => {
  const s = scenario(t);
  const fake = path.join(path.dirname(helper), 'fixtures/dispatch-audit/fake-herdr.cjs');
  const classify = text => {
    const code = 'import importlib.util,sys\nsp=importlib.util.spec_from_file_location("ln",sys.argv[1])\nm=importlib.util.module_from_spec(sp)\n'
      + 'sp.loader.exec_module(m)\nprint(m._claude_input_state(sys.stdin.read()))';
    const r = spawnSync('python3', ['-I', '-c', code, path.join(here, 'listen-notify.py')], { input: text, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const states = [];
  for (const opus of [{ hudNoContext: true }, { hudNoContext: true, dimSuggestion: true }, { hudNoContext: true, boxText: 'half a sentence' },
    { hudNoContext: true, clearStuck: true }, { hudNoContext: true, noBox: true }, { hudNoContext: true, dialog: true }]) {
    s.setOpus(opus);
    const env = { ...s.env, MADO_FIXTURE_OPUS: JSON.stringify(opus) };
    for (const step of [['pane', 'send-text', 'w1:p6', '/clear'], ['pane', 'send-keys', 'w1:p6', 'Enter']]) spawnSync(fake, step, { env });
    states.push(classify(spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'visible', '--format', 'ansi'], { env, encoding: 'utf8' }).stdout));
    if (opus.dimSuggestion) {
      const plain = spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'recent-unwrapped'], { env, encoding: 'utf8' }).stdout;
      assert.match(plain, /Try "fix typecheck errors"/);
      assert.doesNotMatch(plain, /\x1b\[/);
    }
  }
  assert.deepEqual(states, ['empty', 'empty', 'typing', 'typing', 'unknown', 'dialog']);
});

test('#1019 T-a a HUD without Context after /clear, empty box, idle: one prompt, acknowledged', t => {
  const run = opusOnly(t, { hudNoContext: true });
  assertOpusAcked(run);
  // #1019 fix1: the pre-/clear fingerprint read (visible, ANSI) comes before Escape; the keys keep their order.
  assert.deepEqual(run.opus.events.filter(e => !e.startsWith('pane read')).slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
  assert.ok(run.opus.events.indexOf('pane read --source visible --format ansi') >= 0
    && run.opus.events.indexOf('pane read --source visible --format ansi') < run.opus.events.indexOf('pane send-keys Escape'), run.opus.events.join('\n'));
  assert.ok(run.opus.lastPrompt.includes(run.s.head) && run.opus.lastPrompt.includes('Report-Task: i930-r1'), run.opus.lastPrompt);
});

test('#1019 T-b Context 12% after /clear is refused with the existing reason, even with an empty box and an idle agent', t => {
  const run = opusOnly(t, { afterClearPercent: 12, statusAfterClear: 'idle' });
  assert.equal(assertOpusRefused(run), contextReason(0.8));
  assert.equal(run.rec.auditors['gpt-auditor'].acked, true);
});

test('#1019 T-c Context 0% is acknowledged as before, whatever the box and the status', t => {
  assertOpusAcked(opusOnly(t, { noBox: true, statusAfterClear: 'working' }));
});

test('#1019 T-d/T-e/T-f/T-h/T-i no Context and not shown clear: refused with the box state and the status, no prompt', t => {
  for (const [opus, words] of [
    [{ hudNoContext: true, clearStuck: true }, ['typing', 'idle']],
    [{ hudNoContext: true, boxText: 'x y' }, ['typing', 'idle']],
    [{ hudNoContext: true, statusAfterClear: 'working' }, ['empty', 'working']],
    [{ hudNoContext: true, noBox: true }, ['unknown', 'idle']],
    [{ hudNoContext: true, statusAfterClear: 'blocked' }, ['empty', 'blocked']],
    [{ hudNoContext: true, statusAfterClear: 'unknown' }, ['empty', 'unknown']],
    [{ hudNoContext: true, statusAfterClear: null }, ['empty', 'no status']],
    [{ hudNoContext: true, dialog: true }, ['dialog', 'idle']],
  ]) {
    const label = JSON.stringify(opus);
    const reason = assertOpusRefused(opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '0.2' }), label);
    assert.ok(!reason.startsWith(CONTEXT_PREFIX), label);
    assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no Context in the HUD; /, label);
    for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
    assert.match(reason, /; no prompt sent$/, label);
  }
});

test('#1019 T-g a dim prompt suggestion in the box counts as empty', t => {
  assertOpusAcked(opusOnly(t, { hudNoContext: true, dimSuggestion: true }));
});

test('#1019 T1 decision table: HUD x box x status follows the oracle (seed 1019)', t => {
  let a = 1019;
  const rand = () => { a |= 0; a = a + 0x6D2B79F5 | 0; let x = Math.imul(a ^ a >>> 15, 1 | a); x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x; return ((x ^ x >>> 14) >>> 0) / 4294967296; };
  const BOX = { empty: {}, dim: { dimSuggestion: true }, text: { boxText: 'x y' }, noBox: { noBox: true } };
  const cells = [];
  for (const box of Object.keys(BOX)) for (const status of ['idle', 'done', 'working']) cells.push([12, box, status]);
  for (const box of Object.keys(BOX)) cells.push(['absent', box, 'working']);
  const pick = list => list[Math.floor(rand() * list.length)];
  for (let i = 0; i < 2; i++) cells.push([0, pick(Object.keys(BOX)), pick(['idle', 'done', 'working'])]);
  cells.push(['absent', pick(['empty', 'dim']), 'done'], ['absent', pick(Object.keys(BOX)), pick(['idle', 'done'])]);
  for (const [hud, box, status] of cells) {
    const label = `seed 1019 cell ${hud}/${box}/${status}`;
    const opus = { ...BOX[box], statusAfterClear: status, ...(hud === 'absent' ? { hudNoContext: true } : { afterClearPercent: hud }) };
    const ok = hud === 0 || (hud === 'absent' && ['empty', 'dim'].includes(box) && ['idle', 'done'].includes(status));
    // #1019 fix1: an accepted no-Context cell needs two polls (four herdr spawns) inside the bound; 0.2 s is too tight
    // under gate load, so accept cells get 3 s (acceptance returns early) and refusal cells keep the 0.2 s bound.
    const run = opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: ok ? '3' : '0.2' });
    if (ok) {
      // A working agent after /clear (Context 0%) is acknowledged at once by the prompt's working check.
      assertOpusAcked(run, label);
      continue;
    }
    const reason = assertOpusRefused(run, label);
    if (hud === 12) assert.equal(reason, contextReason(0.2), label);
    else { assert.ok(!reason.startsWith(CONTEXT_PREFIX), label); assert.ok(reason.includes(status), `${label}: ${reason}`); }
  }
});

test('#1019 T2 the /clear wait is bounded by min(MADO_DISPATCH_CLEAR_SECS, MADO_DISPATCH_START_SECS) on both paths', t => {
  const capped = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '300', MADO_DISPATCH_START_SECS: '0.8' });
  assertOpusRefused(capped, 'CLEAR 300, START 0.8');
  assert.ok(capped.ms < 3500, `CLEAR 300, START 0.8 took ${capped.ms} ms`);
  const short = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assertOpusRefused(short, 'CLEAR 0.05, START 4');
  assert.ok(short.ms < 3000, `CLEAR 0.05, START 4 took ${short.ms} ms`);
  const context = opusOnly(t, { afterClearPercent: 12 }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assert.equal(assertOpusRefused(context, 'Context 12%, CLEAR 0.05, START 4'), contextReason(0.05));
  assert.ok(context.ms < 3000, `Context 12%, CLEAR 0.05, START 4 took ${context.ms} ms`);
});

test('#1019 T3 an invalid MADO_DISPATCH_CLEAR_SECS exits 2 before any pane is touched', t => {
  for (const value of ['', '0', '-1', 'abc', '301', '1e3']) {
    const s = scenario(t);
    s.env.MADO_DISPATCH_CLEAR_SECS = value;
    const r = s.run();
    assert.equal(r.status, 2, `${JSON.stringify(value)}\n${r.stderr}`);
    assert.match(r.stderr, /^dispatch-audit: invalid MADO_DISPATCH_CLEAR_SECS$/m, JSON.stringify(value));
    untouched(s);
    assert.equal(fs.existsSync(path.join(s.records, 'i930-r1-dispatch.json')), false);
  }
});

test('#1019 T4 the retry gate is unchanged without Context: a swallowed prompt is not sent again', t => {
  const run = opusOnly(t, { hudNoContext: true, swallowFirst: true });
  assert.equal(run.r.status, 1, run.r.stderr);
  assert.equal(opusReason(run.r), 'prompt sent but the agent never reached working');
  assert.equal(run.opus.prompts, 1);
});

test('#1019 T7 a refused /clear gate leaves the round dispatchable with --only opus', t => {
  const run = opusOnly(t, { hudNoContext: true, statusAfterClear: 'working' }, { MADO_DISPATCH_CLEAR_SECS: '0.2' });
  assertOpusRefused(run);
  run.s.setOpus({ hudNoContext: true });
  run.s.env.MADO_DISPATCH_CLEAR_SECS = '3'; // #1019 fix1: the accepted rerun needs two polls; 0.2 s is too tight under load
  const again = run.s.run('--only', 'opus');
  assert.equal(again.status, 0, again.stderr + again.stdout);
  assert.equal(run.s.record().done, true);
  assert.equal(run.s.record().auditors['opus-auditor'].acked, true);
  assert.equal(run.s.opusS().prompts, 1);
});

// ---------------------------------------------------------------------------------------------------------------
// #1019 fix round 1 (i1019-audit1-agy1 F1 High, M4, M3, L1). With no Context in the HUD, an empty box and an idle agent
// are also what the pane shows BEFORE /clear (the audit's stale first read, or a dropped /clear), so they prove nothing.
// The gate now needs affirmative evidence: the screen changed from the one read before /clear, Claude's banner is on
// screen with no conversation row between it and the box, and two polls in a row agree. One hard deadline,
// min(CLEAR, START), bounds the whole wait: every herdr call and every sleep is clamped to what is left.
const B = bound => String(bound);
const noContextReason = bound => new RegExp(`^/clear was not confirmed on w1:p6 \\(no Context in the HUD; .*\\) within ${B(bound).replace('.', '\\.')}s `
  + `\\(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\\); no prompt sent$`);
const within = (run, bound, label = '') => assert.ok(run.ms < 1000 * bound + 2500, `${label}: took ${Math.round(run.ms)} ms for a ${bound}s bound`);
const refusedNoContext = (run, bound, label, ...words) => {
  const reason = assertOpusRefused(run, label);
  assert.match(reason, noContextReason(bound), label);
  for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
  within(run, bound, label);
  return reason;
};

test('#1019 fix1 N1 no Context before /clear and the /clear dropped: the unchanged conversation gets no prompt', t => {
  refusedNoContext(opusOnly(t, { preNoContext: true, clearIgnored: true }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, 'N1', 'empty', 'idle');
});

test('#1019 fix1 N2 a /clear that lands only after the deadline: still the old screen, no prompt', t => {
  refusedNoContext(opusOnly(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 1000 }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }),
    0.3, 'N2', 'empty', 'idle');
});

test('#1019 fix1 N3 a half-cleared redraw is not cleared: conversation rows under the banner, or no banner at all', t => {
  for (const halfCleared of ['tail', 'blank']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, `N3 ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1019 fix1 N11 a screen identical to the one before /clear proves nothing, even when it looks fresh', t => {
  refusedNoContext(opusOnly(t, { preNoContext: true, preFresh: true, hudNoContext: true }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }),
    0.3, 'N11', 'empty', 'idle');
});

test('#1019 fix1 N4 a /clear that lands after three stale reads: one prompt, sent only once the cleared screen showed', t => {
  const run = opusOnly(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 3 });
  assertOpusAcked(run, 'N4');
  assert.strictEqual(run.opus.promptOnStale, false, 'N4: the prompt went into the screen from before /clear');
});

test('#1019 fix1 N5 a slow herdr cannot stretch the wait past the bound, and its timeout is the /clear reason', t => {
  for (const [opus, label] of [[{ hudNoContext: true, slowRead: 3 }, 'no Context'], [{ afterClearPercent: 12, slowRead: 3 }, 'Context 12%']]) {
    const run = opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '0.3', MADO_DISPATCH_START_SECS: '0.8' });
    const reason = assertOpusRefused(run, `N5 ${label}`);
    assert.match(reason, /^\/clear (did not reach Context 0%|was not confirmed) on w1:p6\b.* within 0\.3s .*MADO_DISPATCH_CLEAR_SECS.*MADO_DISPATCH_START_SECS.*; no prompt sent$/, `N5 ${label}`);
    assert.doesNotMatch(reason, /herdr pane read (unavailable|failed)/, `N5 ${label}`);
    within(run, 0.3, `N5 ${label}`);
  }
});

test('#1019 fix1 N6 a long POLL sleep is cut to the time left', t => {
  refusedNoContext(opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_POLL_SECS: '5', MADO_DISPATCH_CLEAR_SECS: '0.3' }),
    0.3, 'N6', 'typing');
});

test('#1019 fix1 N7 both timeout reasons name the bound (formatted like 1, not 1.0) and the variables', t => {
  assert.equal(assertOpusRefused(opusOnly(t, { afterClearPercent: 12 }), 'N7a'), contextReason(0.8));
  assert.equal(assertOpusRefused(opusOnly(t, { afterClearPercent: 12 }, { MADO_DISPATCH_CLEAR_SECS: '1', MADO_DISPATCH_START_SECS: '4' }), 'N7b'),
    contextReason(1));
  assert.match(assertOpusRefused(opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '0.2' }), 'N7c'),
    noContextReason(0.2));
});

test('#1019 fix1 N8 freshness table: a prompt only after Context 0% or a proven clear inside the bound (seed 10191)', t => {
  let a = 10191;
  const rand = () => { a |= 0; a = a + 0x6D2B79F5 | 0; let x = Math.imul(a ^ a >>> 15, 1 | a); x = x + Math.imul(x ^ x >>> 7, 61 | x) ^ x; return ((x ^ x >>> 14) >>> 0) / 4294967296; };
  const PRE = { context37: {}, noContext: { preNoContext: true } };
  const POST = {
    cleanNoContext: { hudNoContext: true }, cleanContext0: {}, dropped: { clearIgnored: true },
    delay2: { hudNoContext: true, clearDelayReads: 2 }, delayFar: { hudNoContext: true, clearDelayReads: 1000 },
    tail: { hudNoContext: true, halfCleared: 'tail' }, blank: { hudNoContext: true, halfCleared: 'blank' },
  };
  const cells = [['noContext', 'dropped', 'idle'], ['noContext', 'cleanNoContext', 'done'], ['context37', 'delay2', 'idle'],
    ['context37', 'dropped', 'idle'], ['noContext', 'delayFar', 'done'], ['context37', 'cleanContext0', 'working'],
    ['noContext', 'cleanNoContext', 'working']];
  const pick = list => list[Math.floor(rand() * list.length)];
  for (let i = 0; i < 6; i++) cells.push([pick(Object.keys(PRE)), pick(Object.keys(POST)), pick(['idle', 'done', 'working'])]);
  for (const [pre, post, status] of cells) {
    const label = `seed 10191 cell ${pre}/${post}/${status}`;
    const run = opusOnly(t, { ...PRE[pre], ...POST[post], statusAfterClear: status }, { MADO_DISPATCH_CLEAR_SECS: '1.5', MADO_DISPATCH_START_SECS: '4' });
    const ok = post === 'cleanContext0' || (['cleanNoContext', 'delay2'].includes(post) && status !== 'working');
    if (ok) {
      assertOpusAcked(run, label);
      assert.strictEqual(run.opus.promptOnStale, false, label);
      continue;
    }
    const reason = assertOpusRefused(run, label);
    within(run, 1.5, label);
    if (pre === 'context37' && ['dropped', 'delayFar'].includes(post)) assert.equal(reason, contextReason(1.5), label);
    else { assert.match(reason, noContextReason(1.5), label); assert.ok(reason.includes(status), `${label}: ${reason}`); }
  }
});

test('#1019 fix1 N9 the box classifier calls every one of these screens empty: only the new evidence tells them apart', t => {
  const s = scenario(t);
  const fake = path.join(path.dirname(helper), 'fixtures/dispatch-audit/fake-herdr.cjs');
  const code = 'import importlib.util,sys\nsp=importlib.util.spec_from_file_location("ln",sys.argv[1])\nm=importlib.util.module_from_spec(sp)\n'
    + 'sp.loader.exec_module(m)\nprint(m._claude_input_state(sys.stdin.read()))';
  const read = env => spawnSync(fake, ['pane', 'read', 'w1:p6', '--source', 'visible', '--format', 'ansi'], { env, encoding: 'utf8' }).stdout;
  const screens = [];
  for (const opus of [{ preNoContext: true }, { hudNoContext: true }, { hudNoContext: true, halfCleared: 'tail' }, { hudNoContext: true, halfCleared: 'blank' }]) {
    s.setOpus(opus);
    const env = { ...s.env, MADO_FIXTURE_OPUS: JSON.stringify(opus) };
    if (!opus.preNoContext) for (const step of [['pane', 'send-text', 'w1:p6', '/clear'], ['pane', 'send-keys', 'w1:p6', 'Enter']]) spawnSync(fake, step, { env });
    screens.push(read(env));
  }
  const states = screens.map(text => {
    const r = spawnSync('python3', ['-I', '-c', code, path.join(here, 'listen-notify.py')], { input: text, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  });
  assert.deepEqual(states, ['empty', 'empty', 'empty', 'empty']);
  assert.match(screens[0], /❯ Audit round/);
  assert.match(screens[2], /Claude Code v/);
  assert.match(screens[2], /⏺/);
  assert.doesNotMatch(screens[3], /Claude Code v/);
  assert.notEqual(screens[0], screens[1]);
});

test('#1019 fix1 N12 one qualifying poll is not enough: a second one must agree before the deadline', t => {
  const run = opusOnly(t, { hudNoContext: true, slowRead: 0.3 }, { MADO_DISPATCH_CLEAR_SECS: '1.2', MADO_DISPATCH_START_SECS: '4' });
  assertOpusRefused(run, 'N12');
  within(run, 1.2, 'N12');
});

// Adversary gaps (i1019 fix1 matrix attack): the two polls must agree and be consecutive; the banner must be at the top;
// every conversation marker counts; a notice row above the box is not conversation.
test('#1019 fix1 G1 two qualifying polls that differ, or that a non-qualifying poll separates, are not two agreeing polls', t => {
  for (const flicker of ['ab', 'typing']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, flicker }, { MADO_DISPATCH_CLEAR_SECS: '0.6' }), 0.6, `G1 ${flicker}`, 'idle');
  }
});

test('#1019 fix1 G2/G3 a banner-like row lower down, or a user row without a reply, is still a conversation', t => {
  for (const halfCleared of ['scrolled', 'user']) {
    refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, `G ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1019 fix1 G4 a notice row above the box (live `✘ Auto-update failed`) is not conversation: acknowledged', t => {
  const run = opusOnly(t, { hudNoContext: true, notice: true });
  assertOpusAcked(run, 'G4');
  assert.strictEqual(run.opus.promptOnStale, false, 'G4');
});

// Final review (tdd-reviewer M1, L1): a banner is Claude's logo row naming `Claude Code v<n>` on top, and only blank rows
// or right-aligned notices may follow it above the box; a reason never claims a HUD it did not read.
test('#1019 fix1 R1 prose naming Claude Code on the top rows is not the banner: a stale conversation gets no prompt', t => {
  refusedNoContext(opusOnly(t, { hudNoContext: true, halfCleared: 'prose' }, { MADO_DISPATCH_CLEAR_SECS: '0.3' }), 0.3, 'R1', 'empty', 'idle');
});

test('#1019 fix1 R2 the live fresh-session capture without its Context line counts as cleared', t => {
  const run = opusOnly(t, { hudNoContext: true, afterFixture: 'idle-fresh.ansi' });
  assertOpusAcked(run, 'R2');
  assert.strictEqual(run.opus.promptOnStale, false, 'R2');
});

test('#1019 fix1 R3 when no screen read finished, the reason says so instead of naming a HUD', t => {
  const run = opusOnly(t, { afterClearPercent: 12, slowRead: 3 }, { MADO_DISPATCH_CLEAR_SECS: '0.3', MADO_DISPATCH_START_SECS: '0.8' });
  const reason = assertOpusRefused(run, 'R3');
  assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no screen read finished\) within 0\.3s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  within(run, 0.3, 'R3');
});

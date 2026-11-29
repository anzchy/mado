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
  assert.deepEqual(opus.events.slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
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

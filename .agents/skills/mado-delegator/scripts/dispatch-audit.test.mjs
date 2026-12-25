// #1170: dispatch-audit.sh to both auditors (#930) and the /clear Context gate (#1019 T). Part of the dispatch-audit
// family; the shared fixtures are in dispatch-audit.helpers.mjs. fixtures/dispatch-audit/deadline-reliability.test.mjs
// runs this file's #1019 T2 nested, so T2 stays here.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import './fixtures/dispatch-audit/deadline-reliability.test.mjs';
import {
  here, helper, env0, git, assertObjectAbsent, listFakeDir, listFake, scenario, untouched, BOUND_NOTE,
  contextReason, CONTEXT_PREFIX, opusOnly, opusReason, assertOpusAcked, assertOpusRefused
} from './dispatch-audit.helpers.mjs';

// #1230: a refusal reason from the /clear wait is what the helper saw, so a screen read (and, without Context in the
// HUD, the agent status) must finish inside the bound. A refusal waits its whole bound, so the case first runs with its
// short one. A slow runner can finish no read in that time, and the helper then rightly says so ("no screen read
// finished", or "agent no status"); `refusedAfterRead` returns the run and the bound the reason must name.
// When it does, the case runs once more with READ_RETRY seconds, a bound a read fits in, and that run is the one
// asserted. A fast runner keeps the short bound and its run time; only a read that did not finish costs the retry.
// T2 tests the deadline itself and keeps its bounds.
const READ_RETRY = 1.5;
// #1230 fix1: an accepted no-Context /clear needs two polls (two screen reads, two agent lists), and acceptance returns
// at once, so accept cases get 3 s. The wait is min(MADO_DISPATCH_CLEAR_SECS, MADO_DISPATCH_START_SECS) and the
// fixture's START is 0.8 s, so a 3 s bound has to set both.
const ACCEPT_BOUND = {
  MADO_DISPATCH_CLEAR_SECS: '3',
  MADO_DISPATCH_START_SECS: '3',
};
// `start` runs the case with extra environment (default: opus-auditor only, opusOnly).
const refusedAfterRead = (t, opus, { env, bound, label, status = null, start = extra => opusOnly(t, opus, { ...env, ...extra }) }) => {
  const run = start({});
  const first = opusReason(run.r);
  if (first !== undefined && (first.includes('(no screen read finished)') || (status !== null && first.includes(', agent no status, ')))) {
    t.diagnostic(`${label}: no read finished within ${bound}s; ran again with ${READ_RETRY}s`);
    const again = start({ MADO_DISPATCH_CLEAR_SECS: String(READ_RETRY), MADO_DISPATCH_START_SECS: String(READ_RETRY) });
    return { run: again, bound: READ_RETRY, reason: assertOpusRefused(again, label) };
  }
  return { run, bound, reason: assertOpusRefused(run, label) };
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

test('dispatch fixture launches at most two Git setup commands per scenario', t => {
  const s = scenario(t);
  assert.ok(s.setupGitLaunches <= 2, `fixture setup launched git ${s.setupGitLaunches} times`);
});

test('dispatch fixture accepts a special nested worktree parent', t => {
  const parent = 'nested parent/with "quotes" > sign';
  const s = scenario(t, { wtParent: parent });
  assert.equal(path.dirname(s.wt), path.join(s.dir, parent));
  assert.equal(git(s.wt, 'rev-parse', 'HEAD'), s.head);
});

test('dispatch fixture copies preserve detached base, linked head and isolation after mutation', t => {
  const a = scenario(t);
  const aBase = git(a.home, 'rev-parse', 'main');
  assert.equal(git(a.home, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(a.home, 'rev-parse', 'HEAD'), aBase);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD'), a.head);
  git(a.home, 'config', 'audit.fixture', 'only-a');
  fs.writeFileSync(path.join(a.wt, 'only-a.txt'), 'staged only in a\n');
  git(a.wt, 'add', 'only-a.txt');
  assert.match(git(a.wt, 'ls-files', '--stage'), /only-a\.txt/);
  git(a.wt, 'commit', '-q', '-m', 'only a moves');
  const aOnlyCommit = git(a.wt, 'rev-parse', 'HEAD');
  assert.equal(git(a.wt, 'cat-file', '-t', `${aOnlyCommit}^{commit}`), 'commit');
  const b = scenario(t);
  const common = s => fs.realpathSync(path.resolve(s.wt, git(s.wt, 'rev-parse', '--git-common-dir')));
  assert.notEqual(common(a), common(b));
  assertObjectAbsent(b.wt, aOnlyCommit);
  assert.equal(git(b.home, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(b.home, 'rev-parse', 'HEAD'), git(b.home, 'rev-parse', 'main'));
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), b.head);
  assert.equal(git(b.wt, 'ls-files', '--stage'), '');
  assert.doesNotMatch(git(b.home, 'config', '--local', '--list'), /audit\.fixture=/);
  assert.equal(git(b.home, 'rev-parse', 'main'), aBase);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), a.head);
  assert.ok(fs.readFileSync(path.join(a.wt, '.git'), 'utf8').includes(a.home));
  assert.ok(fs.readFileSync(path.join(b.wt, '.git'), 'utf8').includes(b.home));
});

// #1133 AC-3 counter-example: the shared fake must not carry one test's change into another. A test that writes a new
// script over its bin/herdr link, adds a file beside the fake or removes it is refused, and the fake stays as it was.
test('dispatch fixture: the shared read-only herdr fake cannot be changed through a test link or beside it', t => {
  const bytes = fs.readFileSync(listFake);
  const bin = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1133-link-')));
  t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
  const link = path.join(bin, 'herdr');
  fs.symlinkSync(listFake, link);
  assert.throws(() => fs.writeFileSync(link, '#!/bin/bash\necho changed\n'), { code: 'EACCES' });
  assert.throws(() => fs.writeFileSync(path.join(listFakeDir, 'agents.json'), '{}'), { code: 'EACCES' });
  assert.throws(() => fs.unlinkSync(listFake), { code: 'EACCES' });
  assert.throws(() => fs.renameSync(listFake, path.join(listFakeDir, 'moved')), { code: 'EACCES' });
  assert.deepEqual(fs.readdirSync(listFakeDir), ['herdr']);
  assert.deepEqual(fs.readFileSync(listFake), bytes);
  const input = path.join(bin, 'agents.json');
  fs.writeFileSync(input, '{"result":{"agents":[]}}\n');
  const r = spawnSync(link, ['agent', 'list'], { env: { ...env0, MADO_FIXTURE_AGENT_LIST_FILE: input }, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, '{"result":{"agents":[]}}\n');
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

  // #1230: the Context 0% reason needs a finished read; see refusedAfterRead.
  const ignored = refusedAfterRead(t, null, { bound: 0.8, label: 'clearIgnored', start: extra => {
    const c = scenario(t, { opus: { clearIgnored: true } });
    Object.assign(c.env, extra);
    return { r: c.run(), opus: c.opusS(), rec: c.record() };
  } });
  assert.equal(ignored.reason, contextReason(ignored.bound));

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

test('#1230 a refusal reason waits on a finished screen read: a read slower than the short bound gets a bound it fits in', t => {
  // slowRead blocks every post-/clear read (and agent list) 0.35 s: no read fits the 0.2 s bound the refusal cells use.
  const context = refusedAfterRead(t, { boxText: 'x y', statusAfterClear: 'done', afterClearPercent: 12, slowRead: 0.35 },
    { env: { MADO_DISPATCH_CLEAR_SECS: '0.2' }, bound: 0.2, label: 'slow read, Context 12%' });
  assert.equal(context.reason, contextReason(READ_RETRY));
  const box = refusedAfterRead(t, { hudNoContext: true, statusAfterClear: 'working', slowRead: 0.35 },
    { env: { MADO_DISPATCH_CLEAR_SECS: '0.2' }, bound: 0.2, label: 'slow read, no Context', status: 'working' });
  assert.match(box.reason, /^\/clear was not confirmed on w1:p6 \(no Context in the HUD; input box empty, agent working, screen cleared\) within 1\.5s /);
});

test('#1230 fix1 a slow two-poll no-Context acceptance fits ACCEPT_BOUND; CLEAR 3 alone leaves the 0.8 s START cap', t => {
  // slowRead blocks every post-/clear read and agent list 0.25 s: two polls take at least 1 s, beyond 0.8 s.
  const opus = { hudNoContext: true, slowRead: 0.25 };
  const capped = assertOpusRefused(opusOnly(t, opus, { MADO_DISPATCH_CLEAR_SECS: '3' }), 'slow accept, CLEAR 3 only');
  assert.match(capped, / within 0\.8s \(min of MADO_DISPATCH_CLEAR_SECS/);
  assertOpusAcked(opusOnly(t, opus, ACCEPT_BOUND), 'slow accept, ACCEPT_BOUND');
});

test('#1019 T-a a HUD without Context after /clear, empty box, idle: one prompt, acknowledged', t => {
  // #1230: acceptance needs two polls and returns at once, so it gets the 3 s accept bound T1's accept cells use.
  const run = opusOnly(t, { hudNoContext: true }, { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' });
  assertOpusAcked(run);
  // #1019 fix1: the pre-/clear fingerprint read (visible, ANSI) comes before Escape; the keys keep their order.
  assert.deepEqual(run.opus.events.filter(e => !e.startsWith('pane read')).slice(0, 3), ['pane send-keys Escape', 'pane send-text /clear', 'pane send-keys Enter']);
  assert.ok(run.opus.events.indexOf('pane read --source visible --format ansi') >= 0
    && run.opus.events.indexOf('pane read --source visible --format ansi') < run.opus.events.indexOf('pane send-keys Escape'), run.opus.events.join('\n'));
  assert.ok(run.opus.lastPrompt.includes(run.s.head) && run.opus.lastPrompt.includes('Report-Task: i930-r1'), run.opus.lastPrompt);
});

test('#1019 T-b Context 12% after /clear is refused with the existing reason, even with an empty box and an idle agent', t => {
  const { run, reason, bound } = refusedAfterRead(t, { afterClearPercent: 12, statusAfterClear: 'idle' }, { env: {}, bound: 0.8, label: 'T-b' });
  assert.equal(reason, contextReason(bound));
  assert.ok(run.opus.events.filter(event => event === 'pane read --source visible --format ansi').length >= 2,
    'the pre-clear and nonzero post-clear screen reads both completed');
  assert.equal(run.rec.auditors['gpt-auditor'].acked, true);
});

test('#1019 T-c Context 0% is acknowledged as before, whatever the box and the status', t => {
  assertOpusAcked(opusOnly(t, { noBox: true, statusAfterClear: 'working' }, { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' }));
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
    const { reason } = refusedAfterRead(t, opus, { env: { MADO_DISPATCH_CLEAR_SECS: '0.2' }, bound: 0.2, label,
      status: 'statusAfterClear' in opus ? opus.statusAfterClear : 'idle' });
    assert.ok(!reason.startsWith(CONTEXT_PREFIX), label);
    assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no Context in the HUD; /, label);
    for (const word of words) assert.ok(reason.includes(word), `${label}: ${reason} lacks ${word}`);
    assert.match(reason, /; no prompt sent$/, label);
  }
});

test('#1019 T-g a dim prompt suggestion in the box counts as empty', t => {
  assertOpusAcked(opusOnly(t, { hudNoContext: true, dimSuggestion: true }, { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' }));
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
    // under gate load, so accept cells get ACCEPT_BOUND (acceptance returns early) and refusal cells start at 0.2 s.
    if (ok) {
      // A working agent after /clear (Context 0%) is acknowledged at once by the prompt's working check.
      assertOpusAcked(opusOnly(t, opus, ACCEPT_BOUND), label);
      continue;
    }
    // #1230: a refusal reason needs a finished read; see refusedAfterRead.
    const { reason, bound } = refusedAfterRead(t, opus, { env: { MADO_DISPATCH_CLEAR_SECS: '0.2' }, bound: 0.2, label, status });
    if (hud === 12) assert.equal(reason, contextReason(bound), label);
    else { assert.ok(!reason.startsWith(CONTEXT_PREFIX), label); assert.ok(reason.includes(status), `${label}: ${reason}`); }
  }
});

test('#1019 T2 the /clear wait is bounded by min(MADO_DISPATCH_CLEAR_SECS, MADO_DISPATCH_START_SECS) on both paths', t => {
  const capped = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '300', MADO_DISPATCH_START_SECS: '0.8' });
  assert.match(assertOpusRefused(capped, 'CLEAR 300, START 0.8'), / within 0\.8s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  assert.ok(capped.ms < 3500, `CLEAR 300, START 0.8 took ${capped.ms} ms`);
  const short = opusOnly(t, { hudNoContext: true, boxText: 'x' }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assert.match(assertOpusRefused(short, 'CLEAR 0.05, START 4'), / within 0\.05s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  assert.ok(short.ms < 3000, `CLEAR 0.05, START 4 took ${short.ms} ms`);
  // A deliberately blocked post-clear read cannot claim it observed Context 12% before this deadline.
  const noRead = opusOnly(t, { afterClearPercent: 12, slowRead: 3 }, { MADO_DISPATCH_CLEAR_SECS: '0.05', MADO_DISPATCH_START_SECS: '4' });
  assert.equal(assertOpusRefused(noRead, 'blocked read, CLEAR 0.05, START 4'),
    `/clear was not confirmed on w1:p6 (no screen read finished) within 0.05s ${BOUND_NOTE}; no prompt sent`);
  assert.ok(noRead.ms < 3000, `blocked read, CLEAR 0.05, START 4 took ${noRead.ms} ms`);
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
  // #1230: the reason needs the two-poll acceptance first, which returns at once; 3 s like T1's accept cells.
  const run = opusOnly(t, { hudNoContext: true, swallowFirst: true }, { MADO_DISPATCH_CLEAR_SECS: '3', MADO_DISPATCH_START_SECS: '3' });
  assert.equal(run.r.status, 1, run.r.stderr);
  assert.equal(opusReason(run.r), 'prompt sent but the agent never reached working');
  assert.equal(run.opus.prompts, 1);
});

test('#1019 T7 a refused /clear gate leaves the round dispatchable with --only opus', t => {
  const run = opusOnly(t, { hudNoContext: true, statusAfterClear: 'working' }, { MADO_DISPATCH_CLEAR_SECS: '0.2' });
  assertOpusRefused(run);
  run.s.setOpus({ hudNoContext: true });
  Object.assign(run.s.env, ACCEPT_BOUND); // #1019 fix1: the accepted rerun needs two polls; 0.2 s is too tight under load
  const again = run.s.run('--only', 'opus');
  assert.equal(again.status, 0, again.stderr + again.stdout);
  assert.equal(run.s.record().done, true);
  assert.equal(run.s.record().auditors['opus-auditor'].acked, true);
  assert.equal(run.s.opusS().prompts, 1);
});

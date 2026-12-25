// #1170: dispatch-audit.sh /clear freshness without a Context line (#1019 fix1 N/G/R, #1029). Part of the dispatch-audit
// family, split from dispatch-audit.test.mjs; the shared fixtures are in dispatch-audit.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  here, helper, scenario, contextReason, opusOnly, assertOpusAcked, assertOpusRefused, noContextReason, within,
  refusedNoContext, READ_RETRY, ACCEPT_BOUND, refusedAfterRead, refusedNoContextAfterRead
} from './dispatch-audit.helpers.mjs';

// #1232: a refusal reason that names the box or the agent status needs a finished screen read and agent list. The
// cells below first run with their short bound; refusedAfterRead and refusedNoContextAfterRead (helpers) run a case once
// more with READ_RETRY only when no read or no status finished, and assert that run. Accept cases use ACCEPT_BOUND
// (the wait is min(CLEAR, START), so both are set). N5, N6, N12 and R3 test the deadline or the no-read reason
// itself and keep their bounds.
const noContext = (t, opus, bound, label, ...words) =>
  refusedNoContextAfterRead(t, opus, { env: { MADO_DISPATCH_CLEAR_SECS: String(bound) }, bound, label, words });

test('#1019 fix1 N1 no Context before /clear and the /clear dropped: the unchanged conversation gets no prompt', t => {
  noContext(t, { preNoContext: true, clearIgnored: true }, 0.3, 'N1', 'empty', 'idle');
});

test('#1019 fix1 N2 a /clear that lands only after the deadline: still the old screen, no prompt', t => {
  noContext(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 1000 }, 0.3, 'N2', 'empty', 'idle');
});

test('#1019 fix1 N3 a half-cleared redraw is not cleared: conversation rows under the banner, or no banner at all', t => {
  for (const halfCleared of ['tail', 'blank']) {
    noContext(t, { hudNoContext: true, halfCleared }, 0.3, `N3 ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1029 notice and block glyph tails refuse without a prompt', t => {
  for (const opus of [{ hudNoContext: true, halfCleared: 'indented' }, { hudNoContext: true, halfCleared: 'blocks' },
    { hudNoContext: true, noticeTail: true }]) {
    const { run, reason, bound } = refusedAfterRead(t, opus, { env: { MADO_DISPATCH_CLEAR_SECS: '0.3' }, bound: 0.3,
      label: JSON.stringify(opus), status: 'any' });
    assert.match(reason, noContextReason(bound), JSON.stringify(opus));
    assert.equal(run.opus.prompts, 0);
    assert.equal(run.s.record().auditors['opus-auditor'].acked, false);
  }
});

test('#1029 a banner with appended conversation text is not a banner', t => {
  const { reason, bound } = refusedAfterRead(t, { hudNoContext: true, halfCleared: 'bannerSuffix' },
    { env: { MADO_DISPATCH_CLEAR_SECS: '0.3' }, bound: 0.3, label: 'bannerSuffix', status: 'any' });
  assert.match(reason, noContextReason(bound), 'bannerSuffix');
});

test('#1029 already fresh short pane has a safe path', t => {
  const run = opusOnly(t, { preNoContext: true, preFresh: true, hudNoContext: true, halfCleared: 'short' }, ACCEPT_BOUND);
  assertOpusAcked(run);
});

test('#1029 N11 a screen already proven fresh before /clear can remain identical', t => {
  assertOpusAcked(opusOnly(t, { preNoContext: true, preFresh: true, hudNoContext: true }, ACCEPT_BOUND));
});

test('#1019 fix1 N4 a /clear that lands after three stale reads: one prompt, sent only once the cleared screen showed', t => {
  // #1232: five polls (three stale, two agreeing) need about twice ACCEPT_BOUND's time on a slow runner; acceptance
  // returns at once, so the larger bound costs nothing when the case passes.
  const run = opusOnly(t, { preNoContext: true, hudNoContext: true, clearDelayReads: 3 },
    { MADO_DISPATCH_CLEAR_SECS: '6', MADO_DISPATCH_START_SECS: '6' });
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
  // #1232: each reason needs a finished read; a retry names READ_RETRY (1.5, still not 1.50).
  const a = refusedAfterRead(t, { afterClearPercent: 12 }, { env: {}, bound: 0.8, label: 'N7a' });
  assert.equal(a.reason, contextReason(a.bound));
  const b = refusedAfterRead(t, { afterClearPercent: 12 }, { env: { MADO_DISPATCH_CLEAR_SECS: '1', MADO_DISPATCH_START_SECS: '4' }, bound: 1, label: 'N7b' });
  assert.equal(b.reason, contextReason(b.bound));
  const c = refusedAfterRead(t, { hudNoContext: true, boxText: 'x' }, { env: { MADO_DISPATCH_CLEAR_SECS: '0.2' }, bound: 0.2, label: 'N7c', status: 'any' });
  assert.match(c.reason, noContextReason(c.bound));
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
    noContext(t, { hudNoContext: true, flicker }, 0.6, `G1 ${flicker}`, 'idle');
  }
});

test('#1019 fix1 G2/G3 a banner-like row lower down, or a user row without a reply, is still a conversation', t => {
  for (const halfCleared of ['scrolled', 'user']) {
    noContext(t, { hudNoContext: true, halfCleared }, 0.3, `G ${halfCleared}`, 'empty', 'idle');
  }
});

test('#1019 fix1 G4 a notice row above the box (live `✘ Auto-update failed`) is not conversation: acknowledged', t => {
  const run = opusOnly(t, { hudNoContext: true, notice: true }, ACCEPT_BOUND);
  assertOpusAcked(run, 'G4');
  assert.strictEqual(run.opus.promptOnStale, false, 'G4');
});

// Final review (tdd-reviewer M1, L1): a banner is Claude's logo row naming `Claude Code v<n>` on top, and only blank rows
// or right-aligned notices may follow it above the box; a reason never claims a HUD it did not read.
test('#1019 fix1 R1 prose naming Claude Code on the top rows is not the banner: a stale conversation gets no prompt', t => {
  noContext(t, { hudNoContext: true, halfCleared: 'prose' }, 0.3, 'R1', 'empty', 'idle');
});

test('#1019 fix1 R2 the live fresh-session capture without its Context line counts as cleared', t => {
  const run = opusOnly(t, { hudNoContext: true, afterFixture: 'idle-fresh.ansi' }, ACCEPT_BOUND);
  assertOpusAcked(run, 'R2');
  assert.strictEqual(run.opus.promptOnStale, false, 'R2');
});

test('#1019 fix1 R3 when no screen read finished, the reason says so instead of naming a HUD', t => {
  const run = opusOnly(t, { afterClearPercent: 12, slowRead: 3 }, { MADO_DISPATCH_CLEAR_SECS: '0.3', MADO_DISPATCH_START_SECS: '0.8' });
  const reason = assertOpusRefused(run, 'R3');
  assert.match(reason, /^\/clear was not confirmed on w1:p6 \(no screen read finished\) within 0\.3s \(min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS\); no prompt sent$/);
  within(run, 0.3, 'R3');
});

test('#1232 a no-Context refusal reason waits on a finished screen read: a read slower than the bound runs the cell again', t => {
  // slowRead 0.35 blocks every post-/clear read and agent list longer than the 0.3 s bound, as on a slow runner.
  for (const [opus, label] of [[{ hudNoContext: true, halfCleared: 'tail', slowRead: 0.35 }, 'slow N3 tail'],
    [{ hudNoContext: true, halfCleared: 'prose', slowRead: 0.35 }, 'slow R1']]) {
    const { bound } = noContext(t, opus, 0.3, label, 'empty', 'idle');
    assert.equal(bound, READ_RETRY, label);
  }
});

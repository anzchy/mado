// #1170: dispatch-audit.sh prompt-and-confirm fallback (#1046) and the /clear deadline kill (#1149 fix2). Part of the
// dispatch-audit family, split from dispatch-audit.test.mjs; the shared fixtures are in dispatch-audit.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  scenario, opusOnly, assertOpusRefused, editFake, gptKeys, settle1149, alive1149
} from './dispatch-audit.helpers.mjs';

test('#1193 an already fresh gpt pane is acknowledged without a second /new and records reuse', t => {
  const s = scenario(t, { gpt: { emptyPane: 'real-wrapped-idle' } });
  editFake(s, 'gpt', st => { st.phase = 'empty'; });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const gpt = s.record().auditors['gpt-auditor'];
  assert.equal(gpt.acked, true);
  assert.equal(gpt.fallback, 'reused already fresh idle Codex session; no /new sent');
  assert.equal(s.gptS().events.filter(e => e === 'send-new').length, 0);
  assert.equal(s.gptS().prompts, 1);
});

test('#1046 D1 a wrapped-footer fresh session after /new: gpt-auditor acknowledged, no fallback needed', t => {
  const s = scenario(t, { gpt: { dialog: true, emptyPane: 'real-wrapped-idle' } });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const gpt = s.record().auditors['gpt-auditor'];
  assert.equal(gpt.acked, true);
  assert.equal(gpt.fallback, undefined);
  assert.equal(s.gptS().prompts, 1);
  assert.equal(s.gptS().events.filter(e => e === 'ctrl-c-empty-composer').length, 0);
});

test('#1193 D2 an already fresh empty pane is reused directly and the record names it', t => {
  const s = scenario(t, { gpt: { newIgnored: true, emptyPane: 'real-wrapped-idle' } });
  editFake(s, 'gpt', st => { st.phase = 'empty'; });
  const r = s.run();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged$`, 'm'));
  const gpt = s.record().auditors['gpt-auditor'];
  assert.equal(gpt.acked, true);
  assert.equal(gpt.reason, undefined);
  assert.equal(gpt.fallback, 'reused already fresh idle Codex session; no /new sent');
  // i1046-fix1 (audit M2 gpt = M1 opus): no refusal or record text names None.
  assert.doesNotMatch(JSON.stringify(s.record()) + r.stderr + r.stdout, /None/);
  assert.equal(s.gptS().prompts, 1);
  assert.equal(s.gptS().events.filter(e => e === 'send-new').length, 0, 'an already fresh pane receives no /new');
  assert.deepEqual(gptKeys(s), [], 'no key at all, no ctrl+c');
  assert.ok(s.gptS().lastPrompt.includes(s.head) && s.gptS().lastPrompt.includes('Report-Task: i930-r1'), s.gptS().lastPrompt);
});

for (const [label, gpt, initial, reason] of [
  ['an old session (Context 38%)', { newIgnored: true }, { phase: 'old' }, /never appeared/],
  ['a draft in a fresh wrapped session', { newIgnored: true, freshComposer: true }, { phase: 'composer', composer: 'my draft' }, /holds unsent text 'my draft'/],
  ['/new residue that cannot be cleared', { newIgnored: true, freshComposer: true, residueStuck: true }, { phase: 'composer', composer: '/newnew' }, /still holds '\/newnew'/],
  ['a working session over a wrapped footer', { newIgnored: true, emptyPane: 'real-wrapped-live' }, { phase: 'empty' }, /never appeared/],
  ['a wrapped footer followed by a › row', { newIgnored: true, emptyPane: 'real-wrapped-idle', footerTail: '› Audit #1046' }, { phase: 'empty' }, /never appeared/],
  ['a live directory dialog', { dialog: true, stuckDialog: true, dialogAbove: 'real-wrapped-idle' }, { phase: 'old' }, /directory dialog still open/],
]) {
  test(`#1046 D3 no fallback over ${label}: today's NOT DONE message, no prompt`, t => {
    const s = scenario(t, { gpt });
    editFake(s, 'gpt', st => Object.assign(st, initial));
    const r = s.run();
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.match(r.stderr, /^NOT DONE i930-r1: gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: [^\n]*\)$/m);
    assert.match(r.stderr, reason);
    assert.doesNotMatch(r.stderr, /fallback/);
    assert.doesNotMatch(r.stderr + JSON.stringify(s.record()), /None/);
    const gpt1 = s.record().auditors['gpt-auditor'];
    assert.equal(gpt1.acked, false);
    assert.equal(gpt1.fallback, undefined);
    assert.equal(s.gptS().prompts, 0);
    assert.equal(s.gptS().events.filter(e => e === 'ctrl-c-empty-composer').length, 0);
  });
}

test('#1046 D4 a run that already sent its prompt is never re-prompted by the fallback', t => {
  const s = scenario(t, { gpt: { dialog: true, neverStarts: true, emptyPane: 'real-wrapped-idle' } });
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: agent never reached working after two prompt attempts; 2 prompts already sent\)/);
  assert.equal(s.gptS().prompts, 2, 'only the two attempts of the start path');
  assert.equal(s.record().auditors['gpt-auditor'].fallback, undefined);
});

test('#1193 D5 a prompt failure on a reused fresh pane stays NOT DONE without another prompt', t => {
  const s = scenario(t, { gpt: { newIgnored: true, emptyPane: 'real-wrapped-idle', neverStarts: true } });
  editFake(s, 'gpt', st => { st.phase = 'empty'; });
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /gpt-auditor not acknowledged \(start-fresh-codex\.sh: FAIL start-fresh-codex: agent never reached working after two prompt attempts; 2 prompts already sent\)/);
  assert.equal(s.gptS().prompts, 2);
  assert.equal(s.record().auditors['gpt-auditor'].acked, false);
  assert.doesNotMatch(r.stderr + JSON.stringify(s.record()), /None/);
});

// i1046-fix1 (audit M1 gpt): only a handled refusal that reports prompts-sent=0 may fall back. start-fresh-codex.sh
// dies after its prompt was sent and swallowed (the pane is still an idle, empty fresh composer, so check-fresh would
// pass): NOT DONE with today's reason, no check-fresh, no prompt-and-confirm, no second prompt.
for (const [label, abortAfterPrompt, reason] of [
  ['killed by a signal', 'signal', /gpt-auditor not acknowledged \(start-fresh-codex\.sh: exit -15\)$/m],
  ['ended in an uncaught exception', 'exception', /gpt-auditor not acknowledged \(start-fresh-codex\.sh: AttributeError: [^\n]*\)$/m],
]) {
  test(`#1046 fix1 D6 start-fresh-codex ${label} after a prompt: NOT DONE, no fallback, no second prompt`, t => {
    const s = scenario(t, { gpt: { emptyPane: 'real-wrapped-idle', abortAfterPrompt } });
    const r = s.run();
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.match(r.stderr, reason);
    assert.doesNotMatch(r.stderr, /fallback/);
    // No check-fresh or prompt-and-confirm ran: neither read the pane after the prompt (the opus-auditor dispatch also
    // lists agents through the shared fake, so agent-list events prove nothing here).
    assert.deepEqual(s.gptS().events.filter(e => e === 'read-after-abort'), [], `${s.gptS().events}`);
    assert.equal(s.gptS().prompts, 1, 'only the start path prompt');
    const gpt = s.record().auditors['gpt-auditor'];
    assert.equal(gpt.acked, false);
    assert.equal(gpt.fallback, undefined);
  });
}

test('#1149 fix2 a herdr call killed at the /clear deadline leaves no fake running to write after the helper returns', t => {
  const hold = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1149-hold-'));
  t.after(() => fs.rmSync(hold, { recursive: true, force: true }));
  let pid;
  try {
    const run = opusOnly(t, { hudNoContext: true, halfCleared: 'user', holdListAfterClear: true },
      { MADO_DISPATCH_CLEAR_SECS: '2', MADO_DISPATCH_START_SECS: '2', MADO_FIXTURE_HOLD_DIR: hold });
    assertOpusRefused(run, '1149');
    assert.ok(fs.existsSync(path.join(hold, 'held')), 'the post-/clear agent list call never reached the hold');
    pid = Number(fs.readFileSync(path.join(hold, 'held'), 'utf8'));
    assert.ok(pid > 1, `held pid ${pid}`);
    assert.equal(alive1149(pid), false, `fake pid ${pid}, parked inside the killed agent list call, outlived the helper`);
  } finally {
    fs.writeFileSync(path.join(hold, 'release'), '');
    if (pid > 1) settle1149(() => !alive1149(pid), `fake pid ${pid} exiting (cleanup)`);
  }
});

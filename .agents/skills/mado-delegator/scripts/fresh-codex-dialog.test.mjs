import test from 'node:test';
import assert from 'node:assert/strict';
import { fresh, oneLine } from './fixtures/fresh-codex/harness.mjs';

// #1031 item 1: the Codex /new "Where should the new conversation run?" dialog is answered with option 1 and the
// helper confirms it closed to an empty fresh prompt; a dropped Enter is retried (Enter only, bounded), and every
// refusal names why. Fake herdr: fixtures/fresh-codex/fake-herdr.cjs.

test('#1031 dialog shown then closed: option 1, one Enter, one prompt, agent working', t => {
  const f = fresh(t, { dialog: true });
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const { events, prompts, status } = f.state();
  assert.equal(prompts, 1);
  assert.equal(status, 'working');
  assert.equal(f.count('key-1'), 1);
  assert.equal(f.state().dialogEnters, 1, 'the dialog got exactly one Enter');
  assert.equal(f.count('key-enter'), 2, 'one Enter for /new, one for the dialog, none after it closed');
  assert.ok(events.indexOf('key-1') < events.indexOf('agent-prompt'));
});

test('#1031 Enter dropped once by the dialog is retried with Enter only and the run succeeds', t => {
  const f = fresh(t, { dialog: true, dropDialogEnters: 1 });
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.state().dialogEnters, 2, 'one dropped Enter, one retry');
  assert.equal(f.count('key-1'), 1, 'option 1 is never typed again (a closed dialog would put 1 in the composer)');
  assert.equal(f.count('key-enter'), 3, 'one Enter for /new, two for the dialog, none after it closed');
  assert.equal(f.state().prompts, 1);
  assert.equal(f.state().status, 'working');
});

test('#1031 Enter dropped once in prompt-and-confirm\'s late dialog is retried too', t => {
  const f = fresh(t, { dialog: false, lateDialog: true, dropDialogEnters: 1 });
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.state().dialogEnters, 2);
  assert.equal(f.count('key-1'), 1, 'option 1 is never retyped in the late-dialog branch');
  assert.equal(f.count('key-enter'), 3, 'one Enter for /new, two dialog Enters, none after it closed');
  assert.equal(f.state().status, 'working');
});

test('#1031 dialog that never closes is refused with a reason, bounded Enters, no prompt', t => {
  const f = fresh(t, { dialog: true, stuckDialog: true });
  const started = Date.now();
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog still open after [23] Enter presses on option 1 \(Use current Git worktree\); answer it by hand in w1:p5/);
  assert.ok(oneLine(r));
  const enters = f.state().dialogEnters;
  assert.ok(enters >= 2 && enters <= 3, `dialog Enters ${enters} must be retried and capped at 3`);
  assert.equal(f.count('key-enter'), enters + 1, 'only the /new Enter besides the dialog Enters');
  assert.equal(f.count('key-1'), 1);
  assert.equal(f.state().prompts, 0);
  assert.ok(Date.now() - started < 5000, 'bounded by MADO_FRESH_START_SECS');
});

test('#1031 dialog that closes to a composer holding text is refused naming the text and the cleanup', t => {
  const f = fresh(t, { dialog: true, dialogLeaves: '1' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog closed but the Codex prompt is not empty \(composer '1'\); clear it in w1:p5 \(ctrl\+u\), then rerun/);
  assert.ok(oneLine(r));
  assert.equal(f.state().prompts, 0);
  assert.equal(f.count('key-ctrl+u'), 0, '1 is not /new residue, so the helper leaves it alone');
});

test('#1031 fix1 dialog closed back without a new title: no retry Enter goes into the non-empty composer', t => {
  // Reviewer M1: the dialog text stays the newest marker in scrollback, above a composer that now holds text.
  const f = fresh(t, { dialog: true, dialogLeaves: '1', dialogScrollback: true });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog closed but the Codex prompt is not empty \(composer '1'\); clear it in w1:p5 \(ctrl\+u\), then rerun/);
  assert.ok(oneLine(r));
  assert.equal(f.count('key-enter'), 2, 'the /new Enter and one dialog Enter; no retry into the composer');
  assert.equal(f.state().prompts, 0);
});

// i1031-fix1 (audit i1031-audit1): fail closed before any key when the composer below a dialog holds anything or cannot
// be read, tell an active dialog from dialog text left in scrollback, and name the pane and the manual step on timeout.
for (const leaves of ['/newnew', '/ne', 'line one\nline two']) {
  test(`#1031 fix1 (H2) stale dialog above a composer holding ${JSON.stringify(leaves)}: no retry key, refused`, t => {
    const f = fresh(t, { dialog: true, dialogLeaves: leaves, dialogScrollback: true });
    const r = f.start();
    assert.equal(r.status, 1);
    assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog closed but the Codex prompt is not empty/);
    assert.ok(oneLine(r));
    assert.equal(f.count('key-enter'), 2, 'the /new Enter and the one dialog Enter; no retry into the composer');
    assert.equal(f.count('submit-draft'), 0);
    assert.equal(f.state().prompts, 0);
  });
}

test('#1031 fix1 (H1) dialog closes to a multi-line draft (no › on its last line): no retry key, refused', t => {
  const f = fresh(t, { dialog: true, dialogLeaves: 'first line\nsecond line' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog closed but the Codex prompt is not empty/);
  assert.equal(f.count('key-enter'), 2);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 (M5) prompt-and-confirm: a stale dialog above a draft gets no key at all, not even 1', t => {
  const f = fresh(t, { dialogScrollback: true }, { phase: 'composer', composer: 'my draft' });
  const r = f.promptOnly();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /holds unsent text 'my draft'/);
  assert.ok(!f.state().events.some(e => e.startsWith('key-')), `no key: ${f.state().events}`);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 (M5) prompt-and-confirm: a stale dialog above /new residue clears it and never types 1', t => {
  const f = fresh(t, { dialogScrollback: true }, { phase: 'composer', composer: '/new' });
  const r = f.promptOnly();
  assert.equal(r.status, 1, 'the old session is not fresh after the clear');
  assert.equal(f.count('key-ctrl+u'), 1);
  assert.equal(f.count('key-1'), 0);
  assert.equal(f.count('key-enter'), 0);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 (M4) dialog closing to neither dialog nor prompt names the pane and the manual step', t => {
  const f = fresh(t, { dialog: true, dialogClosesTo: 'blank' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog did not close to an empty Codex prompt; check w1:p5 by hand, then rerun prompt-and-confirm\n$/);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 (M4) a dialog or prompt that never appears names the pane and the manual step', t => {
  const f = fresh(t, { dialog: true, delayReads: 1000 });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared; check w1:p5 by hand, then rerun prompt-and-confirm/);
  assert.ok(oneLine(r));
});

import test from 'node:test';
import assert from 'node:assert/strict';
import { fresh, oneLine } from './fixtures/fresh-codex/harness.mjs';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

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
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog did not close to an empty Codex prompt \(no Codex title row '>_ OpenAI Codex \(v…' after the last \/new\); check w1:p5 by hand, then rerun prompt-and-confirm\n$/);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 (M4) a dialog or prompt that never appears names the pane and the manual step', t => {
  const f = fresh(t, { dialog: true, delayReads: 1000 });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared \(.+\); check w1:p5 by hand, then rerun prompt-and-confirm/);
  assert.ok(oneLine(r));
});

// #1046: a fresh session whose footer path wraps over two or more rows in a narrow pane (real capture 2026-12-07,
// fixtures/fresh-codex/pane-real-wrapped-idle.txt) is an empty fresh composer. The footer is the `Context N% used` row
// plus the rows its path wrapped onto; anything else under it, a draft above it, a dialog or a working session still
// refuses, and the reason names the row or shape. No ctrl+c ever reaches an empty composer (the fake exits 93 on one).
const keys = f => f.state().events.filter(e => e.startsWith('key-') || e === 'send-new' || e === 'ctrl-c-empty-composer');
const checkFresh = f => f.run('check-fresh', 'w1:p5', 'gpt-auditor', '--cwd', process.env.HOME + '/fixture-worktree');

for (const wrapRows of [2, 3]) {
  test(`#1046 dialog closes to a fresh session whose footer wraps over ${wrapRows} rows: empty, one prompt, working`, t => {
    const f = fresh(t, { dialog: true, emptyPane: 'real-wrapped-idle', wrapRows });
    const r = f.start();
    assert.equal(r.status, 0, r.stderr + r.stdout);
    assert.equal(f.state().prompts, 1);
    assert.equal(f.state().status, 'working');
    assert.equal(f.count('ctrl-c-empty-composer'), 0);
  });
}

test('#1046 check-fresh: the wrapped-footer fresh session is reported empty, read-only (no key, no prompt, no rename)', t => {
  for (const wrapRows of [2, 3]) {
    const f = fresh(t, { emptyPane: 'real-wrapped-idle', wrapRows }, { phase: 'empty' });
    const r = checkFresh(f);
    assert.equal(r.status, 0, r.stderr + r.stdout);
    assert.equal(r.stdout, 'fresh empty Codex prompt in w1:p5\n');
    assert.deepEqual(f.state().events.filter(e => e !== 'agent-list'), [], `read-only: ${f.state().events}`);
    assert.equal(f.state().prompts, 0);
  }
});

for (const [label, scenario, initial, reason] of [
  ['/new residue', { freshComposer: true }, { phase: 'composer', composer: '/new' }, /Codex composer in w1:p5 holds '\/new'; not an empty composer/],
  ['/newnew residue', { freshComposer: true }, { phase: 'composer', composer: '/newnew' }, /Codex composer in w1:p5 holds '\/newnew'; not an empty composer/],
  ['a draft', { freshComposer: true }, { phase: 'composer', composer: 'my draft' }, /Codex composer in w1:p5 holds 'my draft'; not an empty composer/],
  ['a live directory dialog', { dialogAbove: 'real-wrapped-idle' }, { phase: 'dialog' }, /pane w1:p5 is not a fresh empty Codex prompt \(the directory dialog is open\)/],
  ['a working session (agent working)', { emptyPane: 'real-wrapped-live' }, { phase: 'empty', status: 'working' }, /agent is working, not idle/],
  ['a working session (agent idle, screen still working)', { emptyPane: 'real-wrapped-live' }, { phase: 'empty' }, /pane w1:p5 is not a fresh empty Codex prompt \(no Codex title row/],
  ['a continuation row that looks like a prompt', { emptyPane: 'real-wrapped-idle', footerTail: '› Audit #1046' }, { phase: 'empty' }, /pane w1:p5 is not a fresh empty Codex prompt \(row '› Audit #1046' under the footer is neither its wrapped path nor a hint\)/],
  ['a continuation row with another path tail', { emptyPane: 'real-wrapped-idle', footerTail: 'worktree-old' }, { phase: 'empty' }, /screen cwd .*fixture-worktree-old != expected/],
  ['an old session (Context 38%)', {}, { phase: 'old' }, /pane w1:p5 is not a fresh empty Codex prompt \(no 'Context 0% used' footer row under the Codex title\)/],
]) {
  test(`#1046 check-fresh refuses a wrapped footer over ${label}, sending nothing`, t => {
    const f = fresh(t, scenario, initial);
    const r = checkFresh(f);
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.match(r.stderr, /^FAIL start-fresh-codex: /);
    assert.match(r.stderr, reason);
    assert.ok(oneLine(r));
    assert.deepEqual(keys(f), [], 'no key, no /new');
    assert.equal(f.state().prompts, 0);
  });
}

test('#1046 dialog closes to a wrapped footer whose next row is a › prompt line: refused, the message names the row', t => {
  const f = fresh(t, { dialog: true, emptyPane: 'real-wrapped-idle', footerTail: '› Audit #1046' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog did not close to an empty Codex prompt \(row '› Audit #1046' under the footer is neither its wrapped path nor a hint\); check w1:p5 by hand, then rerun prompt-and-confirm\n$/);
  assert.equal(f.state().prompts, 0);
  assert.equal(f.count('ctrl-c-empty-composer'), 0);
});

test('#1046 dialog closes to a working session over a wrapped footer: refused, the message names the shape', t => {
  const f = fresh(t, { dialog: true, emptyPane: 'real-wrapped-live' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: directory dialog did not close to an empty Codex prompt \(no Codex title row '>_ OpenAI Codex \(v…' after the last \/new\); check w1:p5/);
  assert.equal(f.state().prompts, 0);
});

test('#1046 prompt-and-confirm on an old session names the footer it did not recognise', t => {
  const f = fresh(t, {}, { phase: 'old' });
  const r = f.promptOnly();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /fresh Codex prompt is not empty \(no 'Context 0% used' footer row under the Codex title\)/);
  assert.equal(f.state().prompts, 0);
});

test('#1046 a failed run after a prompt was sent says so (the dispatch fallback never re-prompts it)', t => {
  const f = fresh(t, { dialog: true, neverStarts: true });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /agent never reached working after two prompt attempts; 2 prompts already sent\n$/);
});

test('#1046 fake herdr: ctrl+c into an empty composer fails hard', t => {
  const f = fresh(t, {}, { phase: 'empty' });
  const r = f.herdr('pane', 'send-keys', 'w1:p5', 'ctrl+c');
  assert.equal(r.status, 93);
  assert.equal(f.count('ctrl-c-empty-composer'), 1);
});

// i1046-fix1 (audit M2 gpt = M1 opus): a session that ignores /new and was already an empty fresh prompt refuses with
// an explicit reason, never "(None)". Audit M1 gpt: every handled refusal prints the structured stdout marker
// `start-fresh-codex: prompts-sent=N` when MADO_FRESH_PROMPTS_MARKER=1 (dispatch-audit.sh sets it), the only evidence
// dispatch-audit.sh accepts that no prompt was attempted; without it the refusal stays one line.
// Audit L3: a deadline that passes before the first poll still refuses cleanly (no NameError).
const marker = { MADO_FRESH_PROMPTS_MARKER: '1' };

test('#1046 fix1 an empty fresh prompt that ignores /new: the refusal says the screen is unchanged, never None', t => {
  const f = fresh(t, { newIgnored: true, emptyPane: 'real-wrapped-idle' }, { phase: 'empty' }, marker);
  const r = f.start();
  assert.equal(r.status, 1);
  assert.equal(r.stderr, 'FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared (empty Codex prompt, screen unchanged since before /new); check w1:p5 by hand, then rerun prompt-and-confirm\n');
  assert.doesNotMatch(r.stderr + r.stdout, /None/);
  assert.equal(r.stdout, 'start-fresh-codex: prompts-sent=0\n');
  assert.equal(f.state().prompts, 0);
});

test('#1046 fix1 every handled refusal prints prompts-sent=N on stdout: 0 before a prompt, 2 after two attempts', t => {
  const before = fresh(t, { dialog: true, delayReads: 1000 }, {}, marker);
  const r0 = before.start();
  assert.equal(r0.status, 1);
  assert.equal(r0.stdout, 'start-fresh-codex: prompts-sent=0\n');
  const after = fresh(t, { dialog: true, neverStarts: true }, {}, marker);
  assert.equal(fresh(t, { dialog: true, neverStarts: true }).start().stdout, '', 'no marker unless asked for');
  const r2 = after.start();
  assert.equal(r2.status, 1);
  assert.equal(r2.stdout, 'start-fresh-codex: prompts-sent=2\n');
  assert.equal(after.state().prompts, 2);
});

test('#1046 fix1 an abnormal exit after a prompt prints no prompts-sent marker', t => {
  for (const abortAfterPrompt of ['signal', 'exception']) {
    const f = fresh(t, { emptyPane: 'real-wrapped-idle', abortAfterPrompt }, {}, marker);
    const r = f.start();
    assert.notEqual(r.status, 0, abortAfterPrompt);
    assert.equal(f.state().prompts, 1, abortAfterPrompt);
    assert.doesNotMatch(r.stdout, /prompts-sent/, abortAfterPrompt);
  }
});

test('#1046 fix1 (L3) a deadline that passes before the first poll refuses with a named reason, no traceback', t => {
  const f = fresh(t, {}, {}, { MADO_FRESH_START_SECS: '0.000000001' });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared \(.+\); check w1:p5 by hand, then rerun prompt-and-confirm/);
  assert.doesNotMatch(r.stderr, /Traceback|NameError|None/);
  assert.equal(f.state().prompts, 0);
});

// #1149 fix2 (hosted run 50500952207 attempt 2: `Unexpected end of JSON input` in the test above). After the signal
// kill the fake outlives the helper the test waits on. It must not write the state again: a second save, which
// truncates and then writes, let state() read an empty file, and a write during cleanup fails it with ENOTEMPTY.
// The hold hook parks any save after the kill between its two steps, so the test reads at the worst moment every time.
const settle = (done, what) => {
  const until = Date.now() + 10000;
  while (!done()) {
    if (Date.now() > until) assert.fail(`${what} did not happen within 10 s`);
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  }
};

test('#1149 fix2 the fake that outlives the killed helper leaves the state readable and writes nothing more', t => {
  const hold = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1149-hold-'));
  t.after(() => fs.rmSync(hold, { recursive: true, force: true }));
  const at = name => path.join(hold, name);
  const f = fresh(t, { emptyPane: 'real-wrapped-idle', abortAfterPrompt: 'signal' }, {},
    { ...marker, MADO_FIXTURE_HOLD_DIR: hold, MADO_FIXTURE_HOLD_AT: 'orphan-save' });
  try {
    const r = f.start();
    assert.notEqual(r.status, 0);
    // The fake is still alive: parked inside a save after the kill, or already gone without one.
    settle(() => fs.existsSync(at('held')) || fs.existsSync(at('orphan-exited')), 'the outliving fake reaching a save or its exit');
    const bytes = fs.readFileSync(f.stateFile, 'utf8');
    const files = fs.readdirSync(f.dir).sort();
    assert.equal(JSON.parse(bytes).prompts, 1);
    fs.writeFileSync(at('release'), '');
    settle(() => fs.existsSync(at('orphan-exited')), 'the outliving fake exiting');
    assert.equal(fs.readFileSync(f.stateFile, 'utf8'), bytes, 'the fake wrote the state after the helper had returned');
    assert.deepEqual(fs.readdirSync(f.dir).sort(), files, 'the fake wrote into the fixture directory after the helper had returned');
  } finally {
    fs.writeFileSync(at('release'), '');
    settle(() => fs.existsSync(at('orphan-exited')), 'the outliving fake exiting (cleanup)');
  }
});

import test from 'node:test';
import assert from 'node:assert/strict';
import { fresh, oneLine } from './fixtures/fresh-codex/harness.mjs';

// #1031 item 2: a composer that already holds text (2026-12-07: /new, then /newnew in gpt-auditor after a failed run)
// is cleared only when the text is /new residue, and confirmed empty; residue that cannot be cleared, and any other
// text (a real draft), is refused with a reason that names the cleanup. herdr 0.9.5 accepts ctrl+u and backspace
// (C-u and BSpace are rejected).
const composer = text => ({ phase: 'composer', composer: text });

test('#1031 /new residue is cleared with ctrl+u before /new is sent, and the run succeeds', t => {
  const f = fresh(t, { dialog: true }, composer('/new'));
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const { events, prompts, status, composer: left } = f.state();
  assert.ok(events.indexOf('key-ctrl+u') >= 0 && events.indexOf('key-ctrl+u') < events.indexOf('send-new'), 'cleared before /new');
  assert.notEqual(left, '/new/new');
  assert.equal(prompts, 1);
  assert.equal(status, 'working');
});

test('#1031 /newnew residue is cleared too', t => {
  const f = fresh(t, { dialog: true }, composer('/newnew'));
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.state().prompts, 1);
});

test('#1031 residue that ctrl+u and backspace cannot clear is refused naming the cleanup; nothing else is sent', t => {
  const f = fresh(t, { dialog: true, residueStuck: true }, composer('/newnew'));
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: Codex composer in w1:p5 still holds '\/newnew' after ctrl\+u and backspace; clear it by hand \(focus the pane, ctrl\+u\), then rerun/);
  assert.ok(oneLine(r));
  const { events, prompts } = f.state();
  assert.ok(events.includes('key-ctrl+u'));
  assert.equal(f.count('key-backspace'), 7, 'one backspace per residue character, never more');
  assert.ok(!events.includes('send-new'), '/new is never typed over residue');
  assert.equal(prompts, 0);
});

test('#1031 a real draft in the composer is refused before any key or /new is sent', t => {
  const f = fresh(t, { dialog: true }, composer('please also check the ledger row'));
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: Codex composer in w1:p5 holds unsent text 'please also check the ledger row'; it is not \/new residue, so it was left alone: send or clear it in the pane \(ctrl\+u\), then rerun/);
  assert.ok(oneLine(r));
  const { events, prompts } = f.state();
  assert.ok(!events.some(e => e.startsWith('key-')), `no key sent: ${events}`);
  assert.ok(!events.includes('send-new'));
  assert.equal(prompts, 0);
});

test('#1031 text that only starts like /new (/newer) is a draft, not residue', t => {
  const f = fresh(t, { dialog: true }, composer('/newer plan'));
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /holds unsent text '\/newer plan'/);
  assert.ok(!f.state().events.some(e => e.startsWith('key-')));
});

test('#1031 prompt-and-confirm refuses a draft and never prompts', t => {
  const f = fresh(t, {}, composer('my draft'));
  const r = f.promptOnly();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /holds unsent text 'my draft'/);
  assert.equal(f.state().prompts, 0);
  assert.ok(!f.state().events.some(e => e.startsWith('key-')));
});

test('#1031 prompt-and-confirm clears /new residue before checking the fresh prompt', t => {
  const f = fresh(t, {}, composer('/new'));
  const r = f.promptOnly();
  // After the clear the session is the old one (Context 38% used), so the existing not-fresh refusal follows.
  assert.equal(r.status, 1);
  assert.ok(f.state().events.includes('key-ctrl+u'));
  assert.match(r.stderr, /fresh Codex prompt is not empty/);
  assert.equal(f.state().prompts, 0);
});

test('#1031 ctrl+u ignored: one backspace per residue character clears it and the run succeeds', t => {
  const f = fresh(t, { dialog: true, ctrlUIgnored: true }, composer('/newnew'));
  const r = f.start();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.count('key-backspace'), 7, 'exactly len(/newnew) backspaces');
  assert.equal(f.state().prompts, 1);
});

test('#1031 a draft that ends in /new, or has /new after other text, is a draft', t => {
  for (const draft of ['check the /new flow', 'x/new', 'check /new']) {
    const f = fresh(t, { dialog: true }, composer(draft));
    const r = f.start();
    assert.equal(r.status, 1, draft);
    assert.match(r.stderr, /holds unsent text/, draft);
    assert.ok(!f.state().events.some(e => e.startsWith('key-')), `${draft}: no key sent`);
  }
});

test('#1031 a failed start whose /new cannot be cleared reports both reasons on one line', t => {
  const f = fresh(t, { popup: true, stuckPopup: true, residueStuck: true });
  const r = f.start();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /^FAIL start-fresh-codex: fresh directory dialog or empty Codex prompt never appeared \(.+\); check w1:p5 by hand, then rerun prompt-and-confirm; Codex composer in w1:p5 still holds '\/new' after ctrl\+u and backspace; clear it by hand/);
  assert.ok(oneLine(r));
  assert.equal(f.count('key-backspace'), 4);
  assert.equal(f.state().prompts, 0);
});

test('#1031 fix1 /new is sent exactly once after the residue clear, after ctrl+u', t => {
  for (const residue of ['/new', '/newnew']) {
    const f = fresh(t, { dialog: true }, composer(residue));
    const r = f.start();
    assert.equal(r.status, 0, r.stderr + r.stdout);
    const { events } = f.state();
    assert.equal(f.count('send-new'), 1, residue);
    assert.ok(events.indexOf('key-ctrl+u') < events.indexOf('send-new'), residue);
  }
});

test('#1031 fix1 generated drafts: any character outside the /new residue alphabet is never cleared', t => {
  // Reviewer M3: the law, over a fixed pseudo-random sample (deterministic seed): residue-shaped text with one
  // foreign character inserted is a draft, refused with no key sent.
  let seed = 1031;
  const next = n => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
  const foreign = 'abcdxyz0189 .-_#ABCé';
  for (let i = 0; i < 8; i++) {
    const base = ['/new', '/newnew', '/new/new', '/ne'][next(4)];
    const at = 1 + next(base.length);
    const draft = base.slice(0, at) + foreign[next(foreign.length)] + base.slice(at);
    if (/^\/(?:\/?new)*(?:\/?ne?|\/)?$/.test(draft)) continue;
    const f = fresh(t, { dialog: true }, composer(draft));
    const r = f.start();
    assert.equal(r.status, 1, draft);
    assert.ok(!f.state().events.some(e => e.startsWith('key-')), `${draft}: no key sent`);
    assert.ok(!f.state().events.includes('send-new'), draft);
  }
});

// i1031-fix1 (audit H1): a composer above a Codex footer that does not read as one › line is a draft: refused before
// any key or /new. Only a screen without a Codex footer stays permissive.
for (const [draft, reason] of [['please review the long\nwrapped tail', /holds unsent text 'please review the long wrapped tail'/],
  ['first\n\nthird', /Codex composer in w1:p5 cannot be read \(a wrapped or multi-line draft\?\); it was left alone: send or clear it in the pane \(ctrl\+u\), then rerun/],
  ['/new\nmore', /holds unsent text '\/new more'/]]) {
  test(`#1031 fix1 (H1) multi-line or wrapped composer ${JSON.stringify(draft)} is refused before any key or /new`, t => {
    for (const run of ['start', 'promptOnly']) {
      const f = fresh(t, { dialog: true }, composer(draft));
      const r = f[run]();
      assert.equal(r.status, 1, run);
      assert.match(r.stderr, reason, run);
      assert.ok(oneLine(r), run);
      assert.ok(!f.state().events.some(e => e.startsWith('key-')), `${run}: no key: ${f.state().events}`);
      assert.ok(!f.state().events.includes('send-new'), run);
      assert.equal(f.state().prompts, 0, run);
    }
  });
}

// i1031-fix1 (audit M3): the fake's own contract, so the tests above prove what they claim.
test('#1031 fix1 (M3) fake herdr rejects key names real herdr rejects, before writing any key', t => {
  const f = fresh(t, {}, composer('draft'));
  for (const key of ['C-u', 'BSpace', 'delete', 'home', 'end']) {
    const r = f.herdr('pane', 'send-keys', 'w1:p5', 'ctrl+u', key);
    assert.equal(r.status, 1, key);
    assert.match(r.stdout, new RegExp(`unsupported key ${key}`), key);
  }
  assert.deepEqual(f.state().events, [], 'nothing written, not even the valid ctrl+u before the bad key');
  assert.equal(f.state().composer, 'draft');
});

test('#1031 fix1 (M3) fake herdr: Enter in a composer that holds text submits it', t => {
  const f = fresh(t, {}, composer('draft'));
  const r = f.herdr('pane', 'send-keys', 'w1:p5', 'enter');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(f.state().prompts, 1);
  assert.equal(f.count('submit-draft'), 1);
});

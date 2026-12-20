// #1170: dispatch-agy-audit.sh attempts, acknowledgment and cards (#1005 D8-D25). Part of the agy-audit-dispatch family,
// split from agy-audit-dispatch.test.mjs; the shared fixtures are in agy-audit-dispatch.helpers.mjs.
import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  here, helper, ROUND, PANE, AUDITORS, out, readJSON, mulberry32, noLeak, realTmpDir, scenario, promptFor,
  assertDispatched, dispatchAndFinish, assertRefused, NOT_DONE, assertConserved, assertWriteFailure, EVENTS
} from './agy-audit-dispatch.helpers.mjs';

test('i1005 D8 attempt numbering follows the oracle over generated outcome sequences (refusals never count)', t => {
  const OUTCOMES = ['acked', 'ignored', 'busy', 'clearFails'];
  for (let seed = 1; seed <= 5; seed++) {
    const rand = mulberry32(seed);
    const seq = Array.from({ length: 4 }, () => OUTCOMES[Math.floor(rand() * OUTCOMES.length)]);
    const s = scenario(t);
    let count = 0;
    for (const [i, outcome] of seq.entries()) {
      const label = `seed ${seed} sequence ${seq.join(',')} step ${i} (${outcome})`;
      s.setScenario(outcome === 'ignored' ? { onEnter: 'ignore' } : outcome === 'clearFails' ? { clearFails: true } : {});
      s.editPane(p => { p.agent.status = outcome === 'busy' ? 'working' : 'done'; p.conversation = ['earlier']; });
      const before = fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null;
      const r = s.run();
      if (outcome === 'busy' || outcome === 'clearFails' || count >= 2) {
        assert.equal(r.status, 2, `${label}\n${out(r)}`);
        if (outcome === 'acked' || outcome === 'ignored') assert.match(r.stderr, /ask the owner/, label);
        assert.deepEqual(fs.existsSync(s.finalPath) ? fs.readFileSync(s.finalPath) : null, before, `${label}: the record changed`);
        continue;
      }
      count += 1;
      if (outcome === 'acked') assertDispatched(s, r, count);
      else {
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

test('i1005 D9(a) Enter taken but agy never reaches working: NOT DONE, files kept, acked false', t => {
  const s = scenario(t, { scenario: { onEnter: 'ignore' } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  const m = NOT_DONE.exec(r.stderr);
  assert.ok(m, out(r));
  assert.match(m[1], /working/);
  noLeak(r, 'D9(a)');
  const a = s.attempt(1);
  for (const file of [a.diff, a.request, a.prompt, a.stage1.gpt]) assert.ok(fs.existsSync(file), `${file} kept`);
  const at = s.finalRecord().attempts;
  assert.equal(at.length, 1);
  assert.equal(at[0].acked, false);
  assert.ok(typeof at[0].reason === 'string' && at[0].reason.length > 0);
});

test('i1005 D9(b) a permission prompt after Enter: NOT DONE naming it, and Enter is never pressed again', t => {
  const s = scenario(t, { scenario: { onEnter: 'permission' } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/);
  const enters = s.changing().filter(a => a[1] === 'send-keys');
  assert.equal(enters.length, 2, `Enter pressed ${enters.length} times (an Enter on the card would approve it): ${JSON.stringify(s.changing())}`);
  assert.equal(s.herdrState().panes[PANE].prompt, 'file', 'the permission card was answered');
  assert.equal(s.herdrState().panes[PANE].approved ?? 0, 0, 'the permission card was approved');
});

test('i1005 D9(c) the prompt never reaches the input box: NOT DONE, and no Enter after the prompt', t => {
  const s = scenario(t, { scenario: { promptDrops: true } });
  const r = s.run();
  assert.equal(r.status, 1, out(r));
  assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /input box/);
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  assert.ok(at >= 0, JSON.stringify(c));
  assert.deepEqual(c.slice(at + 1), [], `something was sent after the prompt: ${JSON.stringify(c.slice(at + 1))}`);
});

test('i1005 D9(d) the prompt is submitted by exactly one Enter, sent only once the box holds exactly the prompt', t => {
  const s = scenario(t);
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  const at = c.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  assert.deepEqual(c.slice(at + 1), [['pane', 'send-keys', PANE, 'Enter']], JSON.stringify(c));
  // The Enter's own guard read came after the typing and showed the prompt in the box.
  const all = s.calls();
  const typed = all.findIndex(a => a[1] === 'send-text' && a[3] === promptFor(s, 1));
  const enter = all.findIndex((a, i) => i > typed && a[1] === 'send-keys');
  assert.ok(all.slice(typed + 1, enter).some(a => a[0] === 'pane' && a[1] === 'read'), `no pane read between the prompt and its Enter: ${JSON.stringify(all.slice(typed))}`);
});

test('i1005 D10 a lost agent name is restored with herdr agent rename before the prompt', t => {
  const s = scenario(t);
  s.editPane(p => { p.agent.name = null; });
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  const rename = c.findIndex(a => a[0] === 'agent' && a[1] === 'rename');
  const prompt = c.findIndex(a => a[1] === 'send-text' && a[3] !== '/clear');
  assert.deepEqual(c[rename], ['agent', 'rename', PANE, 'agy-auditor']);
  assert.ok(rename < prompt, JSON.stringify(c));
  assert.equal(s.herdrState().panes[PANE].agent.name, 'agy-auditor');
});

test('i1005 D11 a working pane after an unacknowledged attempt blocks the next one until the turn ends', t => {
  const s = scenario(t, { scenario: { onEnter: 'ignore' } });
  assert.equal(s.run().status, 1);
  s.editPane(p => { p.agent.status = 'working'; });
  s.setScenario({});
  assertConserved(s, () => s.run(), /working/, { label: 'D11' });
  s.finishTurn();
  assertDispatched(s, s.run(), 2);
});

test('i1005 D12 paths with a space, a quote and a $ survive the prompt', t => {
  const s = scenario(t, { wtParent: "w t'1$x", agyParent: "a b'c$d" });
  dispatchAndFinish(s, 1);
  const prompt = s.changing().find(a => a[1] === 'send-text' && a[3] !== '/clear')[3];
  assert.equal(prompt, promptFor(s, 1));
  assert.ok(prompt.includes(s.attempt(1).report));
  for (const stray of ['a', "b'c$d", 'w', "t'1$x", '1$x']) assert.equal(fs.existsSync(path.join(s.dir, stray)), false, `stray ${stray}`);
});

test('i1005 D13 the default agy dir is realpath(HOME/.mado)/herdr/agy-auditor', t => {
  const dir0 = realTmpDir('mado-i1005-adh-');
  t.after(() => fs.rmSync(dir0, { recursive: true, force: true }));
  const agyDir = path.join(dir0, 'real-mado', 'herdr', 'agy-auditor');
  fs.mkdirSync(agyDir, { recursive: true });
  const s = scenario(t, { agyDir });
  fs.symlinkSync(path.join(dir0, 'real-mado'), path.join(s.home, '.mado'));
  dispatchAndFinish(s, 1, { agyDir: null });
  assert.equal(s.finalRecord().attempts[0].report, s.attempt(1).report);
  assert.ok(!s.attempt(1).report.includes('/.mado/'));
});

test('i1005 D14 the default record dir is realpath(HOME/.mado)/herdr/delegator/dispatch', t => {
  const s = scenario(t);
  const realMado = path.join(s.dir, 'real-mado');
  const recordDir = path.join(realMado, 'herdr', 'delegator', 'dispatch');
  fs.mkdirSync(recordDir, { recursive: true });
  fs.symlinkSync(realMado, path.join(s.home, '.mado'));
  s.writeStage1(s.stage1Record(), path.join(recordDir, `${ROUND}-dispatch.json`));
  fs.rmSync(s.stage1Path);
  dispatchAndFinish(s, 1, { recordDir: null });
  const rec = readJSON(path.join(recordDir, `${ROUND}-final-dispatch.json`), 'the final record in the default dir');
  assert.equal(rec.attempts[0].report, s.attempt(1).report);
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D15 no stage-1 verdict or COUNT leaks into dispatch output (acked, not acked, refused)', t => {
  const s = scenario(t);
  noLeak(dispatchAndFinish(s, 1), 'acked');
  s.setScenario({ onEnter: 'ignore' });
  const notAcked = s.run();
  assert.equal(notAcked.status, 1, out(notAcked));
  noLeak(notAcked, 'not acked');
  s.finishTurn();
  const owner = s.run();
  assertRefused(owner, /ask the owner/);
  noLeak(owner, 'ask the owner');
});

test('i1005 D16 the old per-round runner path is gone: no agy-audit-run.sh, no herdr pane run', t => {
  assert.equal(fs.existsSync(path.join(here, 'agy-audit-run.sh')), false, 'agy-audit-run.sh is still in scripts/');
  const text = fs.readFileSync(helper, 'utf8');
  assert.ok(!/agy-audit-run|"pane", "run"/.test(text), 'the dispatcher still runs a command in the pane');
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  assert.ok(!s.calls().some(a => a[0] === 'pane' && a[1] === 'run'), 'herdr pane run was called');
});

// fix1 dry run (2026-12-03): the live w1:pF had a 2-row viewport, where agy cannot draw its input box.
test('i1005 D17 a pane too short for agy (2 rows) is refused with the rows and the fix; nothing written or typed', t => {
  const s = scenario(t);
  s.editPane(p => { p.rows = 2; });
  const r = assertConserved(s, () => s.run(), /2 rows.*at least 10|at least 10.*2 rows/, { label: 'D17' });
  assert.match(r.stderr, /herdr pane resize|zoom/);
  assert.equal(fs.existsSync(s.finalPath), false);
  s.editPane(p => { p.rows = 10; });
  dispatchAndFinish(s, 1);
});

test('i1005 D18 a prompt that agy output pushed off a 12-row screen is still acknowledged (recent buffer)', t => {
  const s = scenario(t, { scenario: { workLines: 30 } });
  s.editPane(p => { p.rows = 12; });
  assertDispatched(s, s.run(), 1);
  assert.equal(s.finalRecord().attempts[0].acked, true);
});

// fix1 live run (2026-12-03): agy draws a submitted prompt a moment later; reads in between show neither the box text
// nor the conversation. The dispatcher waits for the acknowledgment and never sends a second Enter.
test('i1005 D19 a submitted prompt that agy draws late is acknowledged, with no second Enter', t => {
  const s = scenario(t, { scenario: { renderLag: 4 } });
  assertDispatched(s, s.run(), 1);
  const c = s.changing();
  assert.equal(c.filter(a => a[1] === 'send-keys').length, 2, JSON.stringify(c));
  assert.deepEqual(c.at(-1), ['pane', 'send-keys', PANE, 'Enter'], `something followed the prompt's Enter: ${JSON.stringify(c)}`);
});

// fix2 (gpt F1): the stage-1 auditors' real VERDICT layout (`VERDICT   audit · <round> @ <head7>   (range <base7>..<head7>)
// tier …`) is accepted: the head field is the token after `@`.
test('i1005 D20 stage-1 VERDICT lines in the auditors\' real layout are accepted', t => {
  const s = scenario(t);
  for (const name of AUDITORS) {
    const text = s.stage1Text(name).replace(/^VERDICT .*$/m,
      `VERDICT   audit · ${ROUND} @ ${s.head.slice(0, 7)}   (range ${s.base.slice(0, 7)}..${s.head.slice(0, 7)})   tier High — STAGE1TOKEN-${name}`);
    s.writeReport(name, text);
  }
  assertDispatched(s, s.run(), 1);
});
test('i1005 D21 rounds/ unusable after /clear: NOT DONE attempt 1 recorded; the next run is attempt 2', t => {
  const s = scenario(t);
  const rounds = path.join(s.agyDir, 'rounds');
  fs.rmSync(rounds, { recursive: true, force: true });
  fs.writeFileSync(rounds, 'not a folder\n');
  assertWriteFailure(s, s.run(), /round inputs/);
  fs.rmSync(rounds);
  fs.mkdirSync(rounds);
  s.editPane(p => { p.agent.status = 'done'; });
  assertDispatched(s, s.run(), 2);
});
test('i1005 D22 a copy failing after the tree snapshot: NOT DONE attempt 1 recorded; the partial folder does not block attempt 2', t => {
  const s = scenario(t);
  const req = s.requests['opus-auditor'];
  fs.chmodSync(req, 0o000);
  s.cleanup(() => fs.chmodSync(req, 0o644));
  assertWriteFailure(s, s.run(), /round inputs/);
  assert.ok(fs.existsSync(s.attempt(1).tree), 'the scenario should fail after the snapshot');
  fs.chmodSync(req, 0o644);
  s.editPane(p => { p.agent.status = 'done'; });
  assertDispatched(s, s.run(), 2);
});
for (const ev of EVENTS) {
  for (const kind of ['file', 'write', 'command']) {
    test(`i1005 D23 a ${kind} card drawn right after ${ev.after} stops the next keystroke: NOT DONE, nothing approved`, t => {
      const s = scenario(t, { scenario: { cardOn: { after: ev.after, kind } } });
      const r = s.run();
      assert.equal(r.status, 1, out(r));
      assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/, out(r));
      assert.match(r.stderr, /nothing more (was )?sent/, out(r));
      const p = s.herdrState().panes[PANE];
      assert.equal(p.approved ?? 0, 0, `the ${kind} card was approved: ${JSON.stringify(s.changing())}`);
      assert.equal(p.denied ?? 0, 0, `the ${kind} card was answered`);
      assert.equal(p.prompt, kind, 'the card is no longer pending');
      const c = s.changing();
      const last = ev.last ?? ['pane', 'send-text', PANE, promptFor(s, 1)];
      assert.deepEqual(c.at(-1), last, `something was sent after ${ev.after}: ${JSON.stringify(c)}`);
      assert.equal(c.filter(a => a.join(' ') === last.join(' ')).length, 1, JSON.stringify(c));
      if (ev.attempt) {
        const at = s.finalRecord().attempts;
        assert.equal(at.length, 1);
        assert.equal(at[0].acked, false);
        assert.match(at[0].reason, /permission prompt/);
      } else {
        assert.equal(fs.existsSync(s.finalPath), false, 'a card at the /clear step was recorded as an attempt');
        assert.equal(fs.existsSync(s.attempt(1).round), false, 'round files were written after a card at the /clear step');
      }
    });
  }
}

// The guard reads herdr's status, then the screen, then sends. A write card (status done) drawn after the status read
// must still stop the keystroke, so the screen read is the last call before each send.
test('i1005 D23b a write card drawn after the status read, before the screen read, still stops the keystroke', t => {
  for (const after of ['clear-typed', 'prompt-typed']) {
    const s = scenario(t, { scenario: { cardOn: { after, kind: 'write', calls: 2 } } });
    const r = s.run();
    assert.equal(r.status, 1, `${after}\n${out(r)}`);
    const p = s.herdrState().panes[PANE];
    assert.equal(p.approved ?? 0, 0, `${after}: the card was approved: ${JSON.stringify(s.calls().slice(-6))}`);
    assert.equal(p.prompt, 'write', after);
  }
});

test('i1005 D24 the slash menu highlighting another command: Enter is not sent, nothing counted', t => {
  const s = scenario(t, { scenario: { menuFirst: '/config' } });
  const r = s.run();
  assertRefused(r, /\/clear/, { label: 'D24' });
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], 'Enter was sent on another highlighted command');
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('i1005 D25 the fake pane draws live cards in place of the box, and a typed 1 or Enter approves them', t => {
  // Fixture check the D23 rows rely on (fix2 probe: a typed digit and herdr's Enter answered live cards).
  const s = scenario(t);
  s.editPane(p => { p.prompt = 'write'; p.agent.status = 'done'; });
  const fake = path.join(s.bin, 'herdr');
  const call = (...a) => spawnSync(fake, a, { env: s.env, encoding: 'utf8' });
  const view = call('pane', 'read', PANE, '--source', 'visible').stdout;
  assert.match(view, /Allow creation of this file\?/);
  assert.doesNotMatch(view.split('\n').slice(-3).join('\n'), /^> $/m, 'the card should replace the input box');
  call('pane', 'send-text', PANE, 'i910');
  assert.equal(s.herdrState().panes[PANE].approved, 1, 'a typed 1 did not approve the card');
  s.editPane(p => { p.prompt = 'file'; });
  call('pane', 'send-keys', PANE, 'Enter');
  assert.equal(s.herdrState().panes[PANE].approved, 2, 'Enter did not approve the card');
});

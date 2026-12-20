// #1170: dispatch-agy-audit.sh box-drawing glyphs and ambiguous boxes (#1019 fix1) and adopted records at stage 2
// (#1020 G). Part of the agy-audit-dispatch family, split from agy-audit-dispatch.test.mjs; the shared fixtures are in
// agy-audit-dispatch.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {
  PANE, AUDITORS, out, mulberry32, noLeak, scenario, promptFor, assertDispatched, NOT_DONE, assertConserved,
  narrow, entersAfterPrompt, W4RE, CONV_RE, recentRows, assertBoxRefused, drawnBox, agyNarrow, ADOPT_REASON,
  adoptedScenario
} from './agy-audit-dispatch.helpers.mjs';

test('#1019 fix1 A1 a box-drawing character inside the prompt is kept on both sides: acknowledged (glyph, border; `─` and `│`)', t => {
  for (const [parent, style] of [['p─q', 'glyph'], ['p─q', 'border'], ['p│q', 'border'], ['p│q', 'glyph']]) {
    const label = `${parent} ${style}`;
    const s = agyNarrow(t, parent, 40, { wrapStyle: style });
    assert.ok(promptFor(s, 1).includes(parent), label);
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], label);
    assert.ok(recentRows(s).some(l => l.includes(parent) && !/^\s*─{3,}\s*$/.test(l)), label);
  }
});

test('#1019 fix1 A2 a box showing an extra box-drawing character in a word gets no Enter (`─` and `│`)', t => {
  for (const boxMutate of ['boxChar', 'barChar']) {
    const s = narrow(t, 40, { wrapStyle: boxMutate === 'barChar' ? 'border' : 'glyph', boxMutate });
    assertBoxRefused(s, s.run(), boxMutate);
  }
});

test('#1019 fix1 A3 an extra `>`-only row in a box holding the prompt gets no Enter', t => {
  const s = narrow(t, 40, { wrapStyle: 'glyph', boxMutate: 'glyphRow' });
  assertBoxRefused(s, s.run(), 'glyphRow');
});

test('#1019 fix1 G5 a frame missing on one row is ambiguous: no Enter', t => {
  const s = narrow(t, 40, { wrapStyle: 'border', boxMutate: 'frameBroken' });
  assertBoxRefused(s, s.run(), 'frameBroken');
});

test('#1019 fix1 A4/G6 a content `>` at the start of a continuation row is kept: acknowledged (indent and glyph)', t => {
  for (const [style, start] of [['indent', '  >b'], ['glyph', '> >b']]) {
    const s = agyNarrow(t, 'a >b', 40, { wrapStyle: style });
    const rows = drawnBox(s, promptFor(s, 1));
    assert.ok(rows.slice(1).some(r => r.startsWith(start)), `${style}: no continuation row starts with ${start}: ${JSON.stringify(rows)}`);
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], style);
  }
});

test('#1019 fix1 A5/G7 a conversation that does not draw exactly the prompt is not an acknowledgment', t => {
  for (const convMutate of ['glyphRow', 'boxChar', 'extraBefore', 'extraAfter']) {
    const s = narrow(t, 40, { wrapStyle: 'glyph', convMutate });
    const r = s.run();
    assert.equal(r.status, 1, `${convMutate}\n${out(r)}`);
    const reason = NOT_DONE.exec(r.stderr)?.[1] ?? '';
    assert.match(reason, CONV_RE, convMutate);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], convMutate);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, convMutate);
    assert.equal(at[0].acked, false, convMutate);
  }
});

test('#1019 fix1 A7/G7 an ambiguous box is never empty: blank or glyph rows inside, no marker, text at column 0', t => {
  for (const boxRaw of [['>', '  ', '>'], ['>', '>', '  x'], ['x y'], ['> a', 'b'], ['> a', '> b', '  c']]) {
    const s = scenario(t);
    s.setScenario({ boxRaw });
    assertConserved(s, () => s.run(), /the agy input box on w1:pF has text/, { label: JSON.stringify(boxRaw) });
  }
});

test('#1019 fix1 A6 round trip: any prompt, width and style reads back; any change gets no Enter (seed 10192)', t => {
  const rand = mulberry32(10192);
  const letters = 'abcdefghijklmnopqrstuvwxyz';
  const alphabet = `${letters}  >─│`;
  const parent = () => {
    const n = 3 + Math.floor(rand() * 10);
    let v = letters[Math.floor(rand() * 26)];
    while (v.length < n - 1) {
      const c = alphabet[Math.floor(rand() * alphabet.length)];
      if ((c === ' ' || c === '─') && v.endsWith(c)) continue;
      v += c;
    }
    return v + letters[Math.floor(rand() * 26)];
  };
  const styles = ['glyph', 'indent', 'border'];
  const mutations = ['word', 'extraBefore', 'extraAfter', 'truncate', 'boxChar', 'glyphRow'];
  for (let i = 0; i < 10; i++) {
    const agyParent = i === 0 ? 'a >b─c│d' : parent();
    const style = i < 3 ? styles[i] : styles[Math.floor(rand() * 3)];
    const cols = 24 + Math.floor(rand() * 97);
    const mutate = i < 3 ? 'none' : i === 3 ? 'boxChar' : i === 4 ? 'glyphRow' : (rand() < 0.5 ? 'none' : mutations[Math.floor(rand() * mutations.length)]);
    const label = `seed 10192 sample ${i} parent=${JSON.stringify(agyParent)} cols=${cols} style=${style} mutate=${mutate}`;
    const s = agyNarrow(t, agyParent, cols, { wrapStyle: style, ...(mutate === 'none' ? {} : { boxMutate: mutate }) });
    const ok = mutate === 'none';
    const r = s.run();
    assert.equal(r.status, ok ? 0 : 1, `${label}\n${out(r)}`);
    if (ok) assertDispatched(s, r, 1);
    else assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', W4RE, label);
    assert.equal(entersAfterPrompt(s).length, ok ? 1 : 0, label);
    assert.equal(s.finalRecord().attempts[0].acked, ok, label);
  }
});

test('i1020 G1 an adopted record with fresh valid reports goes to stage 2 like a dispatched one', t => {
  const { s, rec, D } = adoptedScenario(t);
  assert.equal(rec.done, true);
  for (const name of AUDITORS) {
    assert.equal(rec.auditors[name].manual, true, name);
    assert.equal(rec.auditors[name].manual_reason, ADOPT_REASON, name);
    assert.equal(rec.auditors[name].report, s.reports[name], name);
    s.writeReport(name, s.stage1Text(name), D + 5);
  }
  const r = s.run();
  assertDispatched(s, r, 1);
  noLeak(r, 'G1');
  const at = s.finalRecord().attempts[0];
  assert.equal(at.acked, true);
  assert.equal(at.head, s.head);
  assert.deepEqual(at.stage1, { gpt: s.reports['gpt-auditor'], opus: s.reports['opus-auditor'] });
});

test('i1020 G2 an adopted record with a report older than its dispatched_at is refused, per auditor, nothing written', t => {
  for (const [stale, fresh] of [['gpt-auditor', 'opus-auditor'], ['opus-auditor', 'gpt-auditor']]) {
    const { s, D } = adoptedScenario(t);
    s.writeReport(stale, s.stage1Text(stale), D - 1);
    s.writeReport(fresh, s.stage1Text(fresh), D + 5);
    assertConserved(s, () => s.run(), new RegExp(`${stale} report .* is older than its dispatched_at`), { label: `G2 ${stale}` });
    assert.equal(fs.existsSync(s.finalPath), false);
  }
});

test('i1020 G3 a report written in the adopt second is fresh', t => {
  const { s, D } = adoptedScenario(t);
  for (const name of AUDITORS) s.writeReport(name, s.stage1Text(name), D);
  assertDispatched(s, s.run(), 1);
});

test('i1020 G4 an adopted record that is not done, or whose report is not written yet, is refused', t => {
  const a = adoptedScenario(t, { only: 'gpt' });
  assert.equal(a.rec.done, false);
  a.s.writeReport('gpt-auditor', a.s.stage1Text('gpt-auditor'), a.D + 5);
  assertConserved(a.s, () => a.s.run(), /is not done \(done=False\)/, { label: 'G4a' });
  const b = adoptedScenario(t);
  b.s.writeReport('opus-auditor', b.s.stage1Text('opus-auditor'), b.D + 5);
  assertConserved(b.s, () => b.s.run(), /gpt-auditor report .* is not a file/, { label: 'G4b' });
});

test('i1020 G5 manual keys never change the stage-2 verdict; only the report ages do (seed 1020)', t => {
  const rand = mulberry32(1020);
  const chars = ['"', "'", '$', 'é', '「', ' ', 'x', ';'];
  const manual = rec => {
    const reason = Array.from({ length: 12 }, () => chars[Math.floor(rand() * chars.length)]).join('');
    for (const e of Object.values(rec.auditors)) Object.assign(e, { manual: true, manual_reason: reason, acked_at: e.dispatched_at });
    return rec;
  };
  const verdict = r => r.status === 0 ? r.stdout.split('\n')[0] : (/^dispatch-agy-audit: refused: (.*)$/m.exec(r.stderr)?.[1] ?? out(r));
  for (const [g, o] of [[0, 0], [5, 5], [-1, 5], [5, -1], [-1, -1]]) {
    const accept = g >= 0 && o >= 0;
    const results = [];
    const one = s0 => s0 ?? scenario(t);
    let s = null;
    for (const variant of [false, true]) {
      if (accept || s === null) s = one(null);
      const rec = s.stage1Record();
      s.writeStage1(variant ? manual(rec) : rec);
      s.writeReport('gpt-auditor', s.stage1Text('gpt-auditor'), s.T + g);
      s.writeReport('opus-auditor', s.stage1Text('opus-auditor'), s.T + o);
      const r = s.run();
      assert.equal(r.status, accept ? 0 : 2, `offsets ${g},${o} manual=${variant}: ${out(r)}`);
      results.push(verdict(r).split(s.dir).join('<dir>').split(s.head).join('<head>'));
    }
    assert.equal(results[1], results[0], `offsets ${g},${o}`);
  }
});

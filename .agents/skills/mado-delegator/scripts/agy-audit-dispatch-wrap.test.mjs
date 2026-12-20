// #1170: dispatch-agy-audit.sh live slash menu (#1007), wrapped prompts (#1019 W) and narrow panes (#1029). Part of the
// agy-audit-dispatch family, split from agy-audit-dispatch.test.mjs; the shared fixtures are in agy-audit-dispatch.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  here, helper, fakeDir, ROUND, PANE, env0, squash, out, mulberry32, scenario, promptFor, assertDispatched,
  assertRefused, NOT_DONE, assertConserved, LIVE_MENU, MENU_REFUSALS, narrow, entersAfterPrompt, fakeRead,
  CONV_RE
} from './agy-audit-dispatch.helpers.mjs';

test('i1007 M1 the live slash menu (another command row, a blank line, the navigation line) gets the /clear Enter', t => {
  assert.ok(LIVE_MENU.length >= 4 && LIVE_MENU.includes(''), 'the live fixture has a blank line in the menu');
  assert.match(LIVE_MENU[0], /^> \/clear\s/);
  assert.ok(LIVE_MENU.slice(1).some(l => /^\s+\/\S/.test(l)), 'the live fixture has another command row');
  assert.doesNotMatch(LIVE_MENU.join('\n'), /\/Users\/|@/, 'the fixture holds a personal path or address');
  const s = scenario(t);
  const fake = path.join(s.bin, 'herdr');
  spawnSync(fake, ['pane', 'send-text', PANE, '/clear'], { env: s.env });
  const view = spawnSync(fake, ['pane', 'read', PANE, '--source', 'visible'], { env: s.env, encoding: 'utf8' }).stdout.split('\n');
  const at = view.indexOf(LIVE_MENU[0]);
  assert.deepEqual(view.slice(at, at + LIVE_MENU.length), LIVE_MENU, 'the fake does not draw the live menu');
  s.editPane(p => { p.input = ''; });
  s.editState(st => { st.calls.splice(-2); }); // the probe's own send-text and read above are not the dispatcher's
  assertDispatched(s, s.run(), 1);
  assert.deepEqual(s.changing().slice(0, 2), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter']]);
});
for (const row of MENU_REFUSALS) {
  test(`i1007 M2 the /clear Enter is not sent: ${row.name}; nothing counted`, t => {
    const s = scenario(t, { scenario: row.scenario });
    const r = s.run();
    assertRefused(r, /\/clear/, { label: row.name });
    assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], `${row.name}: a key followed the typed /clear`);
    assert.equal(fs.existsSync(s.finalPath), false);
  });
}

test('i1007 M3 a card drawn over the live menu still stops the /clear Enter (nothing approved)', t => {
  for (const kind of ['file', 'write', 'command']) {
    const s = scenario(t, { scenario: { cardOn: { after: 'clear-typed', kind, calls: 2 } } });
    const r = s.run();
    assert.equal(r.status, 1, `${kind}\n${out(r)}`);
    assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', /permission prompt/, kind);
    assert.equal(s.herdrState().panes[PANE].approved ?? 0, 0, kind);
    assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']], kind);
  }
});

test('#1019 FW the fake wraps the box per style at the pane width; no width keeps today\'s screen', t => {
  const s = scenario(t);
  const text = 'Final audit round i1005-r1 at head 0123456789abcdef: read and follow /some/long/path/to/request.md now';
  const wide = (() => { s.editPane(p => { p.input = text; }); return fakeRead(s); })();
  assert.ok(wide.includes(`> ${text}`), 'without cols the box is one row, as before');
  const boxRows = () => {
    const v = fakeRead(s);
    const rules = v.map((l, i) => (/^\s*─{3,}\s*$/.test(l) ? i : -1)).filter(i => i >= 0);
    return v.slice(rules.at(-2) + 1, rules.at(-1));
  };
  s.editPane(p => { p.cols = 40; });
  for (const [style, check] of [
    ['glyph', rows => rows.every(r => r.startsWith('> '))],
    ['indent', rows => rows[0].startsWith('> ') && rows.slice(1).every(r => r.startsWith('  '))],
    ['border', rows => rows.every(r => r.startsWith('│ ') && r.endsWith(' │'))],
  ]) {
    s.setScenario({ wrapStyle: style });
    const rows = boxRows();
    assert.ok(rows.length >= 3, `${style}: ${JSON.stringify(rows)}`);
    assert.ok(check(rows), `${style}: ${JSON.stringify(rows)}`);
    assert.ok(rows.every(r => r.length <= 40), `${style}: a row is wider than the pane`);
    assert.equal(squash(rows.join('').replace(/^\s*>|[│]/gm, '')).replace(/>/g, ''), squash(text).replace(/>/g, ''), style);
  }
  s.editPane(p => { p.input = ''; });
  s.setScenario({ emptyRows: 3 });
  assert.deepEqual(boxRows(), ['>', '>', '>']);
});

test('#1019 W1 a prompt wrapped at 40 columns with `>` on every row: one Enter, acknowledged, attempt 1', t => {
  const s = narrow(t, 40, { wrapStyle: 'glyph' });
  const r = s.run();
  assertDispatched(s, r, 1);
  const prompt = promptFor(s, 1);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, prompt], ['pane', 'send-keys', PANE, 'Enter']]);
  assert.deepEqual(s.herdrState().panes[PANE].conversation, [prompt]);
  const at = s.finalRecord().attempts;
  assert.equal(at.length, 1);
  assert.equal(at[0].acked, true);
  assert.equal(at[0].report_task, `${ROUND}-agy1`);
  // The screen really wrapped: the prompt took several `>` rows in the conversation.
  assert.ok(fakeRead(s, 'recent').filter(l => l.startsWith('> ')).length >= 5);
});

test('#1019 W2/W3 indented and `│`-framed wrapped prompts are acknowledged with one Enter', t => {
  for (const style of ['indent', 'border']) {
    const s = narrow(t, 40, { wrapStyle: style });
    assertDispatched(s, s.run(), 1);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], style);
    assert.equal(s.finalRecord().attempts[0].acked, true, style);
  }
});

test('#1019 W4 a wrapped box holding other text gets no Enter: one word changed, text before, text after, cut short', t => {
  for (const mutate of ['word', 'extraBefore', 'extraAfter', 'truncate']) {
    const s = narrow(t, 40, { wrapStyle: 'glyph', boxMutate: mutate });
    const r = s.run();
    assert.equal(r.status, 1, `${mutate}\n${out(r)}`);
    const reason = NOT_DONE.exec(r.stderr)?.[1] ?? '';
    assert.match(reason, /^the agy input box on w1:pF was not `.*` with only the footer under it within .*; the prompt's Enter not sent$/, mutate);
    assert.deepEqual(entersAfterPrompt(s), [], `${mutate}: a key followed the prompt`);
    assert.deepEqual(s.herdrState().panes[PANE].conversation, [], mutate);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, mutate);
    assert.equal(at[0].acked, false, mutate);
    assert.equal(at[0].reason, reason, mutate);
  }
});

test('#1019 W5 the outcome does not depend on the width or the wrap style (seed 1019)', t => {
  const rand = mulberry32(1019);
  const styles = ['glyph', 'indent', 'border'];
  const mutations = ['word', 'extraBefore', 'extraAfter', 'truncate'];
  const samples = [];
  for (let i = 0; i < 8; i++) {
    const cols = 24 + Math.floor(rand() * 97);
    const style = i < 3 ? styles[i] : styles[Math.floor(rand() * 3)];
    const mutate = i === 3 || i === 4 ? mutations[Math.floor(rand() * 4)] : (rand() < 0.3 ? mutations[Math.floor(rand() * 4)] : 'none');
    samples.push({ cols, style, mutate });
  }
  for (const [i, { cols, style, mutate }] of samples.entries()) {
    const label = `seed 1019 sample ${i} cols=${cols} style=${style} mutate=${mutate}`;
    const s = narrow(t, cols, { wrapStyle: style, ...(mutate === 'none' ? {} : { boxMutate: mutate }) });
    const ok = mutate === 'none';
    const r = s.run();
    assert.equal(r.status, ok ? 0 : 1, `${label}\n${out(r)}`);
    if (ok) assertDispatched(s, r, 1);
    assert.equal(entersAfterPrompt(s).length, ok ? 1 : 0, label);
    const at = s.finalRecord().attempts;
    assert.equal(at.length, 1, label);
    assert.equal(at[0].acked, ok, label);
  }
});

test('#1019 W6 an empty narrow box is still empty; leftover text in a narrow box is still refused', t => {
  for (const emptyRows of [0, 3]) {
    const s = narrow(t, 30, { wrapStyle: 'glyph', ...(emptyRows ? { emptyRows } : {}) });
    assertDispatched(s, s.run(), 1);
  }
  const s = narrow(t, 12, { wrapStyle: 'glyph' });
  s.editPane(p => { p.input = 'half a sentence'; });
  assertConserved(s, () => s.run(), /the agy input box on w1:pF has text/);
});

test('#1029 live narrow capture pins indented continuation and empty marker box', t => {
  const rows = fs.readFileSync(path.join(fakeDir, 'live-narrow-box.txt'), 'utf8').split('\n');
  const rules = rows.map((row, i) => (/^─{10,}$/.test(row) ? i : -1)).filter(i => i >= 0);
  assert.deepEqual(rows.slice(rules.at(-2) + 1, rules.at(-1)), ['>']);
  assert.match(rows.slice(rules[0] + 1, rules.at(-2)).join('\n'), /^> Final audit round TASK at head\n  HASH/m);
  assert.ok(rows.slice(rules[0] + 1, rules.at(-2)).some(row => /^  with exactly one line Report-Task:/.test(row)));
  const s = narrow(t, 40, { wrapStyle: 'indent' });
  assertDispatched(s, s.run(), 1);
});

test('#1029 fix1 live narrow fixture drives the production Screen parser', () => {
  const fixture = path.join(fakeDir, 'live-narrow-box.txt');
  const probe = String.raw`
import ast, json, os, sys
source = open(sys.argv[1], encoding='utf-8').read().split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
tree = ast.parse(source)
stop = next(i for i, node in enumerate(tree.body) if isinstance(node, ast.Assign) and
            any(isinstance(t, ast.Name) and t.id == 'START' for t in node.targets))
scope = {}
exec(compile(ast.Module(body=tree.body[:stop], type_ignores=[]), sys.argv[1], 'exec'), scope)
raw = open(sys.argv[2], encoding='utf-8').read()
want = ('Final audit round TASK at head HASH : read and follow /SANITIZED/request.md '
        'with the file read tool (no shell commands). Write your report only to '
        '/SANITIZED/report.md, with exactly one line Report-Task: TASK-agy1.')
Screen = scope['Screen']
base = Screen(raw)
prefix = Screen(raw.replace('> Final audit', '> extra prefix\n> Final audit', 1))
broken = Screen(raw.replace('\n>\n────────────────', '\nx\n────────────────', 1))
print(json.dumps({'shown': base.shows(want), 'empty': base.has_box and base.readable and base.input == '',
                  'prefixShown': prefix.shows(want), 'brokenReadable': broken.readable}))
`;
  const r = spawnSync('python3', ['-c', probe, helper, fixture], {
    env: { ...env0, MADO_DISPATCH_DIR: here }, encoding: 'utf8', timeout: 10000,
  });
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(JSON.parse(r.stdout), { shown: true, empty: true, prefixShown: false, brokenReadable: false });
});

test('#1029 fix1 a preceding complete prompt row is part of the same maximal block', t => {
  for (const wrapStyle of ['glyph', 'indent']) {
    const s = narrow(t, 40, { wrapStyle, convMutate: 'prefixRow' });
    const r = s.run();
    assert.equal(r.status, 1, `${wrapStyle}\n${out(r)}`);
    assert.match(NOT_DONE.exec(r.stderr)?.[1] ?? '', CONV_RE, wrapStyle);
    assert.deepEqual(entersAfterPrompt(s), [['pane', 'send-keys', PANE, 'Enter']], wrapStyle);
    assert.equal(s.finalRecord().attempts[0].acked, false, wrapStyle);
  }
});

test('#1029 fix1 slow herdr in the /clear Enter guard cannot pass its deadline', t => {
  const s = scenario(t, { scenario: { slowClearGuardGet: 2 } });
  s.env.MADO_DISPATCH_CLEAR_SECS = '0.4';
  const r = s.run();
  assert.equal(r.status, 2, out(r));
  assert.match(r.stderr, /cannot clear the agy-auditor conversation/);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear']]);
  assert.equal(fs.existsSync(s.finalPath), false);
});

test('#1029 empty agy box without a marker can be cleared and dispatched', t => {
  const s = scenario(t, { scenario: { emptyNoMarker: true } });
  assertDispatched(s, s.run(), 1);
});

test('#1029 pre-wait pane read stays inside the acknowledgment deadline', t => {
  const s = scenario(t, { scenario: { slowSubmittedRead: 2 } });
  s.env.MADO_DISPATCH_START_SECS = '0.8';
  const start = performance.now();
  const r = s.run();
  const ms = performance.now() - start;
  assert.equal(r.status, 1, out(r));
  assert.ok(ms < 3500, `the 0.8s wait took ${Math.round(ms)}ms including setup`);
  assert.equal(s.finalRecord().attempts[0].acked, false);
});

test('#1019 W8 a `>` inside the prompt survives: only a row\'s leading glyph is dropped', t => {
  const s = scenario(t, { agyParent: 'a>b' });
  s.editPane(p => { p.cols = 40; });
  s.setScenario({ wrapStyle: 'glyph' });
  const prompt = promptFor(s, 1);
  assert.ok(prompt.includes('a>b'));
  assertDispatched(s, s.run(), 1);
  assert.ok(s.changing().some(a => a[1] === 'send-text' && a[3].includes('a>b')));
});

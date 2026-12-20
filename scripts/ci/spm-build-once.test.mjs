// #1157 option D: one SwiftPM job builds once, then runs MacUI (serial) and non-UI with --skip-build.
// WI-1..WI-3 test the helper (scripts/ci/spm-build-once.mjs); WI-4 tests the merged job's shape in ci.yml.
// Receipt lanes select one WI each with --test-name-pattern '^1157 WI-n '. No wall clock; seeded PRNG for properties.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  MACUI_SKIP, NONUI_SKIP, XunitFormatError, parseTestList, parseXunit, groupSlice, checkGroup, verdict,
} from './spm-build-once.mjs';
import { coverageAtomicSwiftArgs, coverageAtomicScratchPath } from './coverage-atomic.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const helper = fileURLToPath(new URL('./spm-build-once.mjs', import.meta.url));
const fixture = name => fileURLToPath(new URL(`./fixtures/spm-build-once/${name}`, import.meta.url));
const ids = cases => cases.map(c => c.id);

// mulberry32: small seeded PRNG so every property case is reproducible from its seed.
function prng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const pick = (r, list) => list[Math.floor(r() * list.length)];
const int = (r, lo, hi) => lo + Math.floor(r() * (hi - lo + 1));
const MODULES = ['MadoCoreTests', 'MadoApplicationTests', 'MadoInfrastructureTests', 'MadoMacUITests', 'MadoFooTests'];
function genName(r, extra = '') {
  const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_' + extra;
  let name = pick(r, ['a', 'b', 'c', 'p3', 'issue']);
  for (let i = int(r, 0, 8); i > 0; i--) name += pick(r, [...chars]);
  return name + pick(r, ['()', '(startingHolders:)', '(_:value:)', '()']);
}
function genId(r, extra = '', modules = MODULES) {
  const suites = [];
  for (let i = int(r, 0, 2); i > 0; i--) suites.push(pick(r, ['S', 'FooTests', 'Inner', 'P303Tests']));
  const module = pick(r, modules);
  const name = genName(r, extra);
  return suites.length ? `${module}.${suites.join('/')}/${name}` : `${module}.${name}`;
}
const escapeAttr = (r, text) => [...text].map(ch => {
  const named = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' }[ch];
  if (!named) return ch;
  return pick(r, [named, `&#${ch.charCodeAt(0)};`, `&#x${ch.charCodeAt(0).toString(16)};`]);
}).join('');
// Independent printer: ID -> <testcase>, by the classname mapping law.
function printXunit(r, list, skipped = () => false) {
  const body = list.map((id, index) => {
    const dot = id.indexOf('.');
    const module = id.slice(0, dot);
    const parts = id.slice(dot + 1).split('/');
    const name = parts.pop();
    const classname = [module, ...parts].join('.');
    const attrs = [`classname="${escapeAttr(r, classname)}"`, `name="${escapeAttr(r, name)}"`, `time="0.${index}"`];
    if (r() < 0.5) attrs.reverse();
    const open = `<testcase ${attrs.join(pick(r, [' ', '  ', '\n      ']))}`;
    if (skipped(index)) return `${open}>\n      <skipped />\n    </testcase>`;
    return pick(r, [`${open} />`, `${open}/>`, `${open}>\n      <failure message="x &lt;testcase&gt;"/>\n    </testcase>`]);
  });
  return `<?xml version="1.0" encoding="UTF-8"?>\n<testsuites>\n  <testsuite name="TestResults">\n    ${body.join(pick(r, ['\n    ', '', '\n\n']))}\n  </testsuite>\n</testsuites>\n`;
}
const NOISE = ['[0/1] Planning build', '[12/40] Compiling MadoCore ItemID.swift', 'Building for debugging...',
  'Build complete! (0.41s)', '', '   ', 'warning: MadoCoreTests.a() is deprecated'];

// ---------------------------------------------------------------------------------------------------------------
// WI-1 parsers

const EXCERPT_IDS = [
  'MadoApplicationTests.FolderOpenFirstByNameTests/cancelDuringReadingRejectsLateCompletion()',
  'MadoCoreTests.CanvasDecodePolicyTests/zoomSequenceNeedsOnlyPreviewAndOneDetailDecode()',
  'MadoInfrastructureTests.InspectorTransientPinOwnershipTests/issue194Fix1AcceptedInspectorPinAcquiresThenBalances(startingHolders:)',
  'MadoInfrastructureTests.measureRealPhotoDecodesAndConcurrency()',
  'MadoInfrastructureTests.p303UnopenableIndexCannotDeliverPixels()',
  'MadoMacUITests.AnnotationMarkedTextEscapeTests/issue692MarkedTextEscapeDropsTheCompositionNotTheText()',
  'MadoMacUITests.canvasViewClipsEnlargedImageToItsFrame()',
  'MadoMacUITests.page22SubfolderTilesFollowPinnedCSS()',
];
const EXCERPT_MACUI = EXCERPT_IDS.filter(id => id.startsWith('MadoMacUITests.'));
const EXCERPT_NONUI = EXCERPT_IDS.filter(id => !id.startsWith('MadoMacUITests.'));

test('1157 WI-1 parseTestList reads the real list excerpt exactly', () => {
  assert.deepEqual(parseTestList(readFileSync(fixture('list-excerpt.log'), 'utf8')), EXCERPT_IDS);
});

test('1157 WI-1 parseTestList boundaries: empty, noise only, one ID without newline, CRLF', () => {
  assert.deepEqual(parseTestList(''), []);
  assert.deepEqual(parseTestList('[0/1] Planning build\nBuilding for debugging...\nBuild complete! (0.41s)\n\n'), []);
  assert.deepEqual(parseTestList('MadoCoreTests.a()'), ['MadoCoreTests.a()']);
  assert.deepEqual(parseTestList('MadoCoreTests.a()\r\nMadoCoreTests.S/b()\r\n'), ['MadoCoreTests.a()', 'MadoCoreTests.S/b()']);
});

test('1157 WI-1 parseTestList never invents an ID from look-alike lines', () => {
  const text = 'warning: MadoCoreTests.a() is deprecated\nCompiling MadoKit Foo.swift\n[12/40] Compiling MadoCoreTests x.swift\n' +
    'error: no tests found\nMadoCoreTests.ok()\n';
  assert.deepEqual(parseTestList(text), ['MadoCoreTests.ok()']);
});

test('1157 WI-1 parseTestList keeps order and duplicates', () => {
  assert.deepEqual(parseTestList('M.b()\nM.a()\nM.b()\n'), ['M.b()', 'M.a()', 'M.b()']);
});

test('1157 WI-1 parseTestList round-trip and whole-line noise interleaving (property, 200 seeds)', () => {
  for (let seed = 0; seed < 200; seed++) {
    const r = prng(seed);
    const list = Array.from({ length: int(r, 0, 30) }, () => genId(r));
    if (list.length && r() < 0.3) list.push(pick(r, list));
    assert.deepEqual(parseTestList(list.join('\n')), list, `seed ${seed}`);
    const noisy = [];
    for (const id of list) {
      for (let k = int(r, 0, 2); k > 0; k--) noisy.push(pick(r, NOISE));
      noisy.push(id);
    }
    noisy.push(pick(r, NOISE));
    assert.deepEqual(parseTestList(noisy.join(r() < 0.5 ? '\n' : '\r\n')), list, `seed ${seed}: ${noisy.join('|')}`);
  }
});

test('1157 WI-1 parseXunit reads the real Swift Testing excerpt exactly, with the skipped flag', () => {
  const xml = readFileSync(fixture('xunit-dir-ok/xunit-swift-testing.xml'), 'utf8');
  const cases = parseXunit(xml);
  assert.deepEqual(cases, [
    { id: 'MadoInfrastructureTests.p303UnopenableIndexCannotDeliverPixels()', skipped: false },
    { id: 'MadoInfrastructureTests.InspectorTransientPinOwnershipTests/issue194Fix1AcceptedInspectorPinAcquiresThenBalances(startingHolders:)', skipped: false },
    { id: 'MadoInfrastructureTests.measureRealPhotoDecodesAndConcurrency()', skipped: true },
    { id: 'MadoApplicationTests.FolderOpenFirstByNameTests/cancelDuringReadingRejectsLateCompletion()', skipped: false },
    { id: 'MadoCoreTests.CanvasDecodePolicyTests/zoomSequenceNeedsOnlyPreviewAndOneDetailDecode()', skipped: false },
  ]);
  assert.equal(cases.length, xml.match(/<testcase\b/g).length);
  assert.deepEqual(parseXunit(readFileSync(fixture('xunit-dir-ok/xunit.xml'), 'utf8')), []);
});

test('1157 WI-1 parseXunit classname depth mapping', () => {
  const xml = '<testcase classname="M" name="a()"/><testcase classname="M.S" name="b()"/><testcase classname="M.S.T" name="c(x:)"/>';
  assert.deepEqual(ids(parseXunit(xml)), ['M.a()', 'M.S/b()', 'M.S/T/c(x:)']);
});

test('1157 WI-1 parseXunit empty document and with-children forms', () => {
  assert.deepEqual(parseXunit('<?xml version="1.0"?><testsuites><testsuite name="x" tests="0"></testsuite></testsuites>'), []);
  const xml = '<testcase classname="M" name="a()" time="0.1">\n  <skipped />\n</testcase><testcase name="b()" classname="M">' +
    '<failure message="boom &lt;testcase classname=&quot;X&quot; name=&quot;y()&quot;/&gt;"/></testcase><testcase classname="M" name="c()" time="0"/>';
  assert.deepEqual(parseXunit(xml), [{ id: 'M.a()', skipped: true }, { id: 'M.b()', skipped: false }, { id: 'M.c()', skipped: false }]);
});

test('1157 WI-1 parseXunit decodes named and numeric entities in both attributes', () => {
  const xml = '<testcase classname="M.S&amp;T" name="a(&quot;x&quot;,&apos;y&apos;,&lt;&gt;,&#39;,&#x41;)"/>';
  assert.deepEqual(ids(parseXunit(xml)), [`M.S&T/a("x",'y',<>,',A)`]);
});

test('1157 WI-1 parseXunit keeps duplicate testcases', () => {
  const xml = '<testcase classname="M" name="a()"/><testcase classname="M" name="a()"/><testcase classname="M" name="b()"/>';
  assert.deepEqual(ids(parseXunit(xml)), ['M.a()', 'M.a()', 'M.b()']);
});

test('1157 WI-1 parseXunit refuses a testcase without classname or name', () => {
  for (const [xml, message] of [
    ['<testcase name="a()"/>', 'testcase 1: missing classname'],
    ['<testcase classname="M" name="a()"/><testcase classname="M"/>', 'testcase 2: missing name'],
    ['<testcase classname="" name="a()"/>', 'testcase 1: missing classname'],
  ]) assert.throws(() => parseXunit(xml), { name: 'XunitFormatError', message }, xml);
  assert.ok(new XunitFormatError('x') instanceof Error);
});

test('1157 WI-1 parseXunit refuses a character reference outside Unicode as malformed, not a crash', () => {
  for (const [xml, message] of [
    ['<testcase classname="M" name="a(&#x110000;)"/>', 'testcase 1: invalid character reference &#x110000;'],
    ['<testcase classname="M" name="a()"/><testcase classname="M&#99999999;" name="b()"/>', 'testcase 2: invalid character reference &#99999999;'],
  ]) assert.throws(() => parseXunit(xml), { name: 'XunitFormatError', message }, xml);
});

test('1157 WI-1 check reports an out-of-range character reference as malformed xUnit (exit 2)', t => {
  const dir = mkdtempSync(join(tmpdir(), 'spm-build-once-entity-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  writeFileSync(join(dir, 'tests.txt'), 'MadoMacUITests.a()\n');
  writeFileSync(join(dir, 'xunit-swift-testing.xml'), '<testcase classname="MadoMacUITests" name="a(&#x110000;)"/>');
  const run = spawnSync(process.execPath, [helper, 'check', '--group', 'macui', '--list', join(dir, 'tests.txt'), '--xunit-dir', dir],
    { encoding: 'utf8' });
  assert.equal(run.status, 2, run.stderr);
  assert.equal(run.stderr.split('\n')[0],
    `spm-build-once: malformed xUnit in ${join(dir, 'xunit-swift-testing.xml')}: testcase 1: invalid character reference &#x110000;`);
});

test('1157 WI-1 parseXunit round-trip with an independent printer; both parsers agree (property, 200 seeds)', () => {
  for (let seed = 0; seed < 200; seed++) {
    const r = prng(seed);
    const list = Array.from({ length: int(r, 0, 25) }, () => genId(r, `&<>"'`));
    if (list.length && r() < 0.3) list.push(pick(r, list));
    const skippedAt = new Set(list.map((_, i) => i).filter(() => r() < 0.2));
    const xml = printXunit(r, list, i => skippedAt.has(i));
    const cases = parseXunit(xml);
    assert.deepEqual(ids(cases), list, `seed ${seed}\n${xml}`);
    assert.deepEqual(cases.map(c => c.skipped), list.map((_, i) => skippedAt.has(i)), `seed ${seed} skipped flags`);
    assert.deepEqual(parseTestList(list.join('\n')), ids(cases), `seed ${seed}: parsers disagree`);
  }
});

// ---------------------------------------------------------------------------------------------------------------
// WI-2 group logic

const workflowPath = process.env.SPM_BUILD_ONCE_WORKFLOW || fileURLToPath(new URL('../../.github/workflows/ci.yml', import.meta.url));
const readWorkflow = () => readFileSync(workflowPath, 'utf8');
const xcase = (id, skipped = false) => ({ id, skipped });

test('1157 WI-2 skip literals are byte-equal to the workflow --skip arguments', () => {
  assert.equal(MACUI_SKIP, '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.');
  assert.equal(NONUI_SKIP, 'MadoMacUITests\\.');
  const workflow = readWorkflow();
  assert.equal(workflow.split(`--skip '${MACUI_SKIP}'`).length - 1, 1, 'MacUI selection appears once');
  assert.equal(workflow.split(`--skip '${NONUI_SKIP}'`).length - 1, 1, 'non-UI selection appears once');
});

test('1157 WI-2 groupSlice on the real excerpt', () => {
  const list = parseTestList(readFileSync(fixture('list-excerpt.log'), 'utf8'));
  assert.deepEqual(groupSlice(list, 'macui'), EXCERPT_MACUI);
  assert.deepEqual(groupSlice(list, 'non-ui'), EXCERPT_NONUI);
});

test('1157 WI-2 groupSlice uses an unanchored search, like SwiftPM --skip', () => {
  const list = ['XMadoMacUITests.a()', 'MadoMacUITestsX.b()', 'MadoCoreTests.S/MadoMacUITests.c()', 'MadoFooTests.d()'];
  assert.deepEqual(groupSlice(list, 'non-ui'), ['MadoMacUITestsX.b()', 'MadoFooTests.d()']);
  assert.deepEqual(groupSlice(list, 'macui'), ['XMadoMacUITests.a()', 'MadoMacUITestsX.b()', 'MadoFooTests.d()']);
});

test('1157 WI-2 groupSlice applies a dispatch filter as an unanchored search and rejects an unknown group', () => {
  assert.deepEqual(groupSlice(EXCERPT_IDS, 'macui', 'Annotation|page22'), [EXCERPT_MACUI[0], EXCERPT_MACUI[2]]);
  assert.deepEqual(groupSlice(EXCERPT_IDS, 'non-ui', 'p303'), ['MadoInfrastructureTests.p303UnopenableIndexCannotDeliverPixels()']);
  assert.throws(() => groupSlice(['M.a()'], 'ui'), { message: 'unknown group "ui"' });
  assert.throws(() => groupSlice(['M.a()'], undefined), { message: 'unknown group undefined' });
});

test('1157 WI-2 partition conservation with today\'s skip semantics (property, 200 seeds)', () => {
  const modules = [...MODULES, 'XMadoMacUITests'];
  for (let seed = 0; seed < 200; seed++) {
    const r = prng(seed);
    const list = Array.from({ length: int(r, 0, 30) }, () => genId(r, '', modules));
    if (list.length && r() < 0.3) list.push(pick(r, list));
    const macui = groupSlice(list, 'macui');
    const nonUi = groupSlice(list, 'non-ui');
    const count = (xs, x) => xs.filter(y => y === x).length;
    for (const x of new Set(list)) {
      const inM = new RegExp(MACUI_SKIP).test(x), inN = new RegExp(NONUI_SKIP).test(x);
      assert.equal(count(macui, x), inM ? 0 : count(list, x), `seed ${seed} macui ${x}`);
      assert.equal(count(nonUi, x), inN ? 0 : count(list, x), `seed ${seed} non-ui ${x}`);
    }
    const subsequence = (sub, all) => { let i = 0; for (const x of all) if (x === sub[i]) i++; return i === sub.length; };
    assert.ok(subsequence(macui, list) && subsequence(nonUi, list), `seed ${seed} order kept`);
  }
});

test('1157 WI-2 checkGroup accepts an exact run per group in any order', () => {
  for (const [group, slice] of [['macui', EXCERPT_MACUI], ['non-ui', EXCERPT_NONUI]]) {
    const result = checkGroup({ listIds: EXCERPT_IDS, xunit: [...slice].reverse().map(id => xcase(id)), group });
    assert.deepEqual(result, { ok: true, reasons: [], listed: slice.length, ran: slice.length, skipped: 0 });
  }
});

test('1157 WI-2 checkGroup refusals, one row per named reason', () => {
  const a = 'MadoMacUITests.A/a()', b = 'MadoMacUITests.A/b()';
  const list = [a, b, 'MadoCoreTests.x()'];
  const rows = [
    [{ listIds: ['MadoCoreTests.x()'], xunit: [] }, ['empty slice']],
    [{ listIds: list, xunit: [] }, ['no testcases']],
    [{ listIds: list, xunit: [xcase(a, true), xcase(b, true)] }, ['no executed testcases']],
    [{ listIds: list, xunit: [xcase(a)] }, [`missing: ${b}`]],
    [{ listIds: list, xunit: [xcase(a), xcase(b), xcase('MadoCoreTests.x()')] }, ['unexpected: MadoCoreTests.x()']],
    [{ listIds: list, xunit: [xcase(a), xcase(a), xcase(b)] }, [`duplicate xUnit: ${a}`]],
  ];
  for (const [input, reasons] of rows) {
    const result = checkGroup({ ...input, group: 'macui' });
    assert.equal(result.ok, false, JSON.stringify(input));
    assert.deepEqual(result.reasons, reasons, JSON.stringify(input));
  }
  // One executed testcase among skipped ones is a run; its pass reports the skips.
  assert.deepEqual(checkGroup({ listIds: list, xunit: [xcase(a, true), xcase(b)], group: 'macui' }),
    { ok: true, reasons: [], listed: 2, ran: 2, skipped: 1 });
});

test('1157 WI-2 checkGroup lists many missing IDs sorted and capped', () => {
  const list = Array.from({ length: 30 }, (_, i) => `MadoCoreTests.t${String(29 - i).padStart(2, '0')}()`);
  const result = checkGroup({ listIds: list, xunit: [xcase(list[0])], group: 'non-ui' });
  const expected = list.slice(1).sort();
  assert.deepEqual(result.reasons, [`missing (29): ${expected.slice(0, 20).join(', ')}, … and 9 more`]);
});

test('1157 WI-2 checkGroup refuses duplicate list IDs in both modes', () => {
  const list = ['MadoMacUITests.a()', 'MadoMacUITests.a()'];
  for (const filter of [undefined, 'a']) {
    const result = checkGroup({ listIds: list, xunit: [xcase('MadoMacUITests.a()')], group: 'macui', filter });
    assert.equal(result.ok, false, String(filter));
    assert.ok(result.reasons.includes('duplicate list: MadoMacUITests.a()'), `${filter}: ${result.reasons}`);
  }
});

test('1157 WI-2 checkGroup filtered mode: subset and empty pass; unknown, outside-filter and duplicate refused', () => {
  const a = 'MadoMacUITests.A/a()', b = 'MadoMacUITests.B/x()';
  const list = [a, b, 'MadoCoreTests.x()'];
  const run = xunit => checkGroup({ listIds: list, xunit, group: 'macui', filter: 'A/' });
  assert.deepEqual(run([xcase(a)]), { ok: true, reasons: [], listed: 1, ran: 1, skipped: 0 });
  assert.deepEqual(run([]), { ok: true, reasons: [], listed: 1, ran: 0, skipped: 0 });
  assert.deepEqual(run([xcase('MadoCoreTests.x()')]).reasons, ['unexpected: MadoCoreTests.x()']);
  assert.deepEqual(run([xcase(b)]).reasons, [`unexpected: ${b}`]);
  assert.deepEqual(run([xcase(a), xcase(a)]).reasons, [`duplicate xUnit: ${a}`]);
});

test('1157 WI-2 unfiltered strictness: every single mutation refused, every permutation accepted (property, 200 seeds)', () => {
  for (let seed = 0; seed < 200; seed++) {
    const r = prng(seed);
    const list = [...new Set(Array.from({ length: int(r, 2, 40) }, () => genId(r, '', MODULES.slice(0, 4))))];
    const group = pick(r, ['macui', 'non-ui']);
    const slice = groupSlice(list, group);
    if (!slice.length) continue;
    const perm = [...slice].sort(() => r() - 0.5);
    assert.equal(checkGroup({ listIds: list, xunit: perm.map(id => xcase(id)), group }).ok, true, `seed ${seed} permutation`);
    const other = groupSlice(list, group === 'macui' ? 'non-ui' : 'macui');
    const i = int(r, 0, perm.length - 1);
    const mutants = [
      [perm.filter((_, k) => k !== i), perm[i]],
      [[...perm, perm[i]], perm[i]],
      [[...perm, other[0] ?? `${group === 'macui' ? 'MadoCoreTests' : 'MadoMacUITests'}.zz()`], other[0] ?? 'zz()'],
      [perm.map((id, k) => (k === i ? id.replace(/\([^)]*\)$/, '(x:)') : id)), perm[i].replace(/\([^)]*\)$/, '(x:)')],
    ];
    for (const [xunit, named] of mutants) {
      if (xunit.length === slice.length && xunit.every((id, k) => id === perm[k])) continue;
      if (!xunit.length) continue; // an empty run is refused as exactly "no testcases" (the refusal-row case)
      const result = checkGroup({ listIds: list, xunit: xunit.map(id => xcase(id)), group });
      assert.equal(result.ok, false, `seed ${seed} mutant naming ${named}`);
      assert.ok(result.reasons.join('\n').includes(named), `seed ${seed}: ${result.reasons} should name ${named}`);
    }
  }
});

test('1157 WI-2 filtered mode is monotone: subsets accepted, foreign supersets refused (property, 200 seeds)', () => {
  for (let seed = 0; seed < 200; seed++) {
    const r = prng(seed);
    const list = [...new Set(Array.from({ length: int(r, 1, 30) }, () => genId(r, '', MODULES.slice(0, 4))))];
    const group = pick(r, ['macui', 'non-ui']);
    const filter = pick(r, ['FooTests', 'S/', 'issue', 'p3', 'Inner']);
    const slice = groupSlice(list, group, filter);
    const subset = slice.filter(() => r() < 0.6);
    assert.equal(checkGroup({ listIds: list, xunit: subset.map(id => xcase(id)), group, filter }).ok, true, `seed ${seed}`);
    const foreign = list.find(id => !slice.includes(id)) ?? 'MadoFooTests.nowhere()';
    const result = checkGroup({ listIds: list, xunit: [...subset, foreign].map(id => xcase(id)), group, filter });
    assert.equal(result.ok, false, `seed ${seed} foreign ${foreign}`);
    assert.ok(result.reasons.join('\n').includes(foreign), `seed ${seed}`);
  }
});

const OUTCOMES = ['success', 'failure', 'cancelled', 'skipped', ''];
const summaryOf = ([a, b, c, d]) => `MacUI tests: ${a || '(none)'}; MacUI check: ${b || '(none)'}; ` +
  `non-UI tests: ${c || '(none)'}; non-UI check: ${d || '(none)'}`;

test('1157 WI-2 verdict exhaustive over {success,failure,cancelled,skipped,\'\'}^4', () => {
  for (const a of OUTCOMES) for (const b of OUTCOMES) for (const c of OUTCOMES) for (const d of OUTCOMES) {
    const result = verdict({ macui: a, macuiCheck: b, nonUi: c, nonUiCheck: d });
    assert.deepEqual(result, { ok: [a, b, c, d].every(v => v === 'success'), summary: summaryOf([a, b, c, d]) });
  }
  assert.deepEqual(verdict({}), { ok: false, summary: summaryOf(['', '', '', '']) });
});

test('1157 WI-2 verdict names both results when MacUI fails and non-UI passes', () => {
  assert.deepEqual(verdict({ macui: 'failure', macuiCheck: 'skipped', nonUi: 'success', nonUiCheck: 'success' }), {
    ok: false, summary: 'MacUI tests: failure; MacUI check: skipped; non-UI tests: success; non-UI check: success' });
});

// ---------------------------------------------------------------------------------------------------------------
// WI-3 CLI

function tmp(t, prefix) {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}
const cli = (args, { cwd = root, env = { PATH: process.env.PATH } } = {}) =>
  spawnSync(process.execPath, [helper, ...args], { cwd, env, encoding: 'utf8' });
function groupDirs(t, { macui = EXCERPT_MACUI, nonUi = EXCERPT_NONUI, extra = {} } = {}) {
  const dir = tmp(t, 'spm-build-once-');
  writeFileSync(join(dir, 'tests.txt'), readFileSync(fixture('list-excerpt.log')));
  for (const [name, list] of [['macui', macui], ['non-ui', nonUi]]) {
    mkdirSync(join(dir, name));
    writeFileSync(join(dir, name, 'xunit-swift-testing.xml'), printXunit(prng(7), list));
    writeFileSync(join(dir, name, 'test.log'), 'MadoCoreTests.notAnXunitFile()\n');
  }
  for (const [file, text] of Object.entries(extra)) writeFileSync(join(dir, file), text);
  return dir;
}
const check = (dir, group, more = []) => cli(['check', '--group', group, '--list', join(dir, 'tests.txt'),
  '--xunit-dir', join(dir, group), ...more]);

test('1157 WI-3 check passes on real-shape files for each group', t => {
  const dir = groupDirs(t);
  const macui = check(dir, 'macui');
  assert.equal(macui.status, 0, macui.stderr);
  assert.equal(macui.stdout, 'macui: 3 of 3 listed tests ran\n');
  const nonUi = check(dir, 'non-ui');
  assert.equal(nonUi.status, 0, nonUi.stderr);
  assert.equal(nonUi.stdout, 'non-ui: 5 of 5 listed tests ran\n');
});

test('1157 WI-3 check refuses a partial run with exit 1 and names the missing ID', t => {
  const dir = groupDirs(t, { nonUi: EXCERPT_NONUI.filter(id => !id.includes('p303')) });
  const run = check(dir, 'non-ui');
  assert.equal(run.status, 1);
  assert.equal(run.stdout, '');
  assert.equal(run.stderr, 'non-ui: positive-execution check FAILED (4 of 5 listed tests in the xUnit results)\n' +
    '  missing: MadoInfrastructureTests.p303UnopenableIndexCannotDeliverPixels()\n');
});

test('1157 WI-3 each group is checked against its own directory only (cross-product)', t => {
  for (const [emptyGroup, fullGroup] of [['macui', 'non-ui'], ['non-ui', 'macui']]) {
    const dir = groupDirs(t, emptyGroup === 'macui' ? { macui: [] } : { nonUi: [] });
    const empty = check(dir, emptyGroup);
    assert.equal(empty.status, 1, `${emptyGroup} empty`);
    assert.match(empty.stderr, /^ {2}no testcases$/m);
    const full = check(dir, fullGroup);
    assert.equal(full.status, 0, full.stderr);
    assert.match(full.stdout, new RegExp(`^${fullGroup}: \\d+ of \\d+ listed tests ran\\n$`));
  }
});

test('1157 WI-3 check refuses an all-skipped run and reports skips on a pass', t => {
  const dir = groupDirs(t);
  writeFileSync(join(dir, 'macui', 'xunit-swift-testing.xml'), printXunit(prng(3), EXCERPT_MACUI, () => true));
  const allSkipped = check(dir, 'macui');
  assert.equal(allSkipped.status, 1);
  assert.match(allSkipped.stderr, /^ {2}no executed testcases$/m);
  writeFileSync(join(dir, 'macui', 'xunit-swift-testing.xml'), printXunit(prng(3), EXCERPT_MACUI, i => i === 0));
  const oneSkipped = check(dir, 'macui');
  assert.equal(oneSkipped.status, 0, oneSkipped.stderr);
  assert.equal(oneSkipped.stdout, 'macui: 3 of 3 listed tests ran (1 skipped)\n');
});

test('1157 WI-3 check unions every xunit*.xml in the dir and ignores other files', t => {
  const dir = groupDirs(t);
  const d = join(dir, 'macui');
  writeFileSync(join(d, 'xunit.xml'), printXunit(prng(1), EXCERPT_MACUI.slice(0, 1)));
  writeFileSync(join(d, 'xunit-swift-testing.xml'), printXunit(prng(2), EXCERPT_MACUI.slice(1)));
  writeFileSync(join(d, 'other.xml'), printXunit(prng(3), ['MadoCoreTests.foreign()']));
  writeFileSync(join(d, 'notes-xunit.txt'), printXunit(prng(4), ['MadoCoreTests.foreign()']));
  assert.equal(check(dir, 'macui').status, 0);
  rmSync(join(d, 'xunit.xml'));
  const missing = check(dir, 'macui');
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /missing: MadoMacUITests\.AnnotationMarkedTextEscapeTests/);
  writeFileSync(join(d, 'xunit.xml'), printXunit(prng(1), EXCERPT_MACUI.slice(0, 1)));
  writeFileSync(join(d, 'xunit-extra.xml'), printXunit(prng(3), ['MadoCoreTests.foreign()']));
  const unexpected = check(dir, 'macui');
  assert.equal(unexpected.status, 1);
  assert.match(unexpected.stderr, /unexpected: MadoCoreTests\.foreign\(\)/);
});

test('1157 WI-3 usage errors exit 2 with the helper\'s own text', t => {
  const dir = groupDirs(t);
  const list = join(dir, 'tests.txt'), xd = join(dir, 'macui');
  const rows = [
    [['check', '--bogus', 'x'], /unknown option --bogus/],
    [['check', '--group', 'macui', '--xunit-dir', xd], /missing --list/],
    [['check', '--group', 'macui', '--list', list], /missing --xunit-dir/],
    [['check', '--list', list, '--xunit-dir', xd], /missing --group/],
    [['check', '--group', 'ui', '--list', list, '--xunit-dir', xd], /unknown group "ui"/],
    [['check', '--group', 'macui', '--list', list, '--xunit-dir', xd, '--filter', ''], /empty --filter/],
    [['check', '--group', 'macui', '--list', list, '--xunit-dir', xd, '--filter', '('], /invalid --filter regex/],
    [['check', '--group', 'macui', '--group', 'non-ui', '--list', list, '--xunit-dir', xd], /duplicate option --group/],
    [['check', '--group'], /--group needs a value/],
    [['nonsense'], /usage: spm-build-once\.mjs/],
    [[], /usage: spm-build-once\.mjs/],
  ];
  for (const [args, message] of rows) {
    const run = cli(args);
    assert.equal(run.status, 2, `${args.join(' ')}: ${run.stdout}${run.stderr}`);
    assert.match(run.stderr, message, args.join(' '));
    assert.equal(run.stdout, '', args.join(' '));
  }
});

test('1157 WI-3 check IO errors exit 2 with the helper\'s own text', t => {
  const dir = groupDirs(t);
  const list = join(dir, 'tests.txt');
  const nothing = join(dir, 'no-such');
  mkdirSync(join(dir, 'empty'));
  mkdirSync(join(dir, 'bad'));
  writeFileSync(join(dir, 'bad', 'xunit-swift-testing.xml'), '<testcase name="a()"/>');
  const rows = [
    [['--list', nothing, '--xunit-dir', join(dir, 'macui')], `cannot read --list ${nothing}`],
    [['--list', list, '--xunit-dir', nothing], `cannot read --xunit-dir ${nothing}`],
    [['--list', list, '--xunit-dir', join(dir, 'empty')], `no xunit*.xml in ${join(dir, 'empty')}`],
    [['--list', list, '--xunit-dir', join(dir, 'bad')], `malformed xUnit in ${join(dir, 'bad', 'xunit-swift-testing.xml')}: testcase 1: missing classname`],
  ];
  for (const [args, message] of rows) {
    const run = cli(['check', '--group', 'macui', ...args]);
    assert.equal(run.status, 2, message);
    assert.equal(run.stderr.split('\n')[0], `spm-build-once: ${message}`);
  }
});

test('1157 WI-3 check with --filter accepts a filtered subset and an empty filtered run', t => {
  const dir = groupDirs(t, { macui: [EXCERPT_MACUI[0]] });
  const subset = check(dir, 'macui', ['--filter', 'Annotation']);
  assert.equal(subset.status, 0, subset.stderr);
  assert.equal(subset.stdout, 'macui: 1 of 1 filtered tests ran (filter Annotation)\n');
  writeFileSync(join(dir, 'macui', 'xunit-swift-testing.xml'), printXunit(prng(5), []));
  assert.equal(check(dir, 'macui', ['--filter', 'Annotation']).status, 0);
  writeFileSync(join(dir, 'macui', 'xunit-swift-testing.xml'), printXunit(prng(5), [EXCERPT_MACUI[1]]));
  const outside = check(dir, 'macui', ['--filter', 'Annotation']);
  assert.equal(outside.status, 1);
  assert.match(outside.stderr, /unexpected: MadoMacUITests\.canvasViewClipsEnlargedImageToItsFrame\(\)/);
});

test('1157 WI-3 verdict subcommand reads the four env vars; missing or empty means not success', () => {
  const all = { MACUI_TEST: 'success', MACUI_CHECK: 'success', NONUI_TEST: 'success', NONUI_CHECK: 'success' };
  const ok = cli(['verdict'], { env: { PATH: process.env.PATH, ...all } });
  assert.equal(ok.status, 0);
  assert.equal(ok.stdout, `${summaryOf(['success', 'success', 'success', 'success'])}\n`);
  for (const key of Object.keys(all)) {
    for (const env of [Object.fromEntries(Object.entries(all).filter(([k]) => k !== key)), { ...all, [key]: '' }]) {
      const run = cli(['verdict'], { env: { PATH: process.env.PATH, ...env } });
      assert.equal(run.status, 1, key);
      const values = Object.keys(all).map(k => env[k] ?? '');
      assert.equal(run.stdout, `${summaryOf(values)}\n`, key);
      assert.equal(run.stderr, 'spm-build-once: package tests FAILED: MacUI and non-UI must both run, pass and pass their execution check\n');
    }
  }
});

test('1157 WI-3 CLI is deterministic across runs and xUnit order', t => {
  const r = prng(11);
  const list = [...EXCERPT_MACUI, 'MadoMacUITests.Z/z()'];
  const dir = groupDirs(t, { macui: [list[2], 'MadoMacUITests.foreign()', 'MadoMacUITests.Aforeign()'] });
  writeFileSync(join(dir, 'tests.txt'), [...EXCERPT_NONUI, ...list].join('\n'));
  const runs = [0, 1, 2].map(() => check(dir, 'macui'));
  writeFileSync(join(dir, 'macui', 'xunit-swift-testing.xml'),
    printXunit(r, ['MadoMacUITests.Aforeign()', list[2], 'MadoMacUITests.foreign()']));
  runs.push(check(dir, 'macui'));
  const shape = run => ({ status: run.status, stdout: run.stdout, stderr: run.stderr });
  for (const run of runs.slice(1)) assert.deepEqual(shape(run), shape(runs[0]));
  assert.equal(runs[0].status, 1);
  assert.match(runs[0].stderr, /missing \(3\): MadoMacUITests\.AnnotationMarkedTextEscapeTests\/[^,]+, MadoMacUITests\.Z\/z\(\), MadoMacUITests\.canvasView/);
});

// ---------------------------------------------------------------------------------------------------------------
// WI-4 merged workflow job (fenced: RED against today's ci.yml until the patch lands; SPM_BUILD_ONCE_WORKFLOW
// points these cases at a patched copy)

const jobOf = (workflow, id) => workflow.match(new RegExp(`^  ${id}:\\n([\\s\\S]*?)(?=^  [a-z][a-z0-9-]*:\\n|(?![\\s\\S]))`, 'm'))?.[1] ?? '';
const stepsOf = body => body.split(/^      - name: /m).slice(1).map(text => ({ name: text.split('\n')[0], text }));
const stepNamed = (body, name) => {
  const found = stepsOf(body).filter(step => step.name === name);
  assert.equal(found.length, 1, `exactly one step ${name}`);
  return found[0].text;
};
const ifOf = text => text.match(/^        if: (.+)$/m)?.[1];
const runOf = text => {
  const block = text.match(/^        run: (?:\||>-)\n((?:^          .*\n|^\n)+)/m);
  if (block) return text.match(/^        run: >-/m) ? block[1].trim().split(/\n\s*/).join(' ') : block[1].replace(/^ {10}/gm, '');
  return text.match(/^        run: (.+)$/m)?.[1];
};
const envOf = text => Object.fromEntries([...(text.match(/^        env:\n((?:^          .*\n)+)/m)?.[1] ?? '')
  .matchAll(/^          ([A-Z_]+): (.*)$/gm)].map(m => [m[1], m[2]]));
const pkg = () => jobOf(readWorkflow(), 'package-tests');
const COVERAGE_FLAGS = `--enable-code-coverage ${coverageAtomicSwiftArgs.join(' ')} -Xswiftc -enable-incremental-file-hashing`;
const PACKAGE = `--package-path Packages/MadoKit --scratch-path ${coverageAtomicScratchPath}`;
const SOFT = "${{ env.COVERAGE_ENFORCE != 'true' }}";
const AFTER_BUILD = "${{ !cancelled() && steps.build.outcome == 'success' }}";
// Review Low-3: the second group (MacUI, owner 2026-12-19: non-UI first) waits for its own profile clear, so non-UI's
// profiles can never merge into MacUI coverage.
const AFTER_CLEAR = "${{ !cancelled() && steps.clear-macui.outcome == 'success' }}";
const STEP_ORDER = [
  'Checkout', 'Record job start', 'Set up Xcode', 'Verify coverage atomic instrumentation', 'SwiftPM cache key',
  'Restore SwiftPM build', 'Report SwiftPM cache restore', 'Build package tests', 'List package tests',
  'Clear stale coverage profile (non-UI)', 'Record non-UI coverage test start',
  'Swift Testing (Core, Application, Infrastructure)', 'Export non-UI Package coverage',
  'Clear stale coverage profile (MacUI)', 'Record MacUI coverage test start', 'Swift Testing (MacUI, serial)',
  'Export MacUI Package coverage', 'Check MacUI execution',
  'Check non-UI execution', 'Upload MacUI Package coverage', 'Upload non-UI Package coverage', 'Upload build logs',
  'Upload MacUI test logs', 'Upload non-UI test logs', 'Package test results', 'Save SwiftPM build',
];

test('1157 WI-4 one job package-tests named Package tests; the MacUI job is gone; steps in order', () => {
  const workflow = readWorkflow();
  const body = pkg();
  assert.match(body, /^    name: Package tests$/m);
  assert.match(body, /^    needs: changes$/m);
  assert.match(body, /^    if: needs\.changes\.outputs\.native == 'true'$/m);
  assert.match(body, /^    runs-on: macos-26$/m);
  assert.match(body, /^    timeout-minutes: 30$/m);
  assert.doesNotMatch(workflow, /^  package-macui-tests:$/m);
  assert.doesNotMatch(workflow, /needs\.package-macui-tests|needs: \[[^\]]*package-macui-tests/);
  assert.deepEqual(stepsOf(body).map(step => step.name), STEP_ORDER);
  assert.equal(stepsOf(body).filter(step => /^        id: /m.test(step.text)).map(step => step.text.match(/^        id: (.+)$/m)[1]).join(' '),
    'spm-key spm-restore build list nonui export-nonui clear-macui macui export-macui check-macui check-nonui');
});

test('1157 WI-4 one cold build; both groups --skip-build with the build\'s flags; MacUI serial; today\'s selection', () => {
  const body = pkg();
  const watchdog = out => `node scripts/ci/test-watchdog.mjs --out ${out} --timeout-seconds 1500 --deadline-epoch $((JOB_STARTED + 1560)) --`;
  assert.equal(runOf(stepNamed(body, 'Build package tests')),
    `${watchdog('ci-logs/package-build/build')} swift build --build-tests ${PACKAGE} ${COVERAGE_FLAGS}`);
  assert.equal(runOf(stepNamed(body, 'List package tests')),
    `${watchdog('ci-logs/package-build/list')} sh -c 'swift test list --skip-build ${PACKAGE} > ci-logs/package-build/tests.txt'`);
  assert.equal(runOf(stepNamed(body, 'Swift Testing (MacUI, serial)')),
    `${watchdog('ci-logs/package-macui-tests')} swift test --skip-build ${PACKAGE} ${COVERAGE_FLAGS} --no-parallel ` +
    `--skip '${MACUI_SKIP}' --xunit-output ci-logs/package-macui-tests/xunit.xml \${SWIFT_FILTER:+--filter "$SWIFT_FILTER"}`);
  assert.equal(runOf(stepNamed(body, 'Swift Testing (Core, Application, Infrastructure)')),
    `${watchdog('ci-logs/package-tests')} swift test --skip-build ${PACKAGE} ${COVERAGE_FLAGS} ` +
    `--skip '${NONUI_SKIP}' --xunit-output ci-logs/package-tests/xunit.xml \${SWIFT_FILTER:+--filter "$SWIFT_FILTER"}`);
  assert.equal(body.match(/swift build/g).length, 1, 'one build');
  assert.equal(body.match(/swift test /g).length, 3, 'list plus two group runs');
  assert.equal(body.match(/swift test (?!list )--skip-build/g).length, 2);
  assert.equal(body.match(/--no-parallel/g).length, 1, 'only MacUI is serial');
  assert.equal(readWorkflow().match(/node scripts\/ci\/coverage-atomic-verify\.mjs/g).length, 1, 'one compiler probe');
});

test('1157 WI-4 step guards: MacUI runs after a non-UI failure; checks follow their group; results always', () => {
  const body = pkg();
  const expected = {
    // Review Medium-2: non-UI needs only the build; a failed list step costs the execution checks, not the non-UI run.
    'Build package tests': undefined, 'List package tests': undefined, 'Clear stale coverage profile (non-UI)': AFTER_BUILD,
    'Record non-UI coverage test start': AFTER_BUILD, 'Swift Testing (Core, Application, Infrastructure)': AFTER_BUILD,
    'Export non-UI Package coverage': "${{ !cancelled() && steps.nonui.outcome == 'success' }}",
    'Clear stale coverage profile (MacUI)': AFTER_BUILD, 'Record MacUI coverage test start': AFTER_CLEAR,
    'Swift Testing (MacUI, serial)': AFTER_CLEAR,
    'Export MacUI Package coverage': "${{ !cancelled() && steps.macui.outcome == 'success' }}",
    'Check MacUI execution': "${{ !cancelled() && steps.macui.outcome == 'success' && steps.list.outcome == 'success' }}",
    'Check non-UI execution': "${{ !cancelled() && steps.nonui.outcome == 'success' && steps.list.outcome == 'success' }}",
    'Upload MacUI Package coverage': "${{ !cancelled() && steps.export-macui.outcome == 'success' }}",
    'Upload non-UI Package coverage': "${{ !cancelled() && steps.export-nonui.outcome == 'success' }}",
    'Upload build logs': 'always()', 'Upload MacUI test logs': 'always()', 'Upload non-UI test logs': 'always()',
    'Package test results': 'always()',
  };
  for (const [name, condition] of Object.entries(expected)) assert.equal(ifOf(stepNamed(body, name)), condition, name);
  assert.match(ifOf(stepNamed(body, 'Save SwiftPM build')), /^success\(\) && /);
  const soft = stepsOf(body).filter(step => /continue-on-error:/.test(step.text))
    .map(step => [step.name, step.text.match(/^        continue-on-error: (.+)$/m)?.[1]]);
  assert.deepEqual(soft, [['Upload MacUI Package coverage', SOFT], ['Upload non-UI Package coverage', SOFT]]);
});

function runStep(t, text, env, cwd = root) {
  const summary = join(tmp(t, 'spm-summary-'), 'summary.md');
  writeFileSync(summary, '');
  const run = spawnSync('bash', ['--noprofile', '--norc', '-eo', 'pipefail', '-c', runOf(text)],
    { cwd, env: { PATH: process.env.PATH, GITHUB_STEP_SUMMARY: summary, ...env }, encoding: 'utf8' });
  return { ...run, summary: readFileSync(summary, 'utf8') };
}

test('1157 WI-4 Package test results, executed under the hosted shell, fails and names both groups (seeded 40 + all-success)', t => {
  const text = stepNamed(pkg(), 'Package test results');
  assert.deepEqual(envOf(text), {
    MACUI_TEST: '${{ steps.macui.outcome }}', MACUI_CHECK: '${{ steps.check-macui.outcome }}',
    NONUI_TEST: '${{ steps.nonui.outcome }}', NONUI_CHECK: '${{ steps.check-nonui.outcome }}' });
  const r = prng(1157);
  const combos = [['success', 'success', 'success', 'success'], ['failure', 'skipped', 'success', 'success'],
    ['success', 'success', 'failure', 'skipped'], ['success', 'failure', 'success', 'success'],
    ...Array.from({ length: 40 }, () => Array.from({ length: 4 }, () => pick(r, OUTCOMES)))];
  for (const values of combos) {
    const [MACUI_TEST, MACUI_CHECK, NONUI_TEST, NONUI_CHECK] = values;
    const run = runStep(t, text, { MACUI_TEST, MACUI_CHECK, NONUI_TEST, NONUI_CHECK });
    assert.equal(run.status, values.every(v => v === 'success') ? 0 : 1, values.join(','));
    assert.ok(run.stdout.includes(summaryOf(values)), `${values}: ${run.stdout}`);
    assert.ok(run.summary.includes(summaryOf(values)), `${values}: step summary ${run.summary}`);
  }
});

test('1157 WI-4 Check steps read the list file and their own group directory, with the dispatch filter', t => {
  const body = pkg();
  const dispatch = '${{ inputs.swift_filter }}';
  for (const name of ['Swift Testing (MacUI, serial)', 'Swift Testing (Core, Application, Infrastructure)', 'Check MacUI execution', 'Check non-UI execution'])
    assert.deepEqual(envOf(stepNamed(body, name)), { SWIFT_FILTER: dispatch }, name);
  const work = tmp(t, 'spm-check-step-');
  mkdirSync(join(work, 'ci-logs/package-build'), { recursive: true });
  writeFileSync(join(work, 'ci-logs/package-build/tests.txt'), readFileSync(fixture('list-excerpt.log')));
  mkdirSync(join(work, 'scripts/ci'), { recursive: true });
  writeFileSync(join(work, 'scripts/ci/spm-build-once.mjs'), readFileSync(helper));
  const write = (dir, list) => {
    mkdirSync(join(work, dir), { recursive: true });
    writeFileSync(join(work, dir, 'xunit-swift-testing.xml'), printXunit(prng(9), list));
  };
  const macuiStep = stepNamed(body, 'Check MacUI execution'), nonUiStep = stepNamed(body, 'Check non-UI execution');
  for (const [macui, nonUi, expectMacui, expectNonUi] of [
    [EXCERPT_MACUI, EXCERPT_NONUI, 0, 0], [[], EXCERPT_NONUI, 1, 0], [EXCERPT_MACUI, [], 0, 1]]) {
    write('ci-logs/package-macui-tests', macui);
    write('ci-logs/package-tests', nonUi);
    const m = runStep(t, macuiStep, {}, work), n = runStep(t, nonUiStep, {}, work);
    assert.equal(m.status, expectMacui, `macui ${macui.length}/${nonUi.length}: ${m.stdout}${m.stderr}`);
    assert.equal(n.status, expectNonUi, `non-ui ${macui.length}/${nonUi.length}: ${n.stdout}${n.stderr}`);
    if (!expectMacui) assert.match(m.stdout, /^macui: 3 of 3 listed tests ran$/m);
    if (!expectNonUi) assert.match(n.stdout, /^non-ui: 5 of 5 listed tests ran$/m);
  }
  write('ci-logs/package-macui-tests', []);
  assert.equal(runStep(t, macuiStep, { SWIFT_FILTER: 'Annotation' }, work).status, 0, 'filtered empty run is diagnostic');
});

test('1157 WI-4 coverage exports and uploads keep their shard, position and artefact', () => {
  const body = pkg();
  const exportRun = shard => `node scripts/ci/package-coverage-export.mjs --shard ${shard} --out ci-coverage/${shard} ` +
    `--commit "\${{ github.sha }}" --run-id "\${{ github.run_id }}" --attempt "\${{ github.run_attempt }}" ` +
    `--not-before "$${shard === 'macui' ? 'MACUI' : 'NONUI'}_COVERAGE_STARTED"`;
  assert.equal(runOf(stepNamed(body, 'Export MacUI Package coverage')), exportRun('macui'));
  assert.equal(runOf(stepNamed(body, 'Export non-UI Package coverage')), exportRun('non-ui'));
  assert.equal(runOf(stepNamed(body, 'Record MacUI coverage test start')), 'echo "MACUI_COVERAGE_STARTED=$(date +%s)" >> "$GITHUB_ENV"');
  assert.equal(runOf(stepNamed(body, 'Record non-UI coverage test start')), 'echo "NONUI_COVERAGE_STARTED=$(date +%s)" >> "$GITHUB_ENV"');
  for (const [name, shard] of [['Upload MacUI Package coverage', 'macui'], ['Upload non-UI Package coverage', 'non-ui']]) {
    const text = stepNamed(body, name);
    assert.match(text, /uses: actions\/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02 # v4\.6\.2/);
    assert.match(text, new RegExp(`^          name: package-coverage-${shard}$`, 'm'));
    assert.match(text, new RegExp(`^          path: \\|\\n            ci-coverage/${shard}/coverage\\.lcov\\n            ci-coverage/${shard}/metadata\\.json$`, 'm'));
    assert.match(text, /^          if-no-files-found: error$/m);
  }
  for (const [name, artefact, path] of [['Upload build logs', 'package-build-logs', 'ci-logs/package-build'],
    ['Upload MacUI test logs', 'package-macui-tests-logs', 'ci-logs/package-macui-tests'],
    ['Upload non-UI test logs', 'package-tests-logs', 'ci-logs/package-tests']]) {
    const text = stepNamed(body, name);
    assert.match(text, new RegExp(`^          name: ${artefact}\\n          path: ${path}\\n          if-no-files-found: warn$`, 'm'), name);
  }
  const names = stepsOf(body).map(step => step.name);
  assert.ok(names.indexOf('Export non-UI Package coverage') < names.indexOf('Clear stale coverage profile (MacUI)'));
  assert.ok(names.indexOf('Clear stale coverage profile (MacUI)') < names.indexOf('Swift Testing (MacUI, serial)'));
  assert.equal([...body.matchAll(/--timeout-seconds (\d+)/g)].map(m => m[1]).join(), '1500,1500,1500,1500');
  assert.equal([...body.matchAll(/--deadline-epoch (\S+)/g)].map(m => m[1]).join(), Array(4).fill('$((JOB_STARTED').join());
});

test('1157 WI-4 both clear steps run the real clear script and remove non-UI profiles before MacUI', t => {
  const body = pkg();
  for (const name of ['Clear stale coverage profile (MacUI)', 'Clear stale coverage profile (non-UI)'])
    assert.equal(runOf(stepNamed(body, name)), 'node scripts/ci/package-coverage-clear.mjs', name);
  const work = tmp(t, 'spm-clear-');
  const codecov = join(work, coverageAtomicScratchPath, 'arm64-apple-macosx/debug/codecov');
  mkdirSync(codecov, { recursive: true });
  mkdirSync(join(work, 'scripts/ci'), { recursive: true });
  for (const file of ['package-coverage-clear.mjs', 'coverage-atomic.mjs'])
    writeFileSync(join(work, 'scripts/ci', file), readFileSync(fileURLToPath(new URL(`./${file}`, import.meta.url))));
  writeFileSync(join(codecov, 'Swift Testing123.profraw'), 'x');
  writeFileSync(join(codecov, 'default.profdata'), 'x');
  writeFileSync(join(codecov, 'keep.json'), '{}');
  const run = runStep(t, stepNamed(body, 'Clear stale coverage profile (MacUI)'), {}, work);
  assert.equal(run.status, 0, run.stderr);
  assert.equal(existsSync(join(codecov, 'Swift Testing123.profraw')), false);
  assert.equal(existsSync(join(codecov, 'default.profdata')), false);
  assert.equal(existsSync(join(codecov, 'keep.json')), true);
});

test('1157 WI-4 dependants: coverage and Walking skeleton need the merged job; MACUI mirrors it; design-check runs these tests', () => {
  const workflow = readWorkflow();
  assert.match(jobOf(workflow, 'package-coverage'), /^    needs: \[changes, package-tests\]$/m);
  const skeleton = jobOf(workflow, 'walking-skeleton');
  // #1149 (merged as fbb2ed9) added the required Agent skill tests job to these needs; it stays.
  assert.match(skeleton, /^    needs: \[changes, ledger-check, agents-tests, package-tests, package-coverage, app-tests\]$/m);
  const env = envOf(stepNamed(skeleton, 'Require the ledger check, package tests and App tests'));
  assert.equal(env.PACKAGE, '${{ needs.package-tests.result }}');
  assert.equal(env.MACUI, '${{ needs.package-tests.result }}', 'an old trusted base still reads MACUI');
  const lines = workflow.split('\n').filter(line => line.includes('package-macui-tests'));
  assert.deepEqual(lines.map(line => line.trim()), [
    '--out ci-logs/package-macui-tests --timeout-seconds 1500 --deadline-epoch $((JOB_STARTED + 1560)) --',
    "--skip '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.' --xunit-output ci-logs/package-macui-tests/xunit.xml ${SWIFT_FILTER:+--filter \"$SWIFT_FILTER\"}",
    'node scripts/ci/spm-build-once.mjs check --group macui --list ci-logs/package-build/tests.txt --xunit-dir ci-logs/package-macui-tests',
    'name: package-macui-tests-logs', 'path: ci-logs/package-macui-tests',
  ]);
  assert.match(jobOf(workflow, 'design-check'), /^          scripts\/ci\/spm-build-once\.test\.mjs$/m);
});

test('1157 WI-4 the Walking skeleton step passes with an old trusted base when the merged job succeeds', async t => {
  const skeleton = jobOf(readWorkflow(), 'walking-skeleton');
  const text = stepNamed(skeleton, 'Require the ledger check, package tests and App tests');
  const work = tmp(t, 'spm-skeleton-');
  mkdirSync(join(work, 'trusted/scripts/ci'), { recursive: true });
  writeFileSync(join(work, 'trusted/scripts/ci/walking-skeleton.mjs'), readFileSync(fixture('walking-skeleton-base.mjs')));
  // The fixture is the trusted base this PR merges onto (main fbb2ed9, after #1149): it still reads MACUI and AGENTS.
  const base = { CHANGES: 'success', NATIVE: 'true', LEDGER: 'success', AGENTS: 'success', APP_JOB: 'success', UNSIGNED_BUILD: 'success',
    APP_TEST_STEP: 'success', APP_RETRIED: 'false', APP_FORMAL: 'true', APP_DIAGNOSTIC: 'false', EVENT_NAME: 'pull_request',
    COVERAGE: 'success', COVERAGE_ENFORCE: 'false' };
  for (const [result, status] of [['success', 0], ['failure', 1]]) {
    const run = runStep(t, text, { ...base, PACKAGE: result, MACUI: result }, work);
    assert.equal(run.status, status, `${result}: ${run.stdout}${run.stderr}`);
  }
});

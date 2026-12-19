#!/usr/bin/env node
// #1157 option D: one SwiftPM job builds once, then runs MacUI and non-UI with --skip-build.
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MACUI_SKIP = '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.';
export const NONUI_SKIP = 'MadoMacUITests\\.';
export class XunitFormatError extends Error { constructor(message) { super(message); this.name = 'XunitFormatError'; } }
const notImplemented = () => { throw new Error('not implemented'); };
// A test-list ID line is `Module.name(...)` or `Module.Suite/name(...)`: an identifier, a dot, no spaces. SwiftPM
// progress and status lines ("[0/1] Planning build", "Build complete! (0.41s)", "warning: ...") never match.
const ID_LINE = /^[A-Za-z_][A-Za-z0-9_]*\.\S+$/;

export function parseTestList(text) {
  return text.split('\n').map(line => line.replace(/\r$/, '')).filter(line => ID_LINE.test(line));
}

const NAMED_ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const decode = value => value.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);/g, (whole, body) => {
  if (body.startsWith('#x')) return String.fromCodePoint(parseInt(body.slice(2), 16));
  if (body.startsWith('#')) return String.fromCodePoint(parseInt(body.slice(1), 10));
  return NAMED_ENTITIES[body] ?? whole;
});
const attributes = text => Object.fromEntries([...text.matchAll(/([A-Za-z_][\w:.-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/g)]
  .map(m => [m[1], decode(m[2] ?? m[3])]));

// Swift Testing xUnit: classname "Module" or "Module.Suite[.Inner]" plus name "fn(labels:)" -> the test-list ID
// "Module.fn(labels:)" or "Module.Suite/Inner/fn(labels:)". Duplicates are kept; order is document order.
export function parseXunit(xml) {
  const cases = [];
  const testcase = /<testcase\b([^>]*?)(\/?)>/g;
  let match;
  while ((match = testcase.exec(xml))) {
    const index = cases.length + 1;
    const attrs = attributes(match[1]);
    if (!attrs.classname) throw new XunitFormatError(`testcase ${index}: missing classname`);
    if (!attrs.name) throw new XunitFormatError(`testcase ${index}: missing name`);
    let skipped = false;
    if (!match[2]) {
      const end = xml.indexOf('</testcase>', testcase.lastIndex);
      const body = xml.slice(testcase.lastIndex, end < 0 ? xml.length : end);
      skipped = /<skipped\b/.test(body);
    }
    const [module, ...suites] = attrs.classname.split('.');
    cases.push({ id: `${module}.${[...suites, attrs.name].join('/')}`, skipped });
  }
  return cases;
}
// Each group runs `swift test --skip '<regex>'`; SwiftPM's --skip and --filter are unanchored searches over the ID.
const GROUP_SKIP = Object.freeze({ macui: MACUI_SKIP, 'non-ui': NONUI_SKIP });

export function groupSlice(ids, group, filter) {
  if (!Object.hasOwn(GROUP_SKIP, group ?? '')) throw new Error(`unknown group ${JSON.stringify(group) ?? 'undefined'}`);
  const skip = new RegExp(GROUP_SKIP[group]);
  const only = filter ? new RegExp(filter) : null;
  return ids.filter(id => !skip.test(id) && (!only || only.test(id)));
}

const CAP = 20;
function named(label, list) {
  const sorted = [...list].sort();
  if (sorted.length === 1) return `${label}: ${sorted[0]}`;
  const shown = sorted.slice(0, CAP).join(', ');
  return `${label} (${sorted.length}): ${shown}${sorted.length > CAP ? `, … and ${sorted.length - CAP} more` : ''}`;
}
const duplicates = list => {
  const seen = new Set(), twice = new Set();
  for (const id of list) (seen.has(id) ? twice : seen).add(id);
  return [...twice];
};

// Positive-execution check. Unfiltered: the group's xUnit testcase IDs equal its slice of the test list exactly
// (multiset). With a dispatch filter: a subset of the filtered slice, and an empty run is allowed (diagnostic).
export function checkGroup({ listIds, xunit, group, filter }) {
  const groupIds = groupSlice(listIds, group);
  const slice = filter ? groupSlice(listIds, group, filter) : groupIds;
  const xunitIds = xunit.map(c => c.id);
  const skipped = xunit.filter(c => c.skipped).length;
  const counts = { listed: slice.length, ran: xunitIds.length, skipped };
  const refuse = reasons => ({ ok: false, reasons, ...counts });
  const reasons = [];
  const listDupes = duplicates(groupIds);
  if (listDupes.length) reasons.push(named('duplicate list', listDupes));
  if (!filter) {
    if (!slice.length) return refuse([...reasons, 'empty slice']);
    if (!xunitIds.length) return refuse([...reasons, 'no testcases']);
    if (skipped === xunitIds.length) reasons.push('no executed testcases');
    const ran = new Set(xunitIds);
    const missing = [...new Set(slice)].filter(id => !ran.has(id));
    if (missing.length) reasons.push(named('missing', missing));
  }
  const expected = new Set(slice);
  const unexpected = [...new Set(xunitIds.filter(id => !expected.has(id)))];
  if (unexpected.length) reasons.push(named('unexpected', unexpected));
  const xunitDupes = duplicates(xunitIds);
  if (xunitDupes.length) reasons.push(named('duplicate xUnit', xunitDupes));
  return reasons.length ? refuse(reasons) : { ok: true, reasons, ...counts };
}

// The job's last step: both groups must have run, passed and passed their execution check.
export function verdict({ macui, macuiCheck, nonUi, nonUiCheck } = {}) {
  const values = [macui, macuiCheck, nonUi, nonUiCheck];
  const show = value => value || '(none)';
  return {
    ok: values.every(value => value === 'success'),
    summary: `MacUI tests: ${show(macui)}; MacUI check: ${show(macuiCheck)}; ` +
      `non-UI tests: ${show(nonUi)}; non-UI check: ${show(nonUiCheck)}`,
  };
}
export function main(_argv, _env) { return notImplemented(); }

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2), process.env);
}

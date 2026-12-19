#!/usr/bin/env node
// #1157 option D: one SwiftPM job builds once, then runs MacUI and non-UI with --skip-build.
import { appendFileSync, readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MACUI_SKIP = '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.';
export const NONUI_SKIP = 'MadoMacUITests\\.';
export class XunitFormatError extends Error { constructor(message) { super(message); this.name = 'XunitFormatError'; } }
// A test-list ID line is `Module.name(...)` or `Module.Suite/name(...)`: an identifier, a dot, no spaces. SwiftPM
// progress and status lines ("[0/1] Planning build", "Build complete! (0.41s)", "warning: ...") never match.
const ID_LINE = /^[A-Za-z_][A-Za-z0-9_]*\.\S+$/;

export function parseTestList(text) {
  return text.split('\n').map(line => line.replace(/\r$/, '')).filter(line => ID_LINE.test(line));
}

const NAMED_ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" };
const decode = value => value.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-z]+);/g, (whole, body) => {
  if (!body.startsWith('#')) return NAMED_ENTITIES[body] ?? whole;
  const code = body.startsWith('#x') ? parseInt(body.slice(2), 16) : parseInt(body.slice(1), 10);
  if (code > 0x10ffff) throw new XunitFormatError(`invalid character reference ${whole}`);
  return String.fromCodePoint(code);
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
    let attrs;
    try { attrs = attributes(match[1]); } catch (error) { throw new XunitFormatError(`testcase ${index}: ${error.message}`); }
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
const USAGE = 'usage: spm-build-once.mjs check --group macui|non-ui --list <file> --xunit-dir <dir> [--filter <regex>]\n' +
  '       spm-build-once.mjs verdict   (reads MACUI_TEST, MACUI_CHECK, NONUI_TEST, NONUI_CHECK)';
class UsageError extends Error {}
const OPTIONS = new Set(['--group', '--list', '--xunit-dir', '--filter']);

function parseOptions(argv) {
  const options = {};
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i];
    if (!OPTIONS.has(key)) throw new UsageError(`unknown option ${key}`);
    if (Object.hasOwn(options, key)) throw new UsageError(`duplicate option ${key}`);
    if (i + 1 >= argv.length || OPTIONS.has(argv[i + 1])) throw new UsageError(`${key} needs a value`);
    options[key] = argv[i + 1];
  }
  for (const key of ['--group', '--list', '--xunit-dir']) if (!Object.hasOwn(options, key)) throw new UsageError(`missing ${key}`);
  if (!Object.hasOwn(GROUP_SKIP, options['--group'])) throw new UsageError(`unknown group ${JSON.stringify(options['--group'])}`);
  if (Object.hasOwn(options, '--filter')) {
    if (options['--filter'] === '') throw new UsageError('empty --filter');
    try { new RegExp(options['--filter']); } catch { throw new UsageError(`invalid --filter regex ${options['--filter']}`); }
  }
  return { group: options['--group'], list: options['--list'], xunitDir: options['--xunit-dir'], filter: options['--filter'] };
}

function readInputs({ list, xunitDir }) {
  let listText, names;
  try { listText = readFileSync(list, 'utf8'); } catch { throw new UsageError(`cannot read --list ${list}`); }
  try { names = readdirSync(xunitDir); } catch { throw new UsageError(`cannot read --xunit-dir ${xunitDir}`); }
  const files = names.filter(name => /^xunit.*\.xml$/.test(name)).sort().map(name => path.join(xunitDir, name));
  if (!files.length) throw new UsageError(`no xunit*.xml in ${xunitDir}`);
  const xunit = [];
  for (const file of files) {
    let xml;
    try { xml = readFileSync(file, 'utf8'); } catch { throw new UsageError(`cannot read ${file}`); }
    // parseXunit throws only XunitFormatError.
    try { xunit.push(...parseXunit(xml)); } catch (error) { throw new UsageError(`malformed xUnit in ${file}: ${error.message}`); }
  }
  return { listIds: parseTestList(listText), xunit };
}

function check(argv, out, err) {
  const options = parseOptions(argv);
  const { listIds, xunit } = readInputs(options);
  const result = checkGroup({ listIds, xunit, group: options.group, filter: options.filter });
  const kind = options.filter ? 'filtered' : 'listed';
  if (result.ok) {
    const notes = [result.skipped ? `${result.skipped} skipped` : '', options.filter ? `filter ${options.filter}` : '']
      .filter(Boolean).map(note => ` (${note})`).join('');
    out(`${options.group}: ${result.ran} of ${result.listed} ${kind} tests ran${notes}\n`);
    return 0;
  }
  const slice = new Set(groupSlice(listIds, options.group, options.filter));
  const present = new Set(xunit.map(c => c.id).filter(id => slice.has(id))).size;
  err(`${options.group}: positive-execution check FAILED (${present} of ${slice.size} ${kind} tests in the xUnit results)\n` +
    result.reasons.map(reason => `  ${reason}\n`).join(''));
  return 1;
}

function verdictCommand(argv, env, out, err) {
  if (argv.length) throw new UsageError(`verdict takes no arguments: ${argv.join(' ')}`);
  const result = verdict({ macui: env.MACUI_TEST, macuiCheck: env.MACUI_CHECK, nonUi: env.NONUI_TEST, nonUiCheck: env.NONUI_CHECK });
  out(`${result.summary}\n`);
  if (env.GITHUB_STEP_SUMMARY) appendFileSync(env.GITHUB_STEP_SUMMARY, `Package tests: ${result.ok ? 'PASS' : 'FAIL'} (${result.summary})\n`);
  if (result.ok) return 0;
  err('spm-build-once: package tests FAILED: MacUI and non-UI must both run, pass and pass their execution check\n');
  return 1;
}

export function main(argv, env, out = text => process.stdout.write(text), err = text => process.stderr.write(text)) {
  const [command, ...rest] = argv;
  try {
    if (command === 'check') return check(rest, out, err);
    if (command === 'verdict') return verdictCommand(rest, env, out, err);
    throw new UsageError(command === undefined ? 'missing command' : `unknown command ${command}`);
  } catch (error) {
    if (!(error instanceof UsageError)) throw error;
    err(`spm-build-once: ${error.message}\n${USAGE}\n`);
    return 2;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2), process.env);
}

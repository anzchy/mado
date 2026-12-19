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
export function groupSlice(_ids, _group, _filter) { return notImplemented(); }
export function checkGroup(_input) { return notImplemented(); }
export function verdict(_outcomes) { return notImplemented(); }
export function main(_argv, _env) { return notImplemented(); }

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2), process.env);
}

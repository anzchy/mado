#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { skippable } from '../../../../scripts/ci/native-inputs.mjs';
import { failingTestInDiff, listDiffPaths, nodeLaneRequired, parseNulPaths } from '../../mado-verify/scripts/gate-policy.mjs';
import { appFacingAtCommits } from '../../mado-verify/scripts/app-facing-rules.mjs';

// CI's classifier remains the one definition of native inputs. Optional Node suites
// are skipped only for paths this reviewed set does not read.
const NODE_SKIP_SAFE = ['App/', 'AppTests/', 'UITests/', 'Packages/MadoKit/Sources/',
  'Packages/MadoKit/Tests/', 'TestAssets/'];
export function selectSuites(files) {
  const nodeSafe = files.length > 0 && files.every(file => NODE_SKIP_SAFE.some(prefix => file.startsWith(prefix)));
  return {
    native: !files.length || files.some(file => !skippable(file)),
    agents: !nodeSafe,
    tdd: !nodeSafe,
    // #892: whether an implementer run needs the node lane (owner-gates.sh --role implementer); the delegator's always runs it.
    node: nodeLaneRequired(files),
  };
}

// #1206 (#1205 D01): `select <diff.nul> <worktree> <mergeBase> <head>`. owner-gates.sh writes diff.nul with
// `git diff --name-only -z --no-renames` (#892 fix1: NUL-delimited raw paths); it must be exactly the pinned range's list,
// which is read again here. The App-facing line is the one decision Hosted pre-audit also uses (appFacingAtCommits:
// committed rules at both ends, D07 rules-file trigger, Uncertain -> must run). Any unreadable input throws: a refusal.
export function selectRange(...args) {
  if (args.length !== 4 || args.some(arg => typeof arg !== 'string' || arg === ''))
    throw new Error('usage: select <diff.nul> <worktree> <mergeBase> <head>');
  const [diffFile, worktree, mergeBase, head] = args;
  // Full IDs only: a value such as --output=<file> must never reach git as an option.
  if (![mergeBase, head].every(id => /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/.test(id)))
    throw new Error('mergeBase and head must be full commit IDs');
  let text;
  try { text = fs.readFileSync(diffFile, 'utf8'); } catch (error) { throw new Error(`cannot read the diff list (${error.code ?? 'read failed'})`); }
  if (text !== '' && (!text.endsWith('\0') || text.startsWith('\0') || text.includes('\0\0')))
    throw new Error('the diff list is not NUL-terminated git -z output');
  const files = parseNulPaths(text);
  const listed = listDiffPaths(worktree, mergeBase, head);
  if (listed === null) throw new Error(`git cannot list the range ${mergeBase}..${head}`);
  if (listed.length !== files.length || listed.some((file, i) => file !== files[i]))
    throw new Error('the diff list is not the pinned range');
  return { files, decision: appFacingAtCommits({ worktree, mergeBase, head, paths: files }) };
}

const safe = value => value.replace(/[^A-Za-z0-9_.-]/g, '_').slice(0, 80);
// #1258: the full Package lane writes both parts into one log, each part's own
// output followed by its `unit-lane: part <shard> exit=<n>` line. Count each
// part's failures in its own segment; a failing part whose failures cannot be
// counted, or that ran no tests, is unknown, and a part that never ran is not-run.
function swiftPartFailures(output) {
  const lines = output.split('\n');
  const parts = [];
  let segment = [];
  for (const line of lines) {
    const ended = /^unit-lane: part (\S+) exit=(\d+)/.exec(line);
    const skipped = /^unit-lane: part (\S+) not run:/.exec(line);
    const noTests = /^unit-lane: part (\S+) ran no tests:/.exec(line);
    if (ended) {
      const swiftTesting = segment.filter(l => /^\S+ Test (?!run with ).+ failed after /.test(l)).length;
      const xctest = segment.map(l => /Executed \d+ tests?, with (\d+) failures?/i.exec(l)).filter(Boolean).reduce((sum, m) => sum + Number(m[1]), 0);
      const count = swiftTesting + xctest;
      parts.push({shard: ended[1], failed: ended[2] !== '0' && count === 0 ? 'unknown' : count});
      segment = [];
    } else if (skipped) parts.push({shard: skipped[1], failed: 'not-run'});
    else if (noTests) { const part = parts.findLast(p => p.shard === noTests[1]); if (part) part.failed = 'unknown'; }
    else segment.push(line);
  }
  return parts.length ? parts : null;
}

export function failureFact(lane, code, output, files = []) {
  if (code === 0) return '';
  const lock = /^\[heavy-lock\] lock wait timed out after \d+s$/m.test(output);
  if (code === 75 || lock) {
    const holder = /held by: pid=(\d+)/.exec(output)?.[1] ?? 'unknown';
    const alive = holder === 'unknown' ? 'unknown' : (() => { try { process.kill(Number(holder), 0); return 'yes'; } catch { return 'no'; } })();
    return `${lane}: lock-timeout holder=${holder} alive=${alive}`;
  }
  if (/hung before establishing connection/i.test(output)) return `${lane}: hung`;
  if (lane === 'design') {
    if (/^(?:design|preflight): missing node_modules\b/m.test(output)) return 'design: prereq=node_modules';
    if (/^(?:design|preflight): missing Playwright\b/m.test(output)) return 'design: prereq=Playwright';
  }
  if (lane === 'swift') {
    const parts = swiftPartFailures(output);
    if (parts) {
      const failed = parts.some(part => part.failed === 'unknown') ? 'unknown' : parts.reduce((sum, part) => sum + (part.failed === 'not-run' ? 0 : part.failed), 0);
      return `swift: failed=${failed === 0 ? 'unknown' : failed} parts=${parts.map(part => `${part.shard}:${part.failed}`).join(',')} timelimit=unknown other=unknown`;
    }
    const failed = /Executed (\d+) tests?, with (\d+) failures?/i.exec(output)?.[2] ?? /(?:failed|failure)[=: ]+(\d+)/i.exec(output)?.[1] ?? 'unknown';
    return `swift: failed=${failed === '0' ? 'unknown' : failed} timelimit=unknown other=unknown`;
  }
  if (lane === 'node') {
    const block = output.split(/^✖ failing tests:\s*$/m)[1] ?? '';
    const names = [...block.matchAll(/^✖ (.+?) \(\d+(?:\.\d+)?ms\)$/gm)].map(m => safe(m[1]));
    const locations = [...block.matchAll(/^test at ([^:\n]+\.test\.mjs):\d+(?::\d+)?$/gm)].map(m => m[1]);
    const relevant = locations.some(location => files.includes(location)) ||
      names.some(name => files.some(file => name.includes(path.basename(file).replace(/\.test\.mjs$/, ''))));
    return `node: failed=${names.length || 'unknown'} tests=${names.length ? names.join(',') : 'unknown'} in-diff=${names.length ? (relevant ? 'yes' : 'no') : 'unknown'}`;
  }
  const tests = /Tests run: (\d+), Failures: (\d+)/.exec(output);
  if (tests) return `${lane}: tests=${tests[1]} failed=${tests[2]}`;
  return `${lane}: exit=${code}`;
}

// #892: the failing tests of a node run, from the spec reporter's `✖ failing tests:` block (`test at <file>:<line>:<col>`
// before each `✖ <name> (<ms>ms)`). Only failures outside the diff, each with a known file in the worktree, get the one
// serial rerun of their files; anything else (in the diff, no location, nothing parsed) is not rerun and stays a failure.
export function rerunPlan(output, diffFiles, root) {
  const none = reason => ({rerun: false, reason, files: [], tests: []});
  const block = output.split(/^✖ failing tests:\s*$/m)[1];
  if (block === undefined) return none('failing tests unknown');
  const found = [];
  let at = null;
  for (const line of block.split('\n')) {
    const location = /^test at (.+?):\d+(?::\d+)?$/.exec(line);
    if (location) { at = location[1]; continue; }
    const failed = /^✖ (.+?) \(\d+(?:\.\d+)?ms\)$/.exec(line);
    if (failed) { found.push({file: at, name: failed[1]}); at = null; }
  }
  if (!found.length) return none('failing tests unknown');
  // Every failure the run counted must be one we read; otherwise an unread real failure could hide behind a passing rerun.
  const counted = /^ℹ fail (\d+)$/m.exec(output.split(/^✖ failing tests:\s*$/m)[0])?.[1];
  if (counted === undefined || Number(counted) !== found.length) return none('failing tests incomplete');
  const relative = file => {
    if (file === null) return null;
    let text = file;
    if (text.startsWith('file://')) { try { text = fileURLToPath(text); } catch { return null; } }
    if (!path.isAbsolute(text)) return path.posix.normalize(text).startsWith('../') ? null : path.posix.normalize(text);
    const rel = path.relative(root, text);
    return rel && !rel.startsWith('..') && !path.isAbsolute(rel) ? rel.split(path.sep).join('/') : null;
  };
  const tests = found.map(t => ({file: relative(t.file), name: t.name}));
  if (tests.some(t => t.file === null)) return none('failed files unknown');
  if (tests.some(t => failingTestInDiff(t, diffFiles))) return none('in-diff=yes');
  return {rerun: true, reason: null, files: [...new Set(tests.map(t => t.file))].sort(), tests};
}

export function preflight({ scriptsOwn, nodeModules, playwright, holder, requirePrereqs = true }) {
  if (!scriptsOwn) return 'script is not the gated worktree copy';
  if (requirePrereqs && !nodeModules) return 'missing node_modules; run npm ci --ignore-scripts';
  if (requirePrereqs && !playwright) return 'missing Playwright Chromium; run npx playwright install chromium';
  if (holder?.orphaned) return `heavy-lock holder=${holder.pid ?? 'unknown'} supervisor=dead`;
  return null;
}
export function inspectLock(lock) {
  const dir = path.dirname(lock), basename = path.basename(lock);
  let records;
  try { records = fs.readdirSync(dir).filter(name => name.startsWith(`${basename}.guardian-`) && name.endsWith('.owner')); }
  catch { return {holder:null, staleRecords:0}; }
  if (!fs.existsSync(lock)) return {holder:null, staleRecords:records.length};
  // Probe the kernel flock on a separate descriptor, and release it immediately.
  const probe = spawnSync('/usr/bin/python3', ['-c',
    'import fcntl,os,sys; f=os.open(sys.argv[1],os.O_RDONLY);\ntry: fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB); sys.exit(0)\nexcept BlockingIOError: sys.exit(1)', lock], {encoding:'utf8'});
  if (probe.status === 0) return {holder:null, staleRecords:records.length};
  if (probe.status !== 1) return {holder:null, staleRecords:0};
  const holders = spawnSync('lsof', ['-t', lock], {encoding:'utf8'}).stdout?.split(/\s+/).filter(Boolean) ?? [];
  for (const record of records) {
    let content;
    try { content = fs.readFileSync(path.join(dir, record), 'utf8'); } catch { continue; }
    const pid = Number(/^pid=(\d+)$/m.exec(content)?.[1]);
    const supervisor = Number(/^supervisor=(\d+)$/m.exec(content)?.[1]);
    if (!pid || !supervisor || !holders.includes(String(pid))) continue;
    const supervisorAlive = spawnSync('ps', ['-p', String(supervisor), '-o', 'pid='], {encoding:'utf8'}).stdout?.trim() === String(supervisor);
    return {holder:{pid, orphaned:!supervisorAlive}, staleRecords:0};
  }
  return {holder:null, staleRecords:0};
}

// #750: the local node lane runs every node test the workflows run (.github/workflows/*.yml `node --test` and
// node-lane.mjs commands), except the reviewed entries of node-lane-exceptions.json; owner-gates-tools.test.mjs checks it.
// i760-fix1: pr-body.yml runs scripts/agents and scripts/tdd on every PR, so the lane runs them for every selection too.
export const NODE_LANE = Object.freeze({
  always: ['scripts/ci/*.test.mjs', 'scripts/ledger/*.test.mjs', 'scripts/name-checks/*.test.mjs', 'scripts/release/*.test.mjs',
    'scripts/site/*.test.mjs',
    'scripts/perf/*.test.mjs', 'scripts/hooks/*.test.mjs', 'scripts/device/tests/*.test.cjs', 'scripts/agents/*.test.mjs',
    'scripts/tdd/*.test.mjs', '.agents/skills/mado-delegator/scripts/*.test.mjs', '.agents/skills/mado-verify/tests/*.test.mjs'],
});
// #916 WI-4 (item 6, #909): the Swift-source scans an implementer run keeps when it skips the node lane on a product-only
// diff (owner-gates.sh --role implementer). Both are light node-lane files that read the tracked Swift sources: the #358
// for … where ban and the code-identity scan. The delegator's full node lane runs them too.
export const SOURCE_SCANS = Object.freeze(['scripts/ci/for-where-ban.test.mjs', 'scripts/name-checks/module-name.test.mjs']);
export const NODE_LANE_EXCEPTIONS = path.join(path.dirname(fileURLToPath(import.meta.url)), 'node-lane-exceptions.json');

// Text match, no YAML parser. Each step's `run:` value is read whole (plain, quoted, `|` literal, `>` folded), shell `\`
// continuations are joined, and every `node [flags] --test …` or `node scripts/tdd/node-lane.mjs …` command gives its
// arguments. Shapes this cannot read are reported as problems, so the parity check fails closed instead of dropping them.
const VALUE_FLAGS = new Set(['--test-reporter', '--test-reporter-destination', '--test-name-pattern', '--test-skip-pattern',
  '--test-concurrency', '--test-timeout', '--test-shard', '--import', '--require', '-r', '--loader', '--experimental-loader',
  '--conditions', '-C', '--env-file', '--input-type']);
const NODE_TEST = /(?:^|[\s;&|(])node((?:\s+-\S+)*)\s+(--test(?=\s|$)|scripts\/tdd\/node-lane\.mjs(?=\s|$))(.*)$/;

// Steps with their run blocks, step `if:` and working directory; checkouts are shared by the steps of one text.
function runSteps(text) {
  const lines = text.split('\n'), steps = [], checkouts = new Set();
  let step = null;
  const flush = () => {
    if (step && /^actions\/checkout@/.test(step.uses ?? '') && step.path) checkouts.add(step.path);
    if (step) steps.push(step);
  };
  const scalar = value => value.trim().replace(/^(["'])(.*)\1$/, '$2');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (/^\s*#/.test(line) || !line.trim()) continue;
    const item = /^(\s*)-\s+(.*)$/.exec(line);
    if (item) { flush(); step = {runs: [], indent: item[1].length + 2, checkouts}; }
    const body = item ? `${' '.repeat(item[1].length + 2)}${item[2]}` : line;
    const key = /^(\s*)([A-Za-z-]+):\s*(.*)$/.exec(body);
    if (!key) continue;
    const [, indent, name, value] = key;
    step ??= {runs: [], checkouts};
    if (name === 'if' && indent.length === step.indent) step.if = scalar(value);
    else if (name === 'uses') step.uses = scalar(value);
    else if (name === 'path') step.path = scalar(value);
    else if (name === 'working-directory') step.workingDirectory = scalar(value);
    else if (name === 'run') {
      const block = /^([|>])[-+]?\d*\s*(?:#.*)?$/.exec(value);
      if (!block && value.trim()) { step.runs.push(scalar(value)); continue; }
      const body = [];
      while (i + 1 < lines.length && (!lines[i + 1].trim() || /^\s*/.exec(lines[i + 1])[0].length > indent.length)) body.push(lines[++i].trim());
      while (body.length && !body.at(-1)) body.pop();
      if (block?.[1] === '>') step.runs.push(body.join(' ').replace(/\s{2,}/g, ' '));
      else step.runs.push(body.join('\n'));
    }
  }
  flush();
  return steps;
}

function nodeTestPaths(steps) {
  const paths = [], problems = [];
  for (const {run, workingDirectory, checkouts} of steps.flatMap(s => s.runs.map(run => ({run, workingDirectory: s.workingDirectory, checkouts: s.checkouts})))) {
    let cd = false;
    for (const line of run.replace(/\\\n\s*/g, ' ').split('\n')) {
      const match = NODE_TEST.exec(line);
      const before = match ? line.slice(0, match.index + 1) : line;
      if (/(?:^|[\s;&|(])(?:cd|pushd)\s/.test(before)) cd = true;
      if (!match) continue;
      const command = match[0].trim();
      if (cd) { problems.push(`unreadable: cd before the node command (paths are read from the repository root) in: ${command}`); continue; }
      if (workingDirectory && !checkouts.has(workingDirectory)) {
        problems.push(`unreadable: working-directory ${workingDirectory} is not a checkout path in: ${command}`); continue;
      }
      const args = match[3].split(/\s*(?:&&|\|\||[;|&<>]|\d>)/)[0].trim().split(/\s+/).filter(Boolean);
      let found = 0;
      for (let k = 0; k < args.length; k++) {
        const token = args[k].replace(/^["']|["']$/g, '');
        if (token.startsWith('-')) { if (VALUE_FLAGS.has(token)) k++; continue; }
        found++;
        if (/[$`]/.test(token)) problems.push(`unreadable: ${token} (shell or workflow variable) in: ${command}`);
        else if (token.includes('**')) problems.push(`unreadable: ${token} (** is not expanded here) in: ${command}`);
        else if (/[{}[\]?]/.test(token)) problems.push(`unreadable: ${token} (glob syntax other than one *) in: ${command}`);
        else if (token.endsWith('/')) problems.push(`unreadable: ${token} (directory argument; node 22 runs no directory) in: ${command}`);
        else if (!paths.includes(token)) paths.push(token);
      }
      if (!found) problems.push(`no path: ${command}`);
    }
  }
  return {paths, problems};
}
export function parseWorkflowNodeTests(text) { return nodeTestPaths(runSteps(text)); }
export function workflowNodeTests(text) { return parseWorkflowNodeTests(text).paths; }

// `dir/name` or `dir/*.test.mjs` (one `*` level, as the workflows use); returns existing files, repo-relative, sorted.
export function expandPattern(root, pattern) {
  const dir = path.posix.dirname(pattern), base = path.posix.basename(pattern);
  if (!base.includes('*')) {
    try { return fs.statSync(path.join(root, pattern)).isFile() ? [pattern] : []; } catch { return []; }
  }
  const re = new RegExp(`^${base.split('*').map(part => part.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')}$`);
  let names;
  try { names = fs.readdirSync(path.join(root, dir), {withFileTypes: true}); } catch { return []; }
  return names.filter(entry => entry.isFile() && re.test(entry.name)).map(entry => `${dir}/${entry.name}`).sort();
}

export function readExceptions(file) {
  const list = JSON.parse(fs.readFileSync(file, 'utf8')).exceptions;
  if (!Array.isArray(list)) throw new Error(`invalid node lane exception list in ${file}`);
  for (const entry of list)
    if (typeof entry?.file !== 'string' || !entry.file || typeof entry.reason !== 'string' || entry.reason.trim().length < 20 ||
        typeof entry.ticket !== 'string' || !/^#[1-9]\d*$/.test(entry.ticket))
      throw new Error(`invalid node lane exception ${JSON.stringify(entry)}: needs file, reason and ticket (#n)`);
  return list;
}

// The selection (selectSuites) no longer narrows the node lane: every CI node suite runs for every diff.
export function nodeLaneFiles(root, _selection, exceptions) {
  const excepted = [...new Set(exceptions.flatMap(entry => expandPattern(root, entry.file)))].sort();
  const files = [...new Set(NODE_LANE.always.flatMap(pattern => expandPattern(root, pattern)))].filter(file => !excepted.includes(file));
  return {files, excepted};
}

export function precheckNodeFiles(root, changedFiles, exceptions = readExceptions(NODE_LANE_EXCEPTIONS)) {
  const {files} = nodeLaneFiles(root, null, exceptions);
  if (!files.length) throw new Error('node lane matched no test files');
  for (const scan of SOURCE_SCANS) if (!files.includes(scan)) throw new Error(`missing source scan: ${scan}`);
  const changed = [...new Set(changedFiles)].sort();
  const tracked = spawnSync('git', ['-C', root, 'ls-files', '-z'], {encoding:'utf8', maxBuffer:4 * 1024 * 1024});
  const walk = dir => fs.readdirSync(path.join(root, dir), {withFileTypes:true}).flatMap(entry => {
    const file = path.posix.join(dir, entry.name);
    return entry.isDirectory() ? walk(file) : entry.isFile() ? [file] : [];
  });
  const paths = tracked.status === 0 ? tracked.stdout.split('\0').filter(Boolean) : walk('');
  const basenameCounts = new Map();
  for (const file of new Set([...paths, ...changed])) {
    const name = path.posix.basename(file);
    basenameCounts.set(name, (basenameCounts.get(name) ?? 0) + 1);
  }
  const component = (body, name) => new RegExp(`(?:^|[^A-Za-z0-9._-])${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?=$|[^A-Za-z0-9._-])`).test(body);
  const source = new Map();
  const read = file => {
    if (!source.has(file)) source.set(file, fs.readFileSync(path.join(root, file), 'utf8'));
    return source.get(file);
  };
  const references = (file, target) => {
    const seen = new Set();
    const visit = current => {
      if (seen.has(current)) return false;
      seen.add(current);
      let body;
      try { body = read(current); } catch { throw new Error(`cannot read Node dependency: ${current}`); }
      if (body.includes(target)) return true;
      const localName = path.posix.basename(target);
      if (path.posix.dirname(current) === path.posix.dirname(target) &&
          ["'", '"', '`'].some(quote => body.includes(`${quote}${localName}${quote}`))) return true;
      for (const match of body.matchAll(/['"`]((?:\.\.?\/)[^'"`\n]+)['"`]/g)) {
        if (path.posix.normalize(path.posix.join(path.posix.dirname(current), match[1])) === target) return true;
      }
      const imports = /(?:\bimport\s*(?:[^'";\n]*?\s+from\s*)?|\bexport\s+[^'";\n]*?\s+from\s*|\brequire\s*\(\s*)['"](\.[^'"]+)['"]/g;
      for (const match of body.matchAll(imports)) {
        const relative = path.posix.normalize(path.posix.join(path.posix.dirname(current), match[1]));
        if (relative.startsWith('../') || path.posix.isAbsolute(relative)) continue;
        if (relative === target) return true;
        const candidates = path.posix.extname(relative) ? [relative] : [relative, `${relative}.mjs`, `${relative}.js`, `${relative}.cjs`, `${relative}/index.mjs`];
        for (const dependency of candidates) {
          if (fs.existsSync(path.join(root, dependency)) && visit(dependency)) return true;
        }
      }
      return false;
    };
    return visit(file);
  };
  // A test may build a path from a directory constant and a separate basename.
  // Shared basenames require the parent component too, avoiding broad SKILL.md/README.md matches.
  const nameReferences = (file, target) => {
    const name = path.posix.basename(target), parent = path.posix.basename(path.posix.dirname(target));
    const seen = new Set();
    const visit = current => {
      if (seen.has(current)) return false;
      seen.add(current);
      let body;
      try { body = read(current); } catch { throw new Error(`cannot read Node dependency: ${current}`); }
      if (component(body, name) && ((basenameCounts.get(name) ?? 0) === 1 || (parent !== '.' && component(body, parent)))) return true;
      const imports = /(?:\bimport\s*(?:[^'";\n]*?\s+from\s*)?|\bexport\s+[^'";\n]*?\s+from\s*|\brequire\s*\(\s*)['"](\.[^'"]+)['"]/g;
      for (const match of body.matchAll(imports)) {
        const relative = path.posix.normalize(path.posix.join(path.posix.dirname(current), match[1]));
        if (relative.startsWith('../') || path.posix.isAbsolute(relative)) continue;
        const candidates = path.posix.extname(relative) ? [relative] : [relative, `${relative}.mjs`, `${relative}.js`, `${relative}.cjs`, `${relative}/index.mjs`];
        for (const dependency of candidates) {
          if (fs.existsSync(path.join(root, dependency)) && visit(dependency)) return true;
        }
      }
      return false;
    };
    return visit(file);
  };
  const selected = [];
  for (const file of files.slice().sort()) {
    const reasons = [];
    if (changed.includes(file)) reasons.push('changed test');
    for (const target of changed) {
      if (references(file, target)) reasons.push(`references ${target}`);
      else if (nameReferences(file, target)) reasons.push(`name match ${target}`);
    }
    if (SOURCE_SCANS.includes(file)) reasons.push('repo-wide scan');
    if (reasons.length) selected.push({file, reasons});
  }
  if (!selected.length) throw new Error('node precheck selected no test files');
  return {selected, total:files.length};
}

// Uncovered CI test files, then every problem: an unreadable command shape, a command with no path, or a path that
// matches no file (`no files: …`, also a directory given without a trailing slash). Empty means the lane covers CI.
export function uncoveredWorkflowTests(root, texts, exceptions, selection = {agents: true, tdd: true}) {
  const parsed = texts.map(parseWorkflowNodeTests);
  const problems = parsed.flatMap(p => p.problems);
  const patterns = [...new Set(parsed.flatMap(p => p.paths))];
  const ci = [];
  for (const pattern of patterns) {
    const files = expandPattern(root, pattern);
    if (!files.length) {
      let directory = false;
      try { directory = fs.statSync(path.join(root, pattern)).isDirectory(); } catch {}
      problems.push(directory ? `unreadable: ${pattern} (directory argument; node 22 runs no directory)` : `no files: ${pattern}`);
    }
    for (const file of files) if (!ci.includes(file)) ci.push(file);
  }
  const {files, excepted} = nodeLaneFiles(root, selection, exceptions);
  return [...ci.filter(file => !files.includes(file) && !excepted.includes(file)).sort(), ...problems];
}

// #1148 (#1145 1a): the reverse direction. Every local node lane file must run in CI on every PR class.
export const PR_CLASSES = Object.freeze({'docs-only': ['docs/notes.md'], 'agents-only': ['.agents/skills/x/SKILL.md'],
  native: ['App/MadoApp.swift']});
export const NODE_LANE_CI_PENDING = path.join(path.dirname(fileURLToPath(import.meta.url)), 'node-lane-ci-pending-1b.json');
export function readPending(file) {
  const list = JSON.parse(fs.readFileSync(file, 'utf8')).pending;
  if (!Array.isArray(list)) throw new Error(`invalid node lane CI pending list in ${file}`);
  for (const entry of list)
    if (typeof entry?.file !== 'string' || !entry.file || typeof entry.reason !== 'string' || entry.reason.trim().length < 20 ||
        typeof entry.ticket !== 'string' || !/^#[1-9]\d*$/.test(entry.ticket))
      throw new Error(`invalid node lane CI pending entry ${JSON.stringify(entry)}: needs file, reason and ticket (#n)`);
  return list;
}

// Text match like runBlocks, no YAML parser: `on:`, then each job's needs, if and runs-on (four spaces), then its steps.
const listValue = value => value.trim().replace(/^\[|\]$/g, '').split(',').map(v => v.trim().replace(/^(["'])(.*)\1$/, '$2')).filter(Boolean);
function blockList(lines, i, indent) {
  const items = [];
  while (i + 1 < lines.length && new RegExp(`^ {${indent},}- `).test(lines[i + 1])) items.push(...listValue(lines[++i].replace(/^\s*-\s+/, '')));
  return [items, i];
}
function parseTrigger(lines) {
  const at = lines.findIndex(line => /^["']?on["']?:/.test(line));
  if (at < 0) return {pr: false, dispatch: false};
  const inline = lines[at].replace(/^["']?on["']?:\s*/, '').replace(/\s+#.*$/, '');
  if (inline) return {pr: listValue(inline).includes('pull_request'), dispatch: listValue(inline).includes('workflow_dispatch'), filters: {}};
  const filters = {}, unknown = [];
  let pr = false, dispatch = false;
  for (let i = at + 1; i < lines.length && !/^\S/.test(lines[i]); i++) {
    const event = /^ {2}([A-Za-z_]+):/.exec(lines[i]);
    if (event) { pr ||= event[1] === 'pull_request'; dispatch ||= event[1] === 'workflow_dispatch'; continue; }
    const key = /^ {4}([A-Za-z_-]+):\s*(.*)$/.exec(lines[i]);
    if (!key || !pr || !lines.slice(at, i).reverse().find(l => /^ {2}\S/.test(l))?.startsWith('  pull_request:')) continue;
    let values = listValue(key[2]);
    if (!key[2].trim()) [values, i] = blockList(lines, i, 6);
    if (['types', 'paths', 'paths-ignore', 'branches', 'branches-ignore'].includes(key[1])) filters[key[1]] = values;
    else unknown.push(key[1]);
  }
  return {pr, dispatch, filters, unknown};
}
function parseJobs(lines) {
  const at = lines.findIndex(line => /^jobs:\s*$/.test(line)), jobs = new Map();
  if (at < 0) return jobs;
  let job = null;
  for (let i = at + 1; i < lines.length && !/^\S/.test(lines[i]); i++) {
    const id = /^ {2}([A-Za-z0-9_-]+):\s*$/.exec(lines[i]);
    if (id) { job = {id: id[1], needs: [], lines: []}; jobs.set(job.id, job); continue; }
    if (!job) continue;
    job.lines.push(lines[i]);
    const key = /^ {4}(needs|if|runs-on):\s*(.*?)\s*$/.exec(lines[i]);
    if (!key) continue;
    if (key[1] === 'needs') { if (key[2]) job.needs = listValue(key[2]); else [job.needs, i] = blockList(lines, i, 6); }
    else job[key[1] === 'if' ? 'iff' : 'runsOn'] = key[2].replace(/^(["'])(.*)\1$/, '$2');
  }
  for (const value of jobs.values()) value.steps = runSteps(value.lines.join('\n'));
  return jobs;
}

// GitHub expressions: literals, context references, ==, !=, !, &&, ||, parentheses and the status functions. Anything
// else, and every reference the PR-class model does not define, throws; the caller reports it and counts nothing as run.
const EXPR_TOKEN = /\s*(&&|\|\||==|!=|[!()]|'(?:[^']|'')*'|-?\d+(?:\.\d+)?\b|[A-Za-z_][\w.-]*(?:\s*\()?|\S)/y;
function evaluate(source, resolve) {
  const text = source.trim().replace(/^\$\{\{([\s\S]*)\}\}$/, '$1').trim();
  const tokens = [];
  EXPR_TOKEN.lastIndex = 0;
  for (let m; EXPR_TOKEN.lastIndex < text.length && (m = EXPR_TOKEN.exec(text));) tokens.push(m[1].replace(/\s+/g, ''));
  let k = 0;
  const fail = what => { throw new Error(what); };
  const truthy = v => !(v === '' || v === false || v === null || v === 0);
  const equal = (a, b) => typeof a === 'string' && typeof b === 'string' ? a.toLowerCase() === b.toLowerCase() : Number(a) === Number(b);
  const primary = () => {
    const t = tokens[k++];
    if (t === undefined) fail('unexpected end');
    if (t === '(') { const v = or(); if (tokens[k++] !== ')') fail('( without )'); return v; }
    if (t === '!') return !truthy(primary());
    if (t.startsWith("'")) return t.slice(1, -1).replace(/''/g, "'");
    if (/^-?\d/.test(t)) return Number(t);
    if (t === 'true' || t === 'false') return t === 'true';
    if (t === 'null') return null;
    if (t.endsWith('(')) { if (tokens[k++] !== ')') fail(`function ${t.slice(0, -1)}`); return resolve(`${t})`); }
    if (/^[A-Za-z_]/.test(t)) return resolve(t);
    return fail(`token ${t}`);
  };
  const comparison = () => {
    let v = primary();
    while (tokens[k] === '==' || tokens[k] === '!=') { const op = tokens[k++], w = primary(); v = op === '==' ? equal(v, w) : !equal(v, w); }
    return v;
  };
  const and = () => { let v = comparison(); while (tokens[k] === '&&') { k++; const w = comparison(); v = truthy(v) ? w : v; } return v; };
  const or = () => { let v = and(); while (tokens[k] === '||') { k++; const w = and(); v = truthy(v) ? v : w; } return v; };
  const value = or();
  if (k !== tokens.length) fail(`unexpected ${tokens[k]}`);
  return truthy(value);
}
const STATUS_FUNCTION = /\b(?:always|success|failure|cancelled)\s*\(/;
const SITE_INPUT = /^(site\/|scripts\/site\/|\.github\/workflows\/ci\.yml$)/; // ci.yml "Classify help-site changes"
const MAC_ONLY = /process\.platform\s*[!=]==?\s*["']darwin["']/;
const globRe = glob => new RegExp(`^${glob.split(/(\*\*\/?|\*)/).map(part => part === '**' || part === '**/' ? '.*' : part === '*' ? '[^/]*'
  : part.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('')}$`);

// Does a pull request with these changed files start the workflow? Filters other than the five known ones fail closed.
function triggerRuns({pr, filters}, files) {
  if (!pr) return false;
  const any = (globs, list) => list.some(file => globs.some(glob => globRe(glob).test(file)));
  if (filters.paths && !any(filters.paths, files)) return false;
  if (filters['paths-ignore'] && files.every(file => any(filters['paths-ignore'], [file]))) return false;
  if (filters.branches && !any(filters.branches, ['main'])) return false;
  if (filters['branches-ignore'] && any(filters['branches-ignore'], ['main'])) return false;
  return true;
}

// The reverse direction: per PR class, the local node lane files no CI step runs. A file whose test skips off darwin
// (or named macos) counts only where a macos-* job runs it. #1149 (#1148 M1): the workflows a manual dispatch can start
// must also run, on a dispatch, every file they run on a native PR (`dispatch: <file>`). Lines: `<class>: <file>`, problems,
// then `stale pending:`.
export function prClassGaps(root, texts, exceptions, pending = []) {
  const {files} = nodeLaneFiles(root, null, exceptions);
  const needsMac = new Set(files.filter(file => /macos/i.test(path.basename(file)) || MAC_ONLY.test(fs.readFileSync(path.join(root, file), 'utf8'))));
  const problems = new Set(), gaps = [];
  const workflows = texts.map(text => {
    const lines = text.split('\n');
    const name = /^name:\s*(.+?)\s*$/m.exec(text)?.[1].replace(/^(["'])(.*)\1$/, '$2') ?? '(unnamed)';
    const trigger = parseTrigger(lines);
    for (const key of trigger.unknown ?? []) problems.add(`unreadable trigger: ${name}: pull_request.${key}`);
    return {name, trigger: trigger.unknown?.length ? {pr: false, dispatch: trigger.dispatch} : trigger, jobs: parseJobs(lines)};
  });
  // The files the given workflows run for one event and classifier outputs: all of them, and those run on macOS.
  const coverage = (event, outputs, started) => {
    const covered = new Set(), coveredMac = new Set();
    for (const {name, trigger, jobs} of workflows) {
      if (!started(trigger)) continue;
      const state = new Map();
      const condition = (where, job, source, needsRan) => {
        const resolve = ref => {
          if (ref === 'always()') return true;
          if (ref === 'success()') return needsRan;
          if (ref === 'failure()' || ref === 'cancelled()') return false;
          if (ref === 'github.event_name') return event;
          if (/^inputs\.[\w-]+$/.test(ref)) return '';
          const need = /^needs\.([\w-]+)\.(result|outputs\.([\w-]+))$/.exec(ref);
          if (need && job.needs.includes(need[1])) {
            if (need[2] === 'result') return runs(need[1]) ? 'success' : 'skipped';
            const value = outputs[`${need[1]}.${need[3]}`];
            if (value !== undefined) return runs(need[1]) ? value : '';
          }
          throw new Error(`unknown ${ref}`);
        };
        try { return evaluate(source, resolve); }
        catch (error) { problems.add(`unreadable condition: ${where}: ${source} (${error.message})`); return false; }
      };
      const runs = id => {
        if (state.has(id)) return state.get(id);
        state.set(id, false);
        const job = jobs.get(id);
        let result = false;
        if (!job) problems.add(`unreadable needs: ${name}: no job ${id}`);
        else {
          const needsRan = job.needs.map(runs).every(Boolean);
          const source = job.iff ?? '';
          const status = STATUS_FUNCTION.test(source);
          result = (status || needsRan) && (!source || condition(`${name}/${id}`, job, source, needsRan));
        }
        state.set(id, result);
        return result;
      };
      for (const [id, job] of jobs) {
        const testSteps = job.steps.filter(step => nodeTestPaths([step]).paths.length);
        if (!testSteps.length || !runs(id)) continue;
        const mac = /^macos-/.test(job.runsOn ?? '');
        for (const step of testSteps) {
          if (step.if && !condition(`${name}/${id}/step`, job, step.if, true)) continue;
          for (const file of nodeTestPaths([step]).paths.flatMap(p => expandPattern(root, p))) { covered.add(file); if (mac) coveredMac.add(file); }
        }
      }
    }
    return {covered, coveredMac};
  };
  const ran = ({covered, coveredMac}, file) => (needsMac.has(file) ? coveredMac : covered).has(file);
  const classOutputs = classFiles => ({'changes.native': classFiles.every(skippable) ? 'false' : 'true',
    'changes.site': classFiles.some(file => SITE_INPUT.test(file)) ? 'true' : 'false', 'tooling-decision.run': 'true'});
  for (const [cls, classFiles] of Object.entries(PR_CLASSES)) {
    const run = coverage('pull_request', classOutputs(classFiles), trigger => triggerRuns(trigger, classFiles));
    for (const file of files) if (!ran(run, file)) gaps.push(`${cls}: ${file}`);
  }
  // A dispatch: the classifier gives native=true for every non-PR event, and the help-site step runs only on PRs.
  const dispatchable = trigger => Boolean(trigger.dispatch);
  const onNativePr = coverage('pull_request', classOutputs(PR_CLASSES.native), trigger => dispatchable(trigger) && triggerRuns(trigger, PR_CLASSES.native));
  const onDispatch = coverage('workflow_dispatch', {'changes.native': 'true', 'changes.site': '', 'tooling-decision.run': 'true'}, dispatchable);
  for (const file of files) if (ran(onNativePr, file) && !ran(onDispatch, file)) gaps.push(`dispatch: ${file}`);
  const removed = new Set(), stale = [];
  for (const entry of pending) {
    const glob = typeof entry === 'string' ? entry : entry.file;
    const matched = new Set(expandPattern(root, glob));
    const hits = gaps.filter(line => matched.has(line.slice(line.indexOf(': ') + 2)));
    if (!hits.length) stale.push(`stale pending: ${glob}`);
    for (const line of hits) removed.add(line);
  }
  return [...new Set([...gaps.filter(line => !removed.has(line)), ...problems, ...stale])].sort();
}

// #760: machine facts before any lane. A loaded machine gives "no evidence" (exit 2), never a red lane.
// Defaults for this four-performance-core mini: load 6 is 1.5x performance cores. During Mado builds free memory
// was 44-55%; 25% leaves margin below that observed range. VM pressure 1 is normal; 2 or higher defers evidence.
// The owner can tune each limit. This preflight only reports/refuses; it never kills a competing process.
export const LOAD_THRESHOLDS = Object.freeze({
  maxLoad: {env: 'OWNER_GATES_MAX_LOAD', value: 6},
  minMemFree: {env: 'OWNER_GATES_MIN_MEM_FREE', value: 25},
  maxPressure: {env: 'OWNER_GATES_MAX_PRESSURE', value: 1},
});
export function loadThresholds(env = process.env) {
  const out = {};
  for (const [key, {env: name, value}] of Object.entries(LOAD_THRESHOLDS)) {
    const raw = env[name];
    if (raw === undefined || raw === '') { out[key] = {name, value}; continue; }
    const number = Number(raw);
    if (!Number.isFinite(number) || number < 0) throw new Error(`${name}=${raw} is not a non-negative number`);
    out[key] = {name, value: number};
  }
  return out;
}
export function parseFacts({loadavg, level, pressure}) {
  const load = /^\{\s*(\d+(?:\.\d+)?)\s/.exec(loadavg ?? '')?.[1];
  const integer = text => /^\d+$/.test((text ?? '').trim()) ? Number(text.trim()) : null;
  return {load: load === undefined ? null : Number(load), memFree: integer(level), pressure: integer(pressure)};
}
export function loadVerdict(facts, thresholds) {
  const show = value => value === null ? 'unknown' : String(value);
  const line = `load=${show(facts.load)} mem_free=${facts.memFree === null ? 'unknown' : `${facts.memFree}%`} pressure=${show(facts.pressure)}`;
  const notes = [], over = [];
  const check = (value, label, test, text) => {
    if (value === null) notes.push(`preflight-note: ${label} unreadable; no refusal on it`);
    else if (test(value)) over.push(text(value));
  };
  check(facts.load, 'load average', v => v > thresholds.maxLoad.value, v => `load ${v} over ${thresholds.maxLoad.name}=${thresholds.maxLoad.value}`);
  check(facts.memFree, 'kern.memorystatus_level', v => v < thresholds.minMemFree.value, v => `mem_free ${v}% under ${thresholds.minMemFree.name}=${thresholds.minMemFree.value}`);
  check(facts.pressure, 'kern.memorystatus_vm_pressure_level', v => v > thresholds.maxPressure.value, v => `pressure ${v} over ${thresholds.maxPressure.name}=${thresholds.maxPressure.value}`);
  return {line, notes, refuse: over.length ? over.join('; ') : null};
}
export function readFacts(sysctl = process.env.OWNER_GATES_SYSCTL || '/usr/sbin/sysctl') {
  const read = name => { const r = spawnSync(sysctl, ['-n', name], {encoding: 'utf8', timeout: 5000, killSignal: 'SIGKILL'}); return r.status === 0 ? r.stdout.trim() : null; };
  return parseFacts({loadavg: read('vm.loadavg'), level: read('kern.memorystatus_level'), pressure: read('kern.memorystatus_vm_pressure_level')});
}

// Read one bounded process snapshot. Only a command name and PID are ever returned;
// arguments are used for classification and never written into the gate summary.
export function competingHeavyProcesses(output, selfPid = process.pid) {
  const found = [];
  for (const line of output.trim().split('\n')) {
    const match = /^\s*(\d+)\s+(\S+)\s+(.+)$/.exec(line);
    if (!match) return null;
    const pid = Number(match[1]), name = path.basename(match[2]), args = match[3];
    if (pid === selfPid) continue;
    const nativeHeavy = /^(?:swift|swift-frontend|xcodebuild|xcodegen|clang|clang\+\+|ld|metal|actool|ibtoold)$/.test(name);
    const wrapper = /(?:^|\s)(?:scripts\/heavy-lock\.sh|scripts\/tdd\/heavy-lock\.py)(?:\s|$)/.test(args);
    const nodeHeavy = name === 'node' && /(?:scripts\/tdd\/(?:unit-lane|app-lane|trash-lane)\.mjs|node --test)/.test(args);
    if (nativeHeavy || wrapper || nodeHeavy) found.push(`${pid}:${name}`);
  }
  return found;
}
export function readCompetingHeavyProcesses(ps = process.env.OWNER_GATES_PS || '/bin/ps') {
  const result = spawnSync(ps, ['-axo', 'pid=,comm=,args='], {encoding:'utf8', timeout:5000, killSignal:'SIGKILL', maxBuffer:16*1024*1024});
  return result.status === 0 ? competingHeavyProcesses(result.stdout) : null;
}

async function main() {
  const [cmd, ...args] = process.argv.slice(2);
  if (cmd === 'select') {
    let files, decision;
    try { ({ files, decision } = selectRange(...args)); } catch (error) {
      console.error(`owner-gates-tools select: ${error.message}`);
      process.exitCode = 2;
      return;
    }
    for (const [key, value] of Object.entries(selectSuites(files))) console.log(`${key}=${value ? 1 : 0}`);
    console.log(`app-facing=${decision.mustRun ? 1 : 0}`);
    console.error(`app-facing-reason=${decision.reason.replace(/[\r\n]+/g, ' ')}`);
  } else if (cmd === 'fact') {
    const [lane, code, log, diff] = args;
    console.log(failureFact(lane, Number(code), fs.readFileSync(log, 'utf8'), parseNulPaths(fs.readFileSync(diff, 'utf8'))));
  } else if (cmd === 'rerun-plan') {
    const [log, diff, root] = args;
    const plan = rerunPlan(fs.readFileSync(log, 'utf8'), parseNulPaths(fs.readFileSync(diff, 'utf8')), root);
    if (!plan.rerun) { console.log(`skip ${plan.reason}`); return; }
    console.log('run');
    for (const file of plan.files) console.log(`file ${file}`);
    for (const t of plan.tests) console.log(`test ${t.file} :: ${t.name}`);
  } else if (cmd === 'preflight') {
    const [wt, script, mode] = args;
    let own = false;
    try { own = fs.realpathSync(script) === fs.realpathSync(path.join(wt, '.agents/skills/mado-delegator/scripts/owner-gates.sh')); }
    catch { own = false; }
    let playwright = false;
    if (fs.existsSync(path.join(wt, 'node_modules/playwright'))) {
      try {
        const imported = await import(path.join(wt, 'node_modules/playwright/index.mjs'));
        playwright = fs.existsSync(imported.chromium.executablePath());
      } catch { playwright = false; }
    }
    const lock = process.env.MADO_HEAVY_LOCK ?? path.join(process.env.HOME, '.mado/locks/heavy.lock');
    const inspected = inspectLock(lock);
    const reason = preflight({scriptsOwn:own, nodeModules:fs.existsSync(path.join(wt, 'node_modules')),
      playwright, holder:inspected.holder, requirePrereqs:mode !== '--precheck'});
    if (reason) { console.log(`preflight: ${reason}`); process.exitCode = 2; }
    else {
      if (inspected.staleRecords) console.log(`preflight: stale-owner-records=${inspected.staleRecords}`);
      console.log('preflight: ok');
    }
  } else if (cmd === 'node-suites') {
    const [wt] = args;
    const {files, excepted} = nodeLaneFiles(wt, null, readExceptions(NODE_LANE_EXCEPTIONS));
    if (!files.length) throw new Error('node lane matched no test files');
    console.log(`excepted=${excepted.length} (${excepted.join(', ') || 'none'})`);
    for (const file of files) console.log(file);
  } else if (cmd === 'precheck-node-suites') {
    const [wt, diff] = args;
    const changed = parseNulPaths(fs.readFileSync(diff, 'utf8'));
    const {selected, total} = precheckNodeFiles(wt, changed);
    console.log(`partial ${selected.length}/${total}`);
    for (const {file, reasons} of selected) {
      if (file.includes('\n') || reasons.some(reason => reason.includes('\n'))) throw new Error('newline in Node selection');
      console.log(`file ${file}`);
      console.log(`reason ${reasons.join('; ')}`);
    }
  } else if (cmd === 'source-scans') {
    const [wt] = args;
    const missing = SOURCE_SCANS.filter(file => !fs.existsSync(path.join(wt, file)));
    if (missing.length) { for (const file of missing) console.error(`missing source scan: ${file}`); process.exitCode = 2; return; }
    for (const file of SOURCE_SCANS) console.log(file);
  } else if (cmd === 'load-preflight') {
    let verdict;
    try { verdict = loadVerdict(readFacts(), loadThresholds()); }
    catch (error) { console.log(`refuse: ${error.message}`); process.exitCode = 2; return; }
    console.log(verdict.line);
    // i760-fix1 L1: a run with a threshold set by environment says which limits were in force.
    if (Object.values(LOAD_THRESHOLDS).some(({env}) => (process.env[env] ?? '') !== '')) {
      const t = loadThresholds();
      console.log(`limits=${t.maxLoad.value}/${t.minMemFree.value}%/${t.maxPressure.value}`);
    }
    const competing = readCompetingHeavyProcesses();
    console.log(`competing-heavy=${competing === null ? 'unknown' : competing.join(',') || 'none'}`);
    if (competing === null) console.log('preflight-note: competing heavy process query unreadable');
    if (process.env.MADO_GATES_PREFLIGHT === 'off') console.log('preflight-guard=off');
    for (const note of verdict.notes) console.log(note);
    if (verdict.refuse && process.env.MADO_GATES_PREFLIGHT !== 'off') { console.log(`refuse: ${verdict.refuse}`); process.exitCode = 2; }
  } else if (cmd === 'ci-gaps') {
    const [wt] = args;
    const dir = path.join(wt, '.github/workflows');
    const texts = fs.readdirSync(dir).filter(f => /\.ya?ml$/.test(f)).sort().map(f => fs.readFileSync(path.join(dir, f), 'utf8'));
    const lines = prClassGaps(wt, texts, readExceptions(NODE_LANE_EXCEPTIONS), readPending(NODE_LANE_CI_PENDING));
    for (const line of lines) console.log(line);
    if (lines.length) process.exitCode = 1;
  } else { console.error('usage: owner-gates-tools.mjs select|fact|rerun-plan|preflight|node-suites|precheck-node-suites|source-scans|load-preflight|ci-gaps'); process.exitCode = 2; }
}
// #1206 fix1 M1: real paths on both sides (the hosted-preaudit.mjs check), so a symlinked path runs the CLI with or
// without --preserve-symlinks-main instead of exiting 0 with no output.
const realPath = file => { try { return fs.realpathSync(file); } catch { return path.resolve(file); } };
if (process.argv[1] && realPath(process.argv[1]) === realPath(fileURLToPath(import.meta.url))) await main();

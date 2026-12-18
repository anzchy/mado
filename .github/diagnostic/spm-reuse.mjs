import fs from 'node:fs';
import path from 'node:path';
import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';

const SHA = /^[0-9a-f]{40}$/;
const ATOMIC = ['--enable-code-coverage', '-Xswiftc', '-Xllvm', '-Xswiftc', '-instrprof-atomic-counter-update-all',
  '-Xswiftc', '-enable-incremental-file-hashing'];
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const equal = (a, b) => isDeepStrictEqual(a, b);
const inside = (parent, child) => child === parent || child.startsWith(parent + path.sep);
function headOK(head) { if (!SHA.test(head ?? '')) throw new Error('head must be a full immutable SHA'); }
function textOK(value, name) { if (typeof value !== 'string' || !value.trim()) throw new Error(name + ' is required'); }

export function planDiagnostic({ head, arch, xcode, swift, sdk, scratch, output }) {
  headOK(head);
  for (const [name, value] of Object.entries({ arch, xcode, swift, sdk, scratch, output })) textOK(value, name);
  if (![scratch, output].every(p => path.isAbsolute(p) && path.normalize(p) === p) ||
      inside(scratch, output) || inside(output, scratch)) throw new Error('scratch/output paths overlap or are invalid');
  const host = { arch, xcode, swift, sdk };
  const common = ['--package-path', 'Packages/MadoKit', '--scratch-path', scratch, ...ATOMIC];
  const groupPaths = { macui: path.join(output, 'macui'), 'non-ui': path.join(output, 'non-ui') };
  const run = (name, skip, serial) => ['swift', 'test', ...common, '--skip-build',
    ...(serial ? ['--no-parallel'] : []), '--skip', skip, '--xunit-output', path.join(groupPaths[name], 'xunit.xml')];
  return { head, host, scratch, output, groupPaths,
    build: ['swift', 'build', ...common, '--build-tests'],
    groups: { macui: run('macui', '(MadoCoreTests|MadoApplicationTests|MadoInfrastructureTests)\\.', true),
      'non-ui': run('non-ui', 'MadoMacUITests\\.', false) } };
}

function inventory(root) {
  const files = [];
  function visit(dir, rel = '') {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const name = rel ? rel + '/' + entry.name : entry.name;
      const absolute = path.join(dir, entry.name);
      const stat = fs.lstatSync(absolute);
      if (stat.isDirectory()) { visit(absolute, name); continue; }
      if (stat.isSymbolicLink()) {
        const target = fs.readlinkSync(absolute);
        if (path.isAbsolute(target) || !inside(root, path.resolve(path.dirname(absolute), target)))
          throw new Error('escaping link: ' + name);
        files.push({ path: name, type: 'symlink', target, mode: stat.mode & 0o777 });
      } else if (stat.isFile()) {
        files.push({ path: name, type: 'file', size: stat.size, sha256: hash(fs.readFileSync(absolute)), mode: stat.mode & 0o777 });
      } else throw new Error('unsupported product entry: ' + name);
    }
  }
  visit(root);
  return files.sort((a, b) => a.path.localeCompare(b.path));
}

export function freezeProduct(root, { head, host, binary }) {
  headOK(head);
  if (!host || !['arch', 'xcode', 'swift', 'sdk'].every(k => typeof host[k] === 'string' && host[k].trim()))
    throw new Error('host toolchain identity is incomplete');
  if (!path.isAbsolute(root) || !fs.statSync(root).isDirectory()) throw new Error('product root is invalid');
  if (typeof binary !== 'string' || !binary || path.isAbsolute(binary) ||
      binary.split('/').some(part => !part || part === '.' || part === '..')) throw new Error('unsafe binary path');
  const files = inventory(root);
  const executable = files.find(f => f.path === binary);
  if (!executable || executable.type !== 'file' || !(executable.mode & 0o111))
    throw new Error('binary missing or executable mode mismatch');
  return { schemaVersion: 1, head, host: structuredClone(host), binary,
    binarySha256: executable.sha256, files };
}

export function verifyProduct(root, manifest, { head, host }) {
  if (!manifest || !Array.isArray(manifest.files)) throw new Error('product manifest missing');
  const seen = new Set();
  for (const file of manifest.files) {
    if (typeof file?.path !== 'string' || path.isAbsolute(file.path) ||
        file.path.split('/').some(part => !part || part === '.' || part === '..'))
      throw new Error('unsafe manifest path');
    if (seen.has(file.path)) throw new Error('duplicate product path: ' + file.path);
    seen.add(file.path);
  }
  if (head !== manifest.head) throw new Error('head mismatch');
  if (!equal(host, manifest.host)) throw new Error('host toolchain mismatch');
  if (!equal(freezeProduct(root, { head, host, binary: manifest.binary }), manifest))
    throw new Error('product hash, mode, link or file set mismatch');
  return true;
}

function ids(values, label) {
  if (!Array.isArray(values)) throw new Error(label + ' inventory missing');
  const seen = new Set();
  for (const id of values) {
    if (typeof id !== 'string' || !id.trim()) throw new Error(label + ' empty ID');
    if (seen.has(id)) throw new Error('duplicate ' + label + ' ID: ' + id);
    seen.add(id);
  }
  return seen;
}

export function compareTests(binaryIDs, groups) {
  const binary = ids(binaryIDs, 'binary');
  if (!binary.size) throw new Error('empty binary inventory');
  if (!groups || !equal(Object.keys(groups).sort(), ['macui', 'non-ui'])) throw new Error('exactly two groups required');
  const macui = ids(groups.macui, 'MacUI'), nonUI = ids(groups['non-ui'], 'non-UI');
  if (!macui.size || !nonUI.size) throw new Error('empty test group');
  for (const id of macui) if (nonUI.has(id)) throw new Error('duplicate group ID: ' + id);
  for (const id of macui) if (!id.startsWith('MadoMacUITests.')) throw new Error('unknown MacUI ID: ' + id);
  for (const id of nonUI) if (id.startsWith('MadoMacUITests.')) throw new Error('unknown non-UI ID: ' + id);
  const union = new Set([...macui, ...nonUI]);
  for (const id of union) if (!binary.has(id)) throw new Error('unknown test ID: ' + id);
  for (const id of binary) if (!union.has(id)) throw new Error('missing test ID: ' + id);
  return true;
}

export function verifyGroup(evidence) {
  const { expected, actual, firstExit, attempts, timedOut, cancelled, cleanupExit, profileCreatedAt,
    runStartedAt, runEndedAt, profileBinaryHash, binaryHash, xunitComplete } = evidence ?? {};
  if (timedOut) throw new Error('test timeout');
  if (cancelled) throw new Error('test cancelled');
  if (cleanupExit !== 0) throw new Error('cleanup failed');
  if (firstExit !== 0 || attempts !== 1) throw new Error('first failure or retry');
  if (!xunitComplete) throw new Error('xUnit incomplete');
  if (!profileBinaryHash || profileBinaryHash !== binaryHash) throw new Error('profile binary mismatch');
  if (![profileCreatedAt, runStartedAt, runEndedAt].every(Number.isFinite) ||
      profileCreatedAt < runStartedAt || profileCreatedAt > runEndedAt || runEndedAt <= runStartedAt)
    throw new Error('stale or invalid profile time');
  if (!Array.isArray(actual) || !actual.length) throw new Error('no actual test execution');
  const wanted = ids(expected?.map(row => row.id), 'expected'), got = ids(actual.map(row => row.id), 'actual');
  for (const id of got) if (!wanted.has(id)) throw new Error('unknown actual test ID: ' + id);
  for (const id of wanted) if (!got.has(id)) throw new Error('missing actual test ID: ' + id);
  const sort = rows => [...rows].sort((a, b) => a.id.localeCompare(b.id));
  if (!equal(sort(actual), sort(expected))) throw new Error('test status or reason mismatch');
  return true;
}

export function summarizeTiming(t) {
  for (const name of ['queue', 'build', 'archive', 'transfer', 'restore', 'macui', 'nonUI', 'coverageMacui', 'coverageNonUI', 'aggregate'])
    if (!Number.isFinite(t?.[name]) || t[name] < 0) throw new Error('invalid ' + name + ' timing');
  return { criticalPathSeconds: t.queue + t.build + t.archive + t.transfer + t.restore +
      Math.max(t.macui + t.coverageMacui, t.nonUI + t.coverageNonUI) + t.aggregate,
    occupiedMacSeconds: t.build + t.archive + 2 * t.restore + t.macui + t.nonUI +
      t.coverageMacui + t.coverageNonUI + t.aggregate };
}

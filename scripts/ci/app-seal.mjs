#!/usr/bin/env node
// #1140: seal the built App products once, verify them on every group runner. The manifest records every entry under
// the root with its type, permission bits, size, sha256 (files) or link target (symlinks), so a restore that drops an
// executable bit, turns a symlink into a copy, or changes, adds or loses a file is refused. Symlinks must stay relative
// and inside the root, and every file must have one link, so the tree can move between runners unchanged.
//
//   app-seal.mjs seal --root <dir> --out <manifest.json>
//   app-seal.mjs verify --root <dir> --manifest <manifest.json>
import { createHash } from 'node:crypto';
import { lstatSync, readdirSync, readFileSync, readlinkSync, writeFileSync, mkdirSync, realpathSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MANIFEST_KIND = 'mado-app-products-manifest';
const fail = message => { throw new Error(`app-seal: ${message}`); };
const fileSha = file => createHash('sha256').update(readFileSync(file)).digest('hex');

function walk(root) {
  const entries = [];
  const visit = rel => {
    for (const name of readdirSync(path.join(root, rel)).sort()) {
      const child = rel ? `${rel}/${name}` : name;
      const full = path.join(root, child);
      const stat = lstatSync(full);
      const mode = stat.mode & 0o7777;
      if (stat.isSymbolicLink()) entries.push({ path: child, type: 'symlink', target: readlinkSync(full) });
      else if (stat.isDirectory()) { entries.push({ path: child, type: 'dir', mode }); visit(child); }
      else if (stat.isFile()) entries.push({ path: child, type: 'file', mode, size: stat.size, nlink: stat.nlink, full });
      else entries.push({ path: child, type: 'special' });
    }
  };
  visit('');
  return entries;
}

/** Manifest of the tree; refuses entries that would not survive a move between runners. */
export function sealTree(root) {
  const entries = walk(root).map(entry => {
    if (entry.type === 'special') fail(`unsupported entry ${entry.path}`);
    if (entry.type === 'symlink') {
      const resolved = path.posix.normalize(path.posix.join(path.posix.dirname(entry.path), entry.target));
      if (path.posix.isAbsolute(entry.target) || resolved === '..' || resolved.startsWith('../'))
        fail(`symlink ${entry.path} -> ${entry.target} leaves the sealed root`);
      return entry;
    }
    if (entry.type === 'file') {
      if (entry.nlink !== 1) fail(`hard-linked file ${entry.path}`);
      return { path: entry.path, type: 'file', mode: entry.mode, size: entry.size, sha256: fileSha(entry.full) };
    }
    return entry;
  });
  if (!entries.some(entry => entry.type === 'file')) fail('nothing to seal');
  return { version: 1, kind: MANIFEST_KIND, entries };
}

/** Every difference between the tree and the manifest; empty when the restore is exact. */
export function verifyTree(root, manifest) {
  if (!manifest || manifest.version !== 1 || manifest.kind !== MANIFEST_KIND || !Array.isArray(manifest.entries))
    return ['manifest is not a version 1 App products manifest'];
  const problems = [];
  let actual;
  try { actual = new Map(walk(root).map(entry => [entry.path, entry])); }
  catch (error) { return [`cannot read ${root}: ${error.message}`]; }
  const expected = new Map(manifest.entries.map(entry => [entry.path, entry]));
  if (expected.size !== manifest.entries.length) problems.push('manifest lists a path twice');
  for (const [rel, want] of expected) {
    const have = actual.get(rel);
    if (!have) { problems.push(`${rel}: missing ${want.type}`); continue; }
    if (have.type !== want.type) { problems.push(`${rel}: expected ${want.type}, found ${have.type}`); continue; }
    if (want.type === 'symlink' && have.target !== want.target) problems.push(`${rel}: link target ${have.target}, sealed ${want.target}`);
    if (want.type !== 'symlink' && have.mode !== want.mode)
      problems.push(`${rel}: mode ${have.mode.toString(8)}, sealed ${want.mode.toString(8)}`);
    if (want.type === 'file') {
      if (have.nlink !== 1) problems.push(`${rel}: hard-linked after restore`);
      if (have.size !== want.size || fileSha(have.full) !== want.sha256) problems.push(`${rel}: content differs from the sealed file`);
    }
  }
  for (const [rel, have] of actual) if (!expected.has(rel)) problems.push(`unexpected ${have.type} ${rel}`);
  return problems;
}

function option(args, name) {
  const index = args.indexOf(name);
  if (index < 0 || index + 1 >= args.length) fail(`missing ${name}`);
  return args[index + 1];
}

export function main(argv = process.argv.slice(2), { stdout = text => process.stdout.write(text), stderr = text => process.stderr.write(text) } = {}) {
  const [command, ...args] = argv;
  const root = option(args, '--root');
  if (command === 'seal') {
    const manifest = sealTree(root);
    const out = option(args, '--out');
    mkdirSync(path.dirname(out), { recursive: true });
    writeFileSync(out, JSON.stringify(manifest) + '\n');
    const files = manifest.entries.filter(entry => entry.type === 'file');
    stdout(`app-seal: sealed ${files.length} files, ${manifest.entries.length - files.length} directories and links, ` +
      `${files.reduce((sum, entry) => sum + entry.size, 0)} bytes\n`);
    return 0;
  }
  if (command === 'verify') {
    const problems = verifyTree(root, JSON.parse(readFileSync(option(args, '--manifest'), 'utf8')));
    for (const problem of problems.slice(0, 50)) stderr(`app-seal: ${problem}\n`);
    if (problems.length > 50) stderr(`app-seal: … ${problems.length - 50} more\n`);
    if (problems.length) { stderr('app-seal: restored products differ from the sealed build\n'); return 1; }
    stdout('app-seal: restored products match the sealed manifest\n');
    return 0;
  }
  return fail('usage: app-seal.mjs seal|verify --root <dir> …');
}

// Real paths on both sides: run through a symlinked checkout, the CLI must still run rather than exit 0 silently.
const invokedDirectly = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (process.argv[1] && invokedDirectly()) {
  try { process.exitCode = main(); } catch (error) { process.stderr.write(`${error.message}\n`); process.exitCode = 1; }
}

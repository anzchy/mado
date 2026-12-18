// #1140 WI-2: the App products seal. Real trees on disk, shaped like Build/Products (an app bundle with an executable
// and a framework whose Versions/Current and top-level links are relative symlinks), moved with the same tar commands
// the workflow uses.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, chmodSync, symlinkSync, rmSync, linkSync, readFileSync, unlinkSync,
  copyFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { sealTree, verifyTree, MANIFEST_KIND } from './app-seal.mjs';

const script = fileURLToPath(new URL('./app-seal.mjs', import.meta.url));

function products() {
  const root = mkdtempSync(path.join(tmpdir(), 'app-seal-'));
  const debug = path.join(root, 'Build/Products/Debug');
  const macos = path.join(debug, 'Mado.app/Contents/MacOS');
  mkdirSync(macos, { recursive: true });
  writeFileSync(path.join(macos, 'Mado'), '#!/bin/sh\necho mado\n');
  chmodSync(path.join(macos, 'Mado'), 0o755);
  writeFileSync(path.join(debug, 'Mado.app/Contents/Info.plist'), '<plist/>\n');
  chmodSync(path.join(debug, 'Mado.app/Contents/Info.plist'), 0o644);
  const framework = path.join(debug, 'MadoKit.framework');
  mkdirSync(path.join(framework, 'Versions/A/Resources'), { recursive: true });
  writeFileSync(path.join(framework, 'Versions/A/MadoKit'), 'binary');
  chmodSync(path.join(framework, 'Versions/A/MadoKit'), 0o755);
  writeFileSync(path.join(framework, 'Versions/A/Resources/Info.plist'), '<plist/>\n');
  symlinkSync('A', path.join(framework, 'Versions/Current'));
  symlinkSync('Versions/Current/MadoKit', path.join(framework, 'MadoKit'));
  symlinkSync('Versions/Current/Resources', path.join(framework, 'Resources'));
  const tests = path.join(debug, 'MadoAppTests.xctest/Contents/MacOS');
  mkdirSync(tests, { recursive: true });
  writeFileSync(path.join(tests, 'MadoAppTests'), 'tests');
  chmodSync(path.join(tests, 'MadoAppTests'), 0o755);
  return { root, debug, macos, framework };
}

const moved = source => {
  const dir = mkdtempSync(path.join(tmpdir(), 'app-seal-tar-'));
  const archive = path.join(dir, 'app-products.tar');
  const target = path.join(dir, 'dd-ci');
  mkdirSync(target);
  const pack = spawnSync('tar', ['-cf', archive, '-C', source, 'Build/Products'], { env: { ...process.env, COPYFILE_DISABLE: '1' } });
  assert.equal(pack.status, 0, String(pack.stderr));
  const unpack = spawnSync('tar', ['-xpf', archive, '-C', target]);
  assert.equal(unpack.status, 0, String(unpack.stderr));
  return target;
};

test('the manifest records type, mode, size and sha256 for files and the target for links', () => {
  const { root } = products();
  const manifest = sealTree(root);
  assert.equal(manifest.version, 1);
  assert.equal(manifest.kind, MANIFEST_KIND);
  const at = rel => manifest.entries.find(entry => entry.path === rel);
  const exe = at('Build/Products/Debug/Mado.app/Contents/MacOS/Mado');
  assert.equal(exe.type, 'file');
  assert.equal(exe.mode, 0o755);
  assert.equal(exe.size, 20);
  assert.match(exe.sha256, /^[0-9a-f]{64}$/);
  assert.equal(at('Build/Products/Debug/Mado.app/Contents/Info.plist').mode, 0o644);
  assert.deepEqual(at('Build/Products/Debug/MadoKit.framework/Versions/Current'),
    { path: 'Build/Products/Debug/MadoKit.framework/Versions/Current', type: 'symlink', target: 'A' });
  assert.equal(at('Build/Products/Debug').type, 'dir');
  // Sorted and stable: sealing twice gives the same manifest.
  assert.deepEqual(sealTree(root), manifest);
  const paths = manifest.entries.map(entry => entry.path);
  assert.equal(new Set(paths).size, paths.length);
});

test('a tar move with the workflow commands verifies clean', () => {
  const { root } = products();
  const manifest = sealTree(root);
  assert.deepEqual(verifyTree(moved(root), manifest), []);
});

test('a lost executable bit is detected', () => {
  const { root } = products();
  const manifest = sealTree(root);
  const target = moved(root);
  chmodSync(path.join(target, 'Build/Products/Debug/Mado.app/Contents/MacOS/Mado'), 0o644);
  assert.deepEqual(verifyTree(target, manifest), ['Build/Products/Debug/Mado.app/Contents/MacOS/Mado: mode 644, sealed 755']);
});

test('a symlink restored as a copy, or pointing elsewhere, is detected', () => {
  const { root } = products();
  const manifest = sealTree(root);
  const target = moved(root);
  const link = path.join(target, 'Build/Products/Debug/MadoKit.framework/MadoKit');
  unlinkSync(link);
  copyFileSync(path.join(target, 'Build/Products/Debug/MadoKit.framework/Versions/A/MadoKit'), link);
  assert.deepEqual(verifyTree(target, manifest), ['Build/Products/Debug/MadoKit.framework/MadoKit: expected symlink, found file']);
  const current = path.join(target, 'Build/Products/Debug/MadoKit.framework/Versions/Current');
  unlinkSync(current);
  symlinkSync('A/Resources', current);
  assert.ok(verifyTree(target, manifest).includes('Build/Products/Debug/MadoKit.framework/Versions/Current: link target A/Resources, sealed A'));
});

test('changed, missing and unexpected entries are each detected', () => {
  const { root } = products();
  const manifest = sealTree(root);
  const target = moved(root);
  const debug = path.join(target, 'Build/Products/Debug');
  writeFileSync(path.join(debug, 'Mado.app/Contents/Info.plist'), '<plist>x</plist>\n');
  rmSync(path.join(debug, 'MadoAppTests.xctest/Contents/MacOS/MadoAppTests'));
  writeFileSync(path.join(debug, 'stray.txt'), 'x');
  assert.deepEqual(verifyTree(target, manifest).sort(), [
    'Build/Products/Debug/Mado.app/Contents/Info.plist: content differs from the sealed file',
    'Build/Products/Debug/MadoAppTests.xctest/Contents/MacOS/MadoAppTests: missing file',
    'unexpected file Build/Products/Debug/stray.txt',
  ]);
  // Same size, different bytes still fails: the digest, not only the size, is compared.
  const { root: other } = products();
  const sealed = sealTree(other);
  writeFileSync(path.join(other, 'Build/Products/Debug/MadoKit.framework/Versions/A/MadoKit'), 'BINARY');
  assert.deepEqual(verifyTree(other, sealed), ['Build/Products/Debug/MadoKit.framework/Versions/A/MadoKit: content differs from the sealed file']);
});

test('a hard link appearing after restore is detected', () => {
  const { root } = products();
  const manifest = sealTree(root);
  const target = moved(root);
  linkSync(path.join(target, 'Build/Products/Debug/Mado.app/Contents/Info.plist'), path.join(target, '..', 'extra-link'));
  assert.ok(verifyTree(target, manifest).includes('Build/Products/Debug/Mado.app/Contents/Info.plist: hard-linked after restore'));
});

test('a missing root or a malformed manifest fails closed', () => {
  const { root } = products();
  const manifest = sealTree(root);
  assert.match(verifyTree(path.join(root, 'nope'), manifest)[0], /^cannot read/);
  assert.deepEqual(verifyTree(root, { ...manifest, kind: 'other' }), ['manifest is not a version 1 App products manifest']);
  assert.deepEqual(verifyTree(root, null), ['manifest is not a version 1 App products manifest']);
  assert.ok(verifyTree(root, { ...manifest, entries: [...manifest.entries, manifest.entries[0]] }).includes('manifest lists a path twice'));
});

test('sealing refuses trees that would not move intact', () => {
  const absolute = products();
  symlinkSync('/usr/bin/true', path.join(absolute.debug, 'abs'));
  assert.throws(() => sealTree(absolute.root), /leaves the sealed root/);
  const escaping = products();
  symlinkSync('../../../../outside', path.join(escaping.debug, 'up'));
  assert.throws(() => sealTree(escaping.root), /leaves the sealed root/);
  const hard = products();
  linkSync(path.join(hard.macos, 'Mado'), path.join(hard.debug, 'Mado-copy'));
  assert.throws(() => sealTree(hard.root), /hard-linked file/);
  const empty = mkdtempSync(path.join(tmpdir(), 'app-seal-empty-'));
  mkdirSync(path.join(empty, 'Build/Products'), { recursive: true });
  assert.throws(() => sealTree(empty), /nothing to seal/);
  const fifo = products();
  assert.equal(spawnSync('mkfifo', [path.join(fifo.debug, 'pipe')]).status, 0);
  assert.throws(() => sealTree(fifo.root), /unsupported entry/);
});

test('the CLI seals, verifies clean, and exits non-zero on a mismatch', () => {
  const { root } = products();
  const out = path.join(mkdtempSync(path.join(tmpdir(), 'app-seal-cli-')), 'manifest/products.json');
  const cli = args => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
  const sealed = cli(['seal', '--root', root, '--out', out]);
  assert.equal(sealed.status, 0, sealed.stderr);
  assert.match(sealed.stdout, /^app-seal: sealed 5 files, \d+ directories and links, \d+ bytes$/m);
  assert.ok(existsSync(out));
  assert.equal(JSON.parse(readFileSync(out, 'utf8')).kind, MANIFEST_KIND);
  const target = moved(root);
  const ok = cli(['verify', '--root', target, '--manifest', out]);
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, /restored products match the sealed manifest/);
  chmodSync(path.join(target, 'Build/Products/Debug/MadoAppTests.xctest/Contents/MacOS/MadoAppTests'), 0o600);
  const bad = cli(['verify', '--root', target, '--manifest', out]);
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, /MadoAppTests: mode 600, sealed 755/);
  assert.match(bad.stderr, /restored products differ from the sealed build/);
  assert.notEqual(cli(['verify', '--root', target]).status, 0, 'missing --manifest');
  assert.notEqual(cli(['bogus', '--root', target]).status, 0);
});

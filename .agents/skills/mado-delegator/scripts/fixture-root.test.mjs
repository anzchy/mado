import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { FIXTURE_ROOT_ENV, cacheFixtureDir, isUnder, resolveFixtureRoot } from './fixture-root.mjs';

// #1159: the skill-script tests take their fixture root from one helper. It must find a writable root whose real path
// is outside /tmp, /private/tmp and the checkout, in this order: the override, os.tmpdir(), RUNNER_TEMP, the cache dir.
const here = path.dirname(fileURLToPath(import.meta.url));
const helperURL = pathToFileURL(path.join(here, 'fixture-root.mjs')).href;
const checkout = fs.realpathSync(spawnSync('git', ['rev-parse', '--show-toplevel'], { cwd: here, encoding: 'utf8' }).stdout.trim());
// The tests' own scratch lives where the cache fallback lives (both mappings are pinned in a test below). No platform
// branch on darwin here: ci-gaps would treat the file as macOS-only, and CI runs it on Ubuntu.
const cacheBase = cacheFixtureDir(os.homedir(), process.platform);
const literalTmp = p => ['/tmp', '/private/tmp'].some(t => p === t || p.startsWith(`${t}/`));
let scratchBase;
before(() => {
  fs.mkdirSync(cacheBase, { recursive: true, mode: 0o700 });
  scratchBase = fs.realpathSync(cacheBase);
  assert.ok(!literalTmp(scratchBase), `the test scratch base ${scratchBase} is under /tmp; HOME must be outside /tmp`);
});
function scratch(t) {
  const dir = fs.mkdtempSync(path.join(scratchBase, 'fixture-root-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}
const mkdir = (...parts) => { const d = path.join(...parts); fs.mkdirSync(d, { recursive: true }); return fs.realpathSync(d); };
const refused = (fn, re) => assert.throws(fn, err => { assert.match(err.message, re); return true; });

test('#1159 isUnder compares by path component: /tmp-x is not under /tmp', () => {
  assert.equal(isUnder('/tmp', '/tmp'), true);
  assert.equal(isUnder('/tmp/a/b', '/tmp'), true);
  assert.equal(isUnder('/private/tmp/a', '/private/tmp'), true);
  assert.equal(isUnder('/tmp-x', '/tmp'), false);
  assert.equal(isUnder('/tmp-x/a', '/tmp'), false);
  assert.equal(isUnder('/private/tmpfoo', '/private/tmp'), false);
  assert.equal(isUnder('/var/tmp', '/tmp'), false);
});

test('#1159 the cache dir is ~/.cache/mado-test-fixtures on Linux and ~/Library/Caches/mado-test-fixtures on macOS', () => {
  assert.equal(cacheFixtureDir('/home/u', 'linux'), '/home/u/.cache/mado-test-fixtures');
  assert.equal(cacheFixtureDir('/Users/u', 'darwin'), '/Users/u/Library/Caches/mado-test-fixtures');
});

test('#1159 AC-1 TMPDIR=/tmp and RUNNER_TEMP unset: the root is the cache dir, created 0700, outside /tmp', t => {
  const home = mkdir(scratch(t), 'home');
  for (const platform of ['linux', 'darwin']) {
    const want = cacheFixtureDir(home, platform);
    const r = resolveFixtureRoot({ env: {}, tmpdir: '/tmp', home, platform });
    assert.equal(r.root, want);
    assert.equal(r.source, 'cache');
    assert.equal(fs.statSync(want).mode & 0o777, 0o700);
    assert.ok(!literalTmp(r.root), r.root);
    // os.tmpdir() was checked and refused first, naming /tmp.
    assert.match(r.checked.map(c => `${c.source} ${c.path}: ${c.reason ?? 'ok'}`).join('\n'), /os\.tmpdir\(\) \/tmp: .*under \/(private\/)?tmp/);
  }
});

test('#1159 AC-1 a real child process with TMPDIR=/tmp and no RUNNER_TEMP gets the real cache dir', () => {
  const env = { ...process.env, TMPDIR: '/tmp' };
  delete env.RUNNER_TEMP;
  delete env[FIXTURE_ROOT_ENV];
  const script = `import(${JSON.stringify(helperURL)}).then(m => { const r = m.resolveFixtureRoot(); process.stdout.write(JSON.stringify(r)); })`;
  const r = spawnSync(process.execPath, ['-e', script], { env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const got = JSON.parse(r.stdout);
  assert.equal(got.root, fs.realpathSync(cacheBase));
  assert.equal(got.source, 'cache');
  assert.ok(!literalTmp(got.root), got.root);
});

test('#1159 the override is used when valid, ahead of a valid os.tmpdir()', t => {
  const s = scratch(t);
  const over = mkdir(s, 'over');
  const r = resolveFixtureRoot({ env: { [FIXTURE_ROOT_ENV]: over }, tmpdir: mkdir(s, 'tmpdir'), home: mkdir(s, 'home') });
  assert.deepEqual([r.root, r.source], [over, FIXTURE_ROOT_ENV]);
});

test('#1159 an empty override counts as unset', t => {
  const s = scratch(t);
  const tmp = mkdir(s, 'tmpdir');
  const r = resolveFixtureRoot({ env: { [FIXTURE_ROOT_ENV]: '' }, tmpdir: tmp, home: mkdir(s, 'home') });
  assert.deepEqual([r.root, r.source], [tmp, 'os.tmpdir()']);
});

test('#1159 an invalid override fails fast naming it, with no fallback to a valid os.tmpdir()', t => {
  const s = scratch(t);
  const tmpdir = mkdir(s, 'tmpdir');
  const home = mkdir(s, 'home');
  const link = path.join(s, 'link-to-tmp');
  fs.symlinkSync('/tmp', link);
  const ro = mkdir(s, 'read-only');
  fs.chmodSync(ro, 0o555);
  t.after(() => { if (fs.existsSync(ro)) fs.chmodSync(ro, 0o755); }); // after hooks run in order: scratch may be gone
  const cases = [
    ['/tmp', /under \/(private\/)?tmp/],
    [link, /under \/(private\/)?tmp/],
    [path.join(s, 'nope'), /does not exist/],
    [ro, /not writable/],
    ['relative/dir', /not an absolute path/],
    [checkout, /inside the checkout/],
  ];
  for (const [value, reason] of cases) {
    refused(() => resolveFixtureRoot({ env: { [FIXTURE_ROOT_ENV]: value }, tmpdir, home }),
      new RegExp(`${FIXTURE_ROOT_ENV}=${value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}[^\\n]*${reason.source}`));
  }
  assert.deepEqual(fs.readdirSync(ro), [], 'the writability probe left something behind');
  assert.equal(fs.existsSync(cacheFixtureDir(home, process.platform)), false, 'an invalid override still created the cache dir');
});

test('#1159 os.tmpdir() is used when valid; the cache dir is not created', t => {
  const s = scratch(t);
  const tmp = mkdir(s, 'tmpdir');
  const home = mkdir(s, 'home');
  const r = resolveFixtureRoot({ env: { RUNNER_TEMP: mkdir(s, 'runner') }, tmpdir: tmp, home });
  assert.deepEqual([r.root, r.source], [tmp, 'os.tmpdir()']);
  assert.equal(fs.existsSync(cacheFixtureDir(home, process.platform)), false);
});

test('#1159 RUNNER_TEMP is used when os.tmpdir() is /tmp', t => {
  const s = scratch(t);
  const runner = mkdir(s, 'runner');
  const r = resolveFixtureRoot({ env: { RUNNER_TEMP: runner }, tmpdir: '/tmp', home: mkdir(s, 'home') });
  assert.deepEqual([r.root, r.source], [runner, 'RUNNER_TEMP']);
});

test('#1159 a /tmp-x sibling is accepted and a child of the tmp root is refused (by component)', t => {
  const s = scratch(t);
  const tmpRoot = mkdir(s, 'tmp');
  const sibling = mkdir(s, 'tmp-x');
  const child = mkdir(s, 'tmp', 'sub');
  const home = mkdir(s, 'home');
  const ok = resolveFixtureRoot({ env: {}, tmpdir: sibling, home, tmpRoots: [tmpRoot] });
  assert.deepEqual([ok.root, ok.source], [sibling, 'os.tmpdir()']);
  const fallback = resolveFixtureRoot({ env: { RUNNER_TEMP: sibling }, tmpdir: child, home, tmpRoots: [tmpRoot] });
  assert.deepEqual([fallback.root, fallback.source], [sibling, 'RUNNER_TEMP']);
  assert.match(fallback.checked[1].reason, new RegExp(`under ${tmpRoot.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
});

test('#1159 a root inside the checkout is refused by default and the next candidate wins', t => {
  const s = scratch(t);
  const runner = mkdir(s, 'runner');
  const r = resolveFixtureRoot({ env: { RUNNER_TEMP: runner }, tmpdir: here, home: mkdir(s, 'home') });
  assert.deepEqual([r.root, r.source], [runner, 'RUNNER_TEMP']);
  assert.match(r.checked.find(c => c.source === 'os.tmpdir()').reason, /inside the checkout/);
});

test('#1159 every candidate refused: a loud error naming each path and why, and nothing created under /tmp', () => {
  const cacheUnderTmp = cacheFixtureDir('/tmp', 'linux');
  const existed = fs.existsSync(cacheUnderTmp);
  let message = '';
  assert.throws(() => resolveFixtureRoot({ env: { RUNNER_TEMP: '/private/tmp' }, tmpdir: '/tmp', home: '/tmp', platform: 'linux' }),
    err => { message = err.message; return true; });
  assert.match(message, new RegExp(`${FIXTURE_ROOT_ENV}: unset`));
  assert.match(message, /os\.tmpdir\(\) \/tmp: [^\n]*under \/(private\/)?tmp/);
  assert.match(message, /RUNNER_TEMP \/private\/tmp: [^\n]*under \/(private\/)?tmp/);
  assert.match(message, /cache \/tmp\/\.cache\/mado-test-fixtures: [^\n]*under \/(private\/)?tmp/);
  assert.match(message, new RegExp(`set ${FIXTURE_ROOT_ENV}`));
  assert.equal(fs.existsSync(cacheUnderTmp), existed, 'the refused cache dir under /tmp was created');
});

test('#1159 RUNNER_TEMP unset and a missing home are named in the loud error', () => {
  let message = '';
  assert.throws(() => resolveFixtureRoot({ env: {}, tmpdir: '/tmp', home: '' }), err => { message = err.message; return true; });
  assert.match(message, /RUNNER_TEMP: unset/);
  assert.match(message, /cache: [^\n]*no home directory/);
});

// Found on the Linux host (no /private/tmp there): a path under a tmp root is refused as under /tmp before any
// existence check, so a missing /tmp path names the real reason.
test('#1159 a missing path under /tmp or /private/tmp is refused as under /tmp, not as missing', t => {
  const s = scratch(t);
  const tag = `${process.pid}-${Date.now()}`;
  for (const missing of [`/tmp/mado-i1159-missing-${tag}`, `/private/tmp/mado-i1159-missing-${tag}`, '/private/tmp']) {
    refused(() => resolveFixtureRoot({ env: { [FIXTURE_ROOT_ENV]: missing }, tmpdir: mkdir(s, 'tmpdir'), home: mkdir(s, 'home') }),
      new RegExp(`${FIXTURE_ROOT_ENV}=${missing.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}[^\\n]*under \\/(private\\/)?tmp`));
    const r = resolveFixtureRoot({ env: { RUNNER_TEMP: missing }, tmpdir: '/tmp', home: mkdir(s, 'home') });
    assert.match(r.checked.find(c => c.source === 'RUNNER_TEMP').reason, /under \/(private\/)?tmp/);
  }
});

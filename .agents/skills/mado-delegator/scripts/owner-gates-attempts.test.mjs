// #1119 D / #944: owner-gates.sh takes a bare prefix and never overwrites an earlier run's evidence.
// These cases stop before the worktree is read, so they need no gated fixture (owner-gates.helpers.mjs has that).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const owner = fileURLToPath(new URL('./owner-gates.sh', import.meta.url));

function outDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-gates-attempts-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function run(out, prefix, worktree = path.join(out, 'no-such-worktree')) {
  const env = { ...process.env, MADO_GATES_OUT: out, HOME: out };
  delete env.OWNER_GATES_ROLE;
  return spawnSync('/bin/zsh', [owner, worktree, 'fixture-sha', prefix], { env, encoding: 'utf8', timeout: 30_000 });
}

// The pre-fix script fails with zsh's own ENOENT text; the receipt plugin reads that phrase as a broken runner, so the
// assertions see it masked.
const said = r => `${r.stdout}${r.stderr}`.replace(/no such file or directory/gi, '<enoent>');

const snapshot = dir => Object.fromEntries(fs.readdirSync(dir, { recursive: true }).sort()
  .map(name => [name, fs.statSync(path.join(dir, name)).isFile() ? fs.readFileSync(path.join(dir, name), 'utf8') : '<dir>']));

test('1119 D a path-like or empty prefix exits 2 with a hint and writes nothing', t => {
  for (const prefix of ['i944/run', '/tmp/i944', '../i944', 'i944/', '.', '..', '']) {
    const out = outDir(t);
    const r = run(out, prefix);
    assert.equal(r.status, 2, `${JSON.stringify(prefix)}: ${said(r)}`);
    assert.match(said(r), /owner-gates: prefix .* is a bare name, not a path/, JSON.stringify(prefix));
    assert.match(said(r), /MADO_GATES_OUT=<dir>/, JSON.stringify(prefix));
    assert.deepEqual(fs.readdirSync(out), [], `${JSON.stringify(prefix)} wrote ${fs.readdirSync(out)}`);
  }
});

test('1119 D a second run with the same prefix is refused and leaves the first run byte for byte', t => {
  const out = outDir(t);
  const first = run(out, 'i1119');
  assert.equal(first.status, 2, said(first));
  const summary = path.join(out, 'i1119-summary.txt');
  assert.equal(fs.readFileSync(summary, 'utf8'), `no worktree ${path.join(out, 'no-such-worktree')}\n`);
  fs.writeFileSync(path.join(out, 'i1119-node.log'), 'first attempt node log\n');
  const before = snapshot(out);
  const second = run(out, 'i1119');
  assert.equal(second.status, 2, said(second));
  assert.match(said(second), /owner-gates: refused: .*i1119-summary\.txt.* exists from an earlier run/);
  assert.match(said(second), /new prefix/);
  assert.deepEqual(snapshot(out), before);
});

test('1119 D any earlier log under the prefix is enough to refuse, even without a summary', t => {
  for (const name of ['node.log', 'swift.log', 'apptests-retained.log', 'tdd-separation.json', 'diff.nul', 'node-rerun.log']) {
    const out = outDir(t);
    fs.writeFileSync(path.join(out, `i1119-${name}`), 'evidence\n');
    const before = snapshot(out);
    const r = run(out, 'i1119');
    assert.equal(r.status, 2, `${name}: ${said(r)}`);
    assert.match(said(r), new RegExp(`refused: .*i1119-${name.replace('.', '\\.')}`), name);
    assert.deepEqual(snapshot(out), before, name);
  }
});

test('1119 D another attempt prefix that only shares a stem is not a collision', t => {
  const out = outDir(t);
  fs.writeFileSync(path.join(out, 'i1119-a2-summary.txt'), 'second attempt\n');
  fs.writeFileSync(path.join(out, 'i11190-summary.txt'), 'another task\n');
  const r = run(out, 'i1119');
  assert.equal(r.status, 2, said(r));
  assert.doesNotMatch(said(r), /refused/);
  assert.match(fs.readFileSync(path.join(out, 'i1119-summary.txt'), 'utf8'), /^no worktree /);
  assert.equal(fs.readFileSync(path.join(out, 'i1119-a2-summary.txt'), 'utf8'), 'second attempt\n');
  const fresh = run(out, 'i1119-a3');
  assert.equal(fresh.status, 2, said(fresh));
  assert.doesNotMatch(said(fresh), /refused/);
});

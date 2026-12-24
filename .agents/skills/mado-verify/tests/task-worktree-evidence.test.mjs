import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// #901: evidence.mjs record writes the worktree path; check refuses a record checked in a pane home or copied
// from another worktree. Tasks dispatched before #901 finish where they are with --legacy-worktree (a warning).
const evidence = fileURLToPath(new URL('../scripts/evidence.mjs', import.meta.url));
const names = ['diffcheck', 'swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests', 'node', 'ledger', 'design', 'source-scans'];
const run = (cmd, args, cwd) => spawnSync(cmd, args, { cwd, encoding: 'utf8' });
const git = (cwd, ...args) => { const r = run('git', args, cwd); assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`); return r.stdout.trim(); };

function ensureReuseToolchain(t) {
  if (!spawnSync('xcodebuild', ['-version']).error && !spawnSync('swift', ['--version']).error) return;
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1210-toolchain-'));
  for (const [name, version] of [['xcodebuild', 'Xcode 0.0 (stand-in)'], ['swift', 'Swift version 0.0 (stand-in)']])
    fs.writeFileSync(path.join(bin, name), `#!/bin/sh\necho '${version}'\n`, { mode: 0o755 });
  const originalPath = process.env.PATH;
  process.env.PATH = `${bin}${path.delimiter}${originalPath}`;
  t.after(() => { process.env.PATH = originalPath; fs.rmSync(bin, { recursive: true, force: true }); });
}

function fixture(t) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i901-ev-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const home = path.join(root, 'main-checkout');
  fs.mkdirSync(home);
  git(home, 'init', '-q', '-b', 'main');
  git(home, 'config', 'user.email', 'fixture@example.invalid');
  git(home, 'config', 'user.name', 'Fixture');
  fs.writeFileSync(path.join(home, '.gitignore'), '.build/\n');
  fs.writeFileSync(path.join(home, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  git(home, 'add', '.gitignore', 'sample.test.swift');
  git(home, 'commit', '-qm', 'base');
  git(home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  // A worktree with one test-only commit on top of origin/main, as an implementer leaves it.
  const worktree = name => {
    const dir = path.join(root, name);
    git(home, 'worktree', 'add', '-q', '-b', `task/${name}`, dir, 'origin/main');
    fs.writeFileSync(path.join(dir, 'sample.test.swift'), 'func testTwo() { #expect(true) }\n');
    git(dir, 'commit', '-qam', 'change');
    return dir;
  };
  const record = (dir, pinned) => {
    const head = git(dir, 'rev-parse', 'HEAD');
    const source = path.join(root, `${path.basename(dir)}-input.json`);
    const base = pinned?.mergeBase ?? git(dir, 'merge-base', 'origin/main', head), mainTip = pinned?.mainTip ?? git(dir, 'rev-parse', 'origin/main');
    fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head, mainTip, mergeBase: base, integrity: 'none', byType: [], notVerified: ['none'],
      commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: names.map(name => ({ name, command: name, exitCode: 0 })) }));
    const r = run('node', [evidence, 'record', source], dir);
    assert.equal(r.status, 0, r.stderr);
    return { head, file: path.join(dir, '.build/mado-verify', `${head}.json`) };
  };
  const check = (dir, head, ...extra) => run('node', [evidence, 'check', '--head', head, '--issue', '648', '--worktree', dir, ...extra], root);
  return { root, worktree, record, check };
}

test('#901 record writes the worktree path; check passes in a task worktree', t => {
  const f = fixture(t);
  const wt = f.worktree('648-demo');
  const { head, file } = f.record(wt);
  assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).worktree, wt);
  const ok = f.check(wt, head);
  assert.equal(ok.status, 0, ok.stderr);
  assert.doesNotMatch(ok.stdout, /WARNING worktree/);
});

test('#1210 a pinned range survives unrelated main movement and rejects a hidden App prefix', t => {
  const f = fixture(t);
  const wt = f.worktree('648-range');
  const head = git(wt, 'rev-parse', 'HEAD');
  const base = git(wt, 'merge-base', 'origin/main', head);
  const range = path.join(path.dirname(evidence), 'verification-range.mjs');
  const resolve = run('node', [range, 'resolve', '--worktree', wt, '--head', head], wt);
  assert.equal(resolve.status, 0, resolve.stderr);
  const pin = JSON.parse(resolve.stdout);
  assert.deepEqual(pin, { mainTip: base, mergeBase: base, head, base });
  fs.writeFileSync(path.join(f.root, 'advance.txt'), 'unrelated');
  fs.writeFileSync(path.join(f.root, 'main-checkout', 'advance.txt'), 'unrelated');
  git(path.join(f.root, 'main-checkout'), 'add', 'advance.txt');
  git(path.join(f.root, 'main-checkout'), 'commit', '-qm', 'main advance');
  git(wt, 'update-ref', 'refs/remotes/origin/main', git(path.join(f.root, 'main-checkout'), 'rev-parse', 'HEAD'));
  const replay = run('node', [range, 'validate', '--worktree', wt, '--head', head, '--main-tip', pin.mainTip, '--merge-base', pin.mergeBase], wt);
  assert.equal(replay.status, 0, replay.stderr);
  assert.deepEqual(JSON.parse(replay.stdout), pin);
  const forged = run('node', [range, 'validate', '--worktree', wt, '--head', head, '--main-tip', pin.mainTip, '--merge-base', head], wt);
  assert.notEqual(forged.status, 0);
  assert.match(forged.stderr, /merge-base|common ancestor/i);
  const untrusted = run('node', [range, 'validate', '--worktree', wt, '--head', head, '--main-tip', head, '--merge-base', head], wt);
  assert.notEqual(untrusted.status, 0, 'a branch commit is not a trusted main snapshot');
  const malformed = run('node', [range, 'validate', '--worktree', wt, '--head', head, '--main-tip', 'not-a-commit', '--merge-base', pin.mergeBase], wt);
  assert.notEqual(malformed.status, 0);
});

test('#1210 recording and replay keep the pinned base after main absorbs a branch prefix', t => {
  const f = fixture(t), wt = f.worktree('648-absorbed');
  const mainTip = git(wt, 'rev-parse', 'origin/main');
  fs.mkdirSync(path.join(wt, 'App'));
  fs.writeFileSync(path.join(wt, 'App', 'A.swift'), 'changed');
  git(wt, 'add', 'App/A.swift'); git(wt, 'commit', '-qm', 'App prefix');
  const prefix = git(wt, 'rev-parse', 'HEAD');
  fs.writeFileSync(path.join(wt, 'docs.txt'), 'later');
  git(wt, 'add', 'docs.txt'); git(wt, 'commit', '-qm', 'later docs');
  const head = git(wt, 'rev-parse', 'HEAD');
  const pin = { mainTip, mergeBase: mainTip, head, base: mainTip };
  git(wt, 'update-ref', 'refs/remotes/origin/main', prefix);
  const saved = f.record(wt, pin);
  const record = JSON.parse(fs.readFileSync(saved.file, 'utf8'));
  assert.equal(record.base, mainTip);
  assert.equal(record.mainTip, mainTip);
  assert.equal(record.mergeBase, mainTip);
  assert.equal(f.check(wt, head).status, 0);
  const live = run('node', [path.join(path.dirname(evidence), 'verification-range.mjs'), 'resolve', '--worktree', wt, '--head', head], wt);
  assert.equal(live.status, 0, live.stderr);
  assert.equal(JSON.parse(live.stdout).mergeBase, prefix, 'a new round gets the new common ancestor');
  const forged = { ...record, mergeBase: prefix, base: prefix };
  fs.writeFileSync(saved.file, JSON.stringify(forged));
  const refused = f.check(wt, head);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /merge-base/);
});

test('#1210 a head with range support refuses an unpinned or forged ordinary record', t => {
  const f = fixture(t), wt = f.worktree('648-strict');
  const rel = '.agents/skills/mado-verify/scripts/verification-range.mjs';
  fs.mkdirSync(path.dirname(path.join(wt, rel)), { recursive: true });
  fs.copyFileSync(path.join(path.dirname(evidence), 'verification-range.mjs'), path.join(wt, rel));
  git(wt, 'add', rel); git(wt, 'commit', '-qm', 'range support');
  const head = git(wt, 'rev-parse', 'HEAD'), mainTip = git(wt, 'rev-parse', 'origin/main');
  const input = path.join(f.root, 'strict-input.json');
  const data = { issue: 648, task: 'i648', branch: 'test', head, integrity: 'none', byType: [], notVerified: ['none'],
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: names.map(name => ({ name, command: name, exitCode: 0 })) };
  const record = () => run('node', [evidence, 'record', input], wt);
  fs.writeFileSync(input, JSON.stringify(data));
  const missing = record();
  assert.notEqual(missing.status, 0);
  assert.match(missing.stderr, /requires pinned mainTip and mergeBase/);
  fs.writeFileSync(input, JSON.stringify({ ...data, mainTip, mergeBase: git(wt, 'rev-parse', 'HEAD~1') }));
  const forged = record();
  assert.notEqual(forged.status, 0);
  assert.match(forged.stderr, /merge-base/);
  fs.writeFileSync(input, JSON.stringify({ ...data, mainTip, mergeBase: mainTip }));
  assert.equal(record().status, 0);
});

test('#1210 check refuses a new-head record whose pin fields were deleted', t => {
  const f = fixture(t), wt = f.worktree('648-pin-deleted');
  const rel = '.agents/skills/mado-verify/scripts/verification-range.mjs';
  fs.mkdirSync(path.dirname(path.join(wt, rel)), { recursive: true });
  fs.copyFileSync(path.join(path.dirname(evidence), 'verification-range.mjs'), path.join(wt, rel));
  git(wt, 'add', rel); git(wt, 'commit', '-qm', 'range support');
  const { head, file } = f.record(wt);
  const oldShape = JSON.parse(fs.readFileSync(file, 'utf8'));
  delete oldShape.mainTip; delete oldShape.mergeBase;
  fs.writeFileSync(file, JSON.stringify(oldShape));
  const result = f.check(wt, head);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /pinned verification range missing for new head/);
});

test('#1210 linked reuse checks on a head with range support, but a forged link is refused', t => {
  ensureReuseToolchain(t);
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1210-linked-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const wt = path.join(root, '772-linked');
  fs.mkdirSync(wt);
  git(wt, 'init', '-q', '-b', 'main');
  git(wt, 'config', 'user.email', 'fixture@example.invalid');
  git(wt, 'config', 'user.name', 'Fixture');
  const verifyScripts = path.dirname(evidence);
  const delegatorScripts = fileURLToPath(new URL('../../mado-delegator/scripts/', import.meta.url));
  for (const name of ['gate-policy.mjs', 'evidence.mjs', 'tdd-separation.mjs', 'task-worktree.mjs', 'reuse-policy.mjs', 'reuse-check.mjs', 'reuse-allowlist.json', 'verification-range.mjs']) {
    const rel = `.agents/skills/mado-verify/scripts/${name}`;
    fs.mkdirSync(path.dirname(path.join(wt, rel)), { recursive: true });
    fs.copyFileSync(path.join(verifyScripts, name), path.join(wt, rel));
  }
  for (const name of ['rebase-verify.sh', 'rebase-verify-tree.py', 'scan-conflict-markers.py']) {
    const rel = `.agents/skills/mado-delegator/scripts/${name}`;
    fs.mkdirSync(path.dirname(path.join(wt, rel)), { recursive: true });
    fs.copyFileSync(path.join(delegatorScripts, name), path.join(wt, rel));
  }
  fs.writeFileSync(path.join(wt, 'feature.txt'), 'base\n');
  git(wt, 'add', '.'); git(wt, 'commit', '-qm', 'base');
  const oldBase = git(wt, 'rev-parse', 'HEAD');
  git(wt, 'update-ref', 'refs/remotes/origin/main', oldBase);
  git(wt, 'switch', '-qc', 'topic');
  fs.writeFileSync(path.join(wt, 'feature.txt'), 'topic\n');
  git(wt, 'commit', '-qam', 'topic');
  const oldHead = git(wt, 'rev-parse', 'HEAD');
  const localEvidence = path.join(wt, '.agents/skills/mado-verify/scripts/evidence.mjs');
  const commentUrl = 'https://github.com/anzchy/mado/issues/772#issuecomment-1';
  const gates = names.map(name => ({ name, command: name, exitCode: 0 }));
  const oldInput = path.join(root, 'old-input.json');
  fs.writeFileSync(oldInput, JSON.stringify({ issue: 772, task: 'fixture', branch: 'topic', head: oldHead,
    mainTip: oldBase, mergeBase: oldBase, gates, integrity: 'none', byType: [], notVerified: [], commentUrl }));
  const oldRecord = run('node', [localEvidence, 'record', oldInput], wt);
  assert.equal(oldRecord.status, 0, oldRecord.stderr);
  git(wt, 'switch', '-q', 'main');
  fs.mkdirSync(path.join(wt, 'docs'));
  fs.writeFileSync(path.join(wt, 'docs/note.md'), 'main advance\n');
  git(wt, 'add', 'docs/note.md'); git(wt, 'commit', '-qm', 'main advance');
  const newBase = git(wt, 'rev-parse', 'HEAD');
  git(wt, 'update-ref', 'refs/remotes/origin/main', newBase);
  git(wt, 'switch', '-q', 'topic'); git(wt, 'rebase', 'main');
  const newHead = git(wt, 'rev-parse', 'HEAD');
  const reuse = run('node', [path.join(wt, '.agents/skills/mado-verify/scripts/reuse-check.mjs'), oldBase, newBase, oldHead, newHead], wt);
  assert.equal(reuse.status, 0, reuse.stderr);
  assert.match(reuse.stdout, /^REUSE\b/);
  const old = JSON.parse(fs.readFileSync(path.join(wt, '.build/mado-verify', `${oldHead}.json`)));
  const linked = { issue: 772, task: 'fixture', branch: 'topic', head: newHead, base: newBase,
    link: { oldBase, newBase, oldHead, newHead }, gates: names.map(name =>
      name === 'swift' || name === 'lcov' ? { ...old.gates.find(g => g.name === name), reusedFrom: oldHead } : { name, command: name, exitCode: 0 }),
    integrity: 'none', byType: [], notVerified: [], commentUrl: 'https://github.com/anzchy/mado/issues/772#issuecomment-2' };
  const input = path.join(root, 'linked-input.json');
  fs.writeFileSync(input, JSON.stringify(linked));
  const recorded = run('node', [localEvidence, 'record', input], wt);
  assert.equal(recorded.status, 0, recorded.stderr);
  const recordFile = path.join(wt, '.build/mado-verify', `${newHead}.json`);
  const record = JSON.parse(fs.readFileSync(recordFile));
  assert.equal(record.mainTip, undefined);
  assert.equal(record.mergeBase, undefined);
  const check = () => run('node', [localEvidence, 'check', '--head', newHead, '--issue', '772', '--worktree', wt], wt);
  const valid = check();
  assert.equal(valid.status, 0, valid.stderr);
  fs.writeFileSync(recordFile, JSON.stringify({ ...record, link: { ...record.link, oldBase: newBase } }));
  const forged = check();
  assert.notEqual(forged.status, 0);
  assert.match(forged.stderr, /linked|reuse|base/i);
});

test('#901 check refuses a record in a pane home; --legacy-worktree turns it into a warning', t => {
  const f = fixture(t);
  const pane = f.worktree('gpt-imple-1');
  const { head } = f.record(pane);
  const refused = f.check(pane, head);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /pane home/);
  assert.match(refused.stderr, /--legacy-worktree/);
  const legacy = f.check(pane, head, '--legacy-worktree');
  assert.equal(legacy.status, 0, legacy.stderr);
  assert.match(legacy.stdout, /WARNING worktree .*pane home.*dispatched before #901/);
});

test('#901 check refuses a worktree holding a dispatch marker (a pane home under any name)', t => {
  const f = fixture(t);
  const wt = f.worktree('648-demo');
  const { head } = f.record(wt);
  fs.writeFileSync(path.join(wt, '.build/mado-verify/target-worktree'), '{}\n');
  const refused = f.check(wt, head);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /dispatch marker/);
});

test('#901 check refuses a record written in another worktree', t => {
  const f = fixture(t);
  const a = f.worktree('648-demo');
  const { head, file } = f.record(a);
  const b = path.join(f.root, '648-copy');
  git(a, 'worktree', 'add', '-q', '--detach', b, head);
  fs.mkdirSync(path.join(b, '.build/mado-verify'), { recursive: true });
  fs.copyFileSync(file, path.join(b, '.build/mado-verify', `${head}.json`));
  const refused = f.check(b, head);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /record was written in .*648-demo, not in .*648-copy/);
});

test('#901 a record without a worktree path (written before #901) passes with a warning', t => {
  const f = fixture(t);
  const wt = f.worktree('648-demo');
  const { head, file } = f.record(wt);
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  delete record.worktree;
  fs.writeFileSync(file, JSON.stringify(record));
  const ok = f.check(wt, head);
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, /WARNING worktree: the record has no worktree path/);
});

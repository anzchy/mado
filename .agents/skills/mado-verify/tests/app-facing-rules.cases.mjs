import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { appFacingAtCommits, RULES_PATH } from '../scripts/app-facing-rules.mjs';

const legacyPath = '.agents/skills/mado-delegator/scripts/owner-gates.sh';
const oldLegacyPath = `.agents/skills/${'pic' + 'see'}-delegator/scripts/owner-gates.sh`;
const declaration = "app_facing='^(App/|AppTests/|project\\.yml$|Packages/MadoKit/Sources/MadoMacUI/)'";
const rules = (...entries) => JSON.stringify({ version: 1, rules: entries });
const exact = path => ({ type: 'exact', path });
const prefix = path => ({ type: 'prefix', path });
function git(cwd, ...args) {
  const result = spawnSync('git', args, { cwd, encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  return result.stdout.trim();
}
function write(cwd, name, contents) {
  const target = path.join(cwd, name);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, contents);
}
function commit(cwd, message) {
  git(cwd, 'add', '-A');
  git(cwd, 'commit', '-qm', message);
  return git(cwd, 'rev-parse', 'HEAD');
}
function repo(t, baseRules, headRules, { baseLegacy, headLegacy, legacyMode } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-app-facing-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  git(dir, 'init', '-q', '-b', 'main');
  git(dir, 'config', 'user.email', 'fixture@example.invalid');
  git(dir, 'config', 'user.name', 'Fixture');
  write(dir, 'README', 'base');
  if (baseRules !== undefined) write(dir, RULES_PATH, baseRules);
  if (baseLegacy) {
    write(dir, baseLegacy, `#!/bin/sh\n${declaration}\n`);
    if (legacyMode) fs.chmodSync(path.join(dir, baseLegacy), legacyMode);
  }
  const mergeBase = commit(dir, 'base');
  if (headRules === null) fs.rmSync(path.join(dir, RULES_PATH));
  else if (headRules !== undefined) write(dir, RULES_PATH, headRules);
  if (headLegacy && baseLegacy && headLegacy !== baseLegacy) fs.rmSync(path.join(dir, baseLegacy));
  if (headLegacy) {
    write(dir, headLegacy, `#!/bin/sh\n${declaration}\n`);
    if (legacyMode) fs.chmodSync(path.join(dir, headLegacy), legacyMode);
  }
  write(dir, 'README', 'head');
  const head = commit(dir, 'head');
  return { worktree: dir, mergeBase, head };
}
const decide = (fixture, paths) => appFacingAtCommits({ ...fixture, paths });

// D06 policy at two commits. These cases deliberately do not involve D07's rule-file trigger.
test('D06 policy at two commits: old, new, both and neither match the union', t => {
  const f = repo(t, rules(prefix('OldApp/'), exact('old.yml')), rules(prefix('NewApp/'), exact('new.yml')));
  for (const [paths, mustRun] of [
    [['OldApp/file.swift'], true], [['NewApp/file.swift'], true],
    [['OldApp/a', 'NewApp/b'], true], [['docs/readme.md'], false],
    [['OldAppish/a', 'new.yml.bak'], false], [['old.yml'], true], [['new.yml'], true]
  ]) {
    const verdict = decide(f, paths);
    assert.equal(verdict.mustRun, mustRun, paths.join(','));
    assert.equal(verdict.cannotSkip, mustRun, paths.join(','));
  }
  assert.equal(decide(f, [RULES_PATH]).mustRun, true, 'D07 overrides either ordinary rule set');
});

test('D07 exact rules path forces a run even when both policies are empty or exclude themselves', t => {
  const f = repo(t, rules(), '{\n  "version": 1,\n  "rules": []\n}\n');
  const forced = decide(f, [RULES_PATH]);
  assert.equal(forced.mustRun, true);
  assert.equal(forced.cannotSkip, true);
  assert.equal(decide(f, ['docs/readme.md']).mustRun, false);
  assert.equal(decide(f, ['Packages/MadoKit/Sources/MadoCore/A.swift']).mustRun, false);
  assert.equal(decide(f, [`${RULES_PATH}.bak`]).mustRun, false);
});

test('D06 policy at two commits: exact legacy declaration and renamed skill directory', t => {
  const f = repo(t, undefined, rules(prefix('Other/')), { baseLegacy: oldLegacyPath });
  assert.equal(decide(f, ['AppTests/Case.swift']).mustRun, true);
  assert.equal(decide(f, ['project.yml']).mustRun, true);
  assert.equal(decide(f, ['project.yml.bak']).mustRun, false);
  assert.equal(decide(f, ['Packages/MadoKit/Sources/MadoMacUI/View.swift']).mustRun, true);
  const historical = repo(t, undefined, undefined, { baseLegacy: oldLegacyPath, headLegacy: legacyPath });
  assert.equal(decide(historical, ['docs/readme.md']).cannotSkip, false);
  assert.equal(decide(historical, ['App/View.swift']).mustRun, true);
});

test('i1207 shallow missing rules is uncertain while two present ends retain the decision', t => {
  const source = repo(t, rules(prefix('App/')), null, { baseLegacy: legacyPath, headLegacy: legacyPath });
  // A shallow clone cannot prove whether the missing file was never introduced.
  const bare = path.join(os.tmpdir(), `i1207-shallow-${process.pid}-${Date.now()}`);
  t.after(() => fs.rmSync(bare, { recursive: true, force: true }));
  const cloned = spawnSync('git', ['clone', '-q', '--depth', '1', `file://${source.worktree}`, bare], { encoding: 'utf8' });
  assert.equal(cloned.status, 0, cloned.stderr);
  const head = git(bare, 'rev-parse', 'HEAD');
  assert.equal(git(bare, 'rev-parse', '--is-shallow-repository'), 'true');
  assert.match(appFacingAtCommits({ worktree: bare, mergeBase: head, head, paths: ['docs/note.md'] }).reason, /shallow/i);
  assert.equal(appFacingAtCommits({ worktree: bare, mergeBase: head, head, paths: ['docs/note.md'] }).mustRun, true);
  const present = repo(t, rules(prefix('App/')), rules(prefix('App/')));
  const clone2 = `${bare}-present`;
  t.after(() => fs.rmSync(clone2, { recursive: true, force: true }));
  assert.equal(spawnSync('git', ['clone', '-q', '--depth', '1', `file://${present.worktree}`, clone2]).status, 0);
  const tip = git(clone2, 'rev-parse', 'HEAD');
  assert.equal(appFacingAtCommits({ worktree: clone2, mergeBase: tip, head: tip, paths: ['docs/note.md'] }).mustRun, false);
});

test('i1211 FIX1 F1 executable legacy policy', t => {
  const executable = repo(t, undefined, undefined, { baseLegacy: legacyPath, headLegacy: legacyPath, legacyMode: 0o755 });
  assert.match(git(executable.worktree, 'ls-tree', executable.head, legacyPath), /^100755 blob /);
  assert.equal(decide(executable, ['docs/readme.md']).cannotSkip, false, 'confirmed executable legacy rules allow a docs-only skip');
  assert.equal(decide(executable, ['App/View.swift']).mustRun, true);
});

test('i1211 FIX1 F1 historical repository commits', t => {
  const worktree = fileURLToPath(new URL('../../../../', import.meta.url));
  const head = '645413dcdf69511c0548161305c7e9225363180a';
  const available = revision => spawnSync('git', ['cat-file', '-e', revision], { cwd: worktree }).status === 0;
  if (!available(`${head}^{commit}`) || !available(`${head}^1^{commit}`)) {
    t.skip('pre-JSON historical commit or its parent is unavailable in this checkout');
    return;
  }
  const mergeBase = git(worktree, 'rev-parse', `${head}^1`);
  assert.match(git(worktree, 'ls-tree', head, legacyPath), /^100755 blob /);
  assert.equal(decide({ worktree, mergeBase, head }, ['docs/readme.md']).cannotSkip, false,
    'real pre-JSON repository history resolves through the legacy mapping');
  assert.equal(decide({ worktree, mergeBase, head }, ['App/View.swift']).mustRun, true);
});

test('i1211 FIX1 F1 symlink legacy policy remains uncertain', t => {
  const f = repo(t, undefined, undefined, { baseLegacy: legacyPath, headLegacy: legacyPath, legacyMode: 0o755 });
  fs.rmSync(path.join(f.worktree, legacyPath));
  fs.symlinkSync('README', path.join(f.worktree, legacyPath));
  f.head = commit(f.worktree, 'replace legacy policy with symlink');
  assert.match(git(f.worktree, 'ls-tree', f.head, legacyPath), /^120000 blob /);
  const verdict = decide(f, ['docs/readme.md']);
  assert.equal(verdict.mustRun, true);
  assert.equal(verdict.cannotSkip, true);
  assert.match(verdict.reason, /Unsupported policy blob/);
});

test('i1211 FIX1 F2 linear deletion cannot fall back to valid legacy rules', t => {
  const f = repo(t, undefined, undefined, { baseLegacy: legacyPath, headLegacy: legacyPath, legacyMode: 0o755 });
  write(f.worktree, RULES_PATH, rules(prefix('NewApp/')));
  commit(f.worktree, 'introduce declarative rules');
  fs.rmSync(path.join(f.worktree, RULES_PATH));
  f.head = commit(f.worktree, 'delete declarative rules');
  const verdict = decide(f, ['docs/readme.md']);
  assert.equal(verdict.mustRun, true);
  assert.equal(verdict.cannotSkip, true);
});

test('i1211 FIX1 F2 merge-mediated deletion cannot fall back to valid legacy rules', t => {
  const f = repo(t, undefined, undefined, { baseLegacy: legacyPath, headLegacy: legacyPath, legacyMode: 0o755 });
  git(f.worktree, 'switch', '-qc', 'side');
  write(f.worktree, RULES_PATH, rules(prefix('NewApp/')));
  commit(f.worktree, 'introduce declarative rules on side branch');
  git(f.worktree, 'switch', '-q', 'main');
  write(f.worktree, 'README', 'main advance');
  commit(f.worktree, 'main advance');
  git(f.worktree, 'merge', '-q', '--no-ff', '-s', 'ours', 'side', '-m', 'merge with declarative rules absent');
  f.head = git(f.worktree, 'rev-parse', 'HEAD');
  assert.equal(git(f.worktree, 'log', '-1', '--format=%H', f.head, '--', RULES_PATH), '',
    'the merge prunes the side parent under ordinary path history');
  assert.notEqual(git(f.worktree, 'log', '--full-history', '-1', '--format=%H', f.head, '--', RULES_PATH), '');
  const verdict = decide(f, ['docs/readme.md']);
  assert.equal(verdict.mustRun, true);
  assert.equal(verdict.cannotSkip, true);
});

test('D06 policy at two commits: unknown legacy, damaged or unsupported data and Git failure require run', t => {
  const unknown = repo(t, undefined, undefined, { baseLegacy: legacyPath, headLegacy: legacyPath });
  write(unknown.worktree, legacyPath, "app_facing='^(docs/)'\n");
  assert.equal(decide(unknown, ['docs/readme.md']).cannotSkip, false, 'working tree changes are irrelevant');
  const invalidCases = [
    ['unknown legacy', undefined, undefined, { baseLegacy: legacyPath }],
    ['unsupported version', rules(prefix('App/')), JSON.stringify({ version: 2, rules: [] })],
    ['bad JSON', rules(prefix('App/')), '{'],
    ['bad type', rules(prefix('App/')), rules({ type: 'glob', path: 'docs/*' })],
    ['deleted new rules', rules(prefix('App/')), null]
  ];
  for (const [name, base, head, opts] of invalidCases) {
    const f = repo(t, base, head, opts);
    if (name === 'unknown legacy') {
      write(f.worktree, legacyPath, "app_facing='^(docs/)'\n");
      commit(f.worktree, 'unknown legacy');
      f.head = git(f.worktree, 'rev-parse', 'HEAD');
    }
    const verdict = decide(f, ['docs/readme.md']);
    assert.equal(verdict.mustRun, true, name);
    assert.equal(verdict.cannotSkip, true, name);
  }
  assert.equal(decide(unknown, ['docs/readme.md']).cannotSkip, false);
  assert.equal(appFacingAtCommits({ ...unknown, head: '0'.repeat(40), paths: ['docs/readme.md'] }).cannotSkip, true);
  assert.equal(appFacingAtCommits({ ...unknown, paths: [] }).cannotSkip, true);
});

test('D06 policy at two commits: same commit pair replays across worktrees', t => {
  const f = repo(t, rules(prefix('Old/')), rules(prefix('New/')));
  const second = path.join(f.worktree, 'second');
  git(f.worktree, 'worktree', 'add', '-q', '--detach', second, f.head);
  write(f.worktree, RULES_PATH, rules(prefix('Uncommitted/')));
  assert.deepEqual(decide(f, ['Old/a']), decide({ ...f, worktree: second }, ['Old/a']));
  assert.deepEqual(decide(f, ['New/a']), decide({ ...f, worktree: second }, ['New/a']));
  assert.deepEqual(decide(f, ['docs/a']), decide({ ...f, worktree: second }, ['docs/a']));
  git(f.worktree, 'worktree', 'remove', '--force', second);
});

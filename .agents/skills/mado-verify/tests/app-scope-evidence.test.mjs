import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const evidence = fileURLToPath(new URL('../scripts/evidence.mjs', import.meta.url));
const rules = '.agents/skills/mado-verify/scripts/app-facing-rules.json';
const names = ['diffcheck', 'swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests', 'node', 'ledger', 'design', 'source-scans'];
const run = (cmd, args, cwd, env) => spawnSync(cmd, args, { cwd, env, encoding: 'utf8' });
function git(cwd, ...args) { const r = run('git', args, cwd); assert.equal(r.status, 0, r.stderr); return r.stdout.trim(); }
function fixture(t, changed = 'AppTests/Fixture.swift') {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'i1207-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  git(dir, 'init', '-q', '-b', 'main');
  git(dir, 'config', 'user.email', 'fixture@example.invalid'); git(dir, 'config', 'user.name', 'Fixture');
  fs.writeFileSync(path.join(dir, '.gitignore'), '.build/\n');
  fs.mkdirSync(path.dirname(path.join(dir, rules)), { recursive: true });
  fs.writeFileSync(path.join(dir, rules), JSON.stringify({ version: 1, rules: [
    { type: 'prefix', path: 'AppTests/' }, { type: 'exact', path: 'project.yml' }
  ] }));
  fs.writeFileSync(path.join(dir, '.agents/skills/mado-verify/scripts/verification-range.mjs'), '// historical marker\n');
  git(dir, 'add', '.gitignore', '.agents'); git(dir, 'commit', '-qm', 'base');
  const base = git(dir, 'rev-parse', 'HEAD'); git(dir, 'update-ref', 'refs/remotes/origin/main', base);
  const file = path.join(dir, changed); fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, changed === rules ? '{"version":1,"rules":[]}\n' : 'change\n');
  git(dir, 'add', changed); git(dir, 'commit', '-qm', 'change');
  const head = git(dir, 'rev-parse', 'HEAD');
  const input = path.join(dir, '.build', 'input.json'); fs.mkdirSync(path.dirname(input), { recursive: true });
  const saved = path.join(dir, '.build', 'mado-verify', `${head}.json`);
  const data = { issue: 1207, task: 'i1207', branch: 'test', head, mainTip: base, mergeBase: base,
    integrity: 'none', byType: [], notVerified: ['none'], commentUrl: 'https://github.com/anzchy/mado/issues/1207#issuecomment-9',
    gates: names.map(name => ({ name, command: name, exitCode: 0 })) };
  const call = (mode, env) => { fs.writeFileSync(input, JSON.stringify(data)); return run('node', [evidence, mode, input], dir, env); };
  return { dir, base, head, data, saved, call, check: () => run('node', [evidence, 'check', '--head', head, '--issue', '1207', '--worktree', dir], dir) };
}
function app(f, patch) { f.data.gates = f.data.gates.map(g => g.name === 'apptests' ? { ...g, ...patch } : g); }

test('i1207 App paths and rules refuse every skip representation at render, post, record and check', t => {
  for (const changed of ['AppTests/Fixture.swift', 'project.yml', rules]) {
    const f = fixture(t, changed);
    app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
    assert.equal(f.call('record').status, 0, changed);
    const good = fs.readFileSync(f.saved, 'utf8');
    for (const patch of [{ scopeSkip: 'no App-facing change' }, { command: 'apptests=skip (no App-facing change)' },
      { keyLine: 'apptests=skip (no App-facing change)' }, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0; apptests=skip' }]) {
      app(f, patch);
      for (const mode of ['render', 'post', 'record']) {
        const r = f.call(mode); assert.notEqual(r.status, 0, `${changed} ${mode} ${JSON.stringify(patch)}`);
        assert.match(r.stderr, /App.*(scope skip|result).*refused/i);
      }
      assert.equal(fs.readFileSync(f.saved, 'utf8'), good);
      const forged = { ...JSON.parse(good), gates: f.data.gates };
      fs.writeFileSync(f.saved, JSON.stringify(forged));
      assert.notEqual(f.check().status, 0, changed);
      fs.writeFileSync(f.saved, good);
      app(f, { command: 'apptests', keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0', scopeSkip: undefined });
      f.data.gates.find(g => g.name === 'apptests').scopeSkip && delete f.data.gates.find(g => g.name === 'apptests').scopeSkip;
    }
  }
});

test('i1207 App pass requires a positive zero-failure count; permission and environment forms survive', t => {
  const f = fixture(t);
  for (const keyLine of [undefined, 'apptests=0', 'looks green', 'Tests run: 0, Failures: 0, Errors: 0, Skipped: 0',
    'Tests run: 2, Failures: 1, Errors: 0, Skipped: 0', 'Tests run: 2, Failures: 0, Errors: 1, Skipped: 0']) {
    app(f, { keyLine });
    assert.notEqual(f.call('record').status, 0, String(keyLine));
  }
  app(f, { keyLine: 'Tests run: 1329, Failures: 0, Errors: 0, Skipped: 2; skipped-permission=2; hosted CI binding', skippedPermission: 2 });
  assert.equal(f.call('record').status, 0);
  assert.equal(f.check().status, 0);
  app(f, { exitCode: 70, notVerified: 'no key window', keyLine: undefined, skippedPermission: undefined });
  delete f.data.gates.find(g => g.name === 'apptests').skippedPermission;
  assert.equal(f.call('record').status, 0);
  assert.equal(f.check().status, 0);
});

test('i1207 ordinary docs range accepts a scope skip', t => {
  const f = fixture(t, 'docs/notes.md'); app(f, { keyLine: 'apptests=skip (no App-facing change)' });
  assert.equal(f.call('record').status, 0);
  assert.equal(f.check().status, 0);
});

test('i1207 post refuses before gh and accepted evidence reaches gh', t => {
  const f = fixture(t), log = path.join(f.dir, '.build', 'gh.log');
  const bin = path.join(f.dir, '.build', 'bin'); fs.mkdirSync(bin, { recursive: true });
  fs.writeFileSync(path.join(bin, 'gh'), '#!/usr/bin/env node\nrequire("fs").appendFileSync(process.env.I1207_GH_LOG, process.argv.slice(2).join(" ") + "\\n");\n', { mode: 0o755 });
  const env = { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}`, I1207_GH_LOG: log };
  app(f, { keyLine: 'apptests=skip (no App-facing change)' });
  for (const mode of ['post', 'record']) assert.notEqual(f.call(mode, env).status, 0);
  assert.equal(fs.existsSync(log), false);
  assert.equal(fs.existsSync(f.saved), false);
  app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
  assert.equal(f.call('post', env).status, 0);
  assert.match(fs.readFileSync(log, 'utf8'), /issue comment 1207 --body-file/);
});

test('i1207 a missing base cannot authorize an implicit App skip', t => {
  const f = fixture(t);
  app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
  assert.equal(f.call('record').status, 0);
  const forged = JSON.parse(fs.readFileSync(f.saved, 'utf8'));
  forged.base = '0'.repeat(40);
  forged.gates.find(g => g.name === 'apptests').keyLine = '';
  fs.writeFileSync(f.saved, JSON.stringify(forged));
  const refused = f.check();
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /App result refused.*cannot list/i);
});

test('i1207 deleting the range marker cannot restore historical unpinned records', t => {
  const f = fixture(t, 'docs/note.md');
  git(f.dir, 'rm', '.agents/skills/mado-verify/scripts/verification-range.mjs');
  git(f.dir, 'commit', '-qm', 'delete range marker');
  f.data.head = git(f.dir, 'rev-parse', 'HEAD');
  delete f.data.mainTip; delete f.data.mergeBase;
  app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
  const refused = f.call('record');
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /pinned mainTip and mergeBase/);
});

test('i1207 historical empty range needs execution proof even without an explicit skip claim', t => {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'i1207-history-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  git(dir, 'init', '-q', '-b', 'main');
  git(dir, 'config', 'user.email', 'fixture@example.invalid'); git(dir, 'config', 'user.name', 'Fixture');
  fs.writeFileSync(path.join(dir, '.gitignore'), '.build/\n');
  fs.mkdirSync(path.dirname(path.join(dir, rules)), { recursive: true });
  fs.writeFileSync(path.join(dir, rules), JSON.stringify({ version: 1, rules: [{ type: 'prefix', path: 'AppTests/' }] }));
  git(dir, 'add', '.gitignore', '.agents'); git(dir, 'commit', '-qm', 'historical base');
  const head = git(dir, 'rev-parse', 'HEAD'); git(dir, 'update-ref', 'refs/remotes/origin/main', head);
  const data = { issue: 1207, task: 'historical', branch: 'main', head, integrity: 'none', byType: [], notVerified: [],
    commentUrl: 'https://github.com/anzchy/mado/issues/1207#issuecomment-9', gates: names.map(name =>
      ({ name, command: name, exitCode: 0, ...(name === 'apptests' ? { keyLine: 'apptests=0' } : {}) })) };
  const input = path.join(dir, '.build/input.json'); fs.mkdirSync(path.dirname(input), { recursive: true });
  fs.writeFileSync(input, JSON.stringify(data));
  const result = run('node', [evidence, 'record', input], dir);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /App result refused.*empty range/);
});

test('i1207 docs range accepts each scope form and an executed App result', t => {
  const f = fixture(t, 'docs/notes.md');
  for (const patch of [
    { scopeSkip: 'no App-facing change' },
    { command: 'apptests=skip (no App-facing change)' },
    { keyLine: 'apptests=skip (no App-facing change)' },
    { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' }
  ]) {
    f.data.gates = names.map(name => ({ name, command: name, exitCode: 0, ...(name === 'apptests' ? patch : {}) }));
    assert.equal(f.call('record').status, 0, JSON.stringify(patch));
    assert.equal(f.check().status, 0, JSON.stringify(patch));
  }
});

test('i1207 Git diff failure refuses a forged skip record', t => {
  const f = fixture(t);
  app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
  assert.equal(f.call('record').status, 0);
  const forged = JSON.parse(fs.readFileSync(f.saved, 'utf8'));
  forged.base = '0'.repeat(40);
  forged.gates.find(g => g.name === 'apptests').keyLine = 'apptests=skip (no App-facing change)';
  fs.writeFileSync(f.saved, JSON.stringify(forged));
  const refused = f.check();
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /App scope skip refused.*cannot list/i);
});

test('i1207-F-1 whole App count line proves at least one passed test', t => {
  const f = fixture(t);
  const valid = 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0';
  const hosted = 'Tests run: 1231, Failures: 0, Errors: 0, Skipped: 2 (Screen Recording not granted, issue683); hosted group skipped (OWNER_GATES_HOSTED=0; hosted CI binding)';
  for (const line of [valid, 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 1', hosted]) {
    app(f, { keyLine: line });
    assert.equal(f.call('record').status, 0, line);
    assert.equal(f.check().status, 0, line);
  }
  const good = fs.readFileSync(f.saved, 'utf8');
  for (const line of [
    'Tests run: 2, Failures: 0, Errors: 0, Skipped: 2',
    `${valid}; Failures: 1`, `${valid}; App tests were not run`, `${valid}\n${valid}`,
    `prefix ${valid}`, 'Tests run: ２, Failures: 0, Errors: 0, Skipped: 0',
    'Tests run: ٢, Failures: 0, Errors: 0, Skipped: 0'
  ]) {
    app(f, { keyLine: line });
    for (const mode of ['render', 'post', 'record']) assert.notEqual(f.call(mode).status, 0, `${mode}: ${line}`);
    assert.equal(fs.readFileSync(f.saved, 'utf8'), good);
    fs.writeFileSync(f.saved, JSON.stringify({ ...JSON.parse(good), gates: f.data.gates }));
    assert.notEqual(f.check().status, 0, line);
    fs.writeFileSync(f.saved, good);
  }
  app(f, { command: 'App tests were not run', keyLine: valid });
  assert.notEqual(f.call('record').status, 0);
  assert.equal(fs.readFileSync(f.saved, 'utf8'), good);
});

test('i1207-F-2 malformed gate lists refuse all CLI modes before effects', t => {
  const f = fixture(t), line = 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0';
  app(f, { keyLine: line });
  assert.equal(f.call('record').status, 0);
  const good = fs.readFileSync(f.saved, 'utf8');
  const clean = structuredClone(f.data.gates);
  const ghLog = path.join(f.dir, '.build/gh.log'), bin = path.join(f.dir, '.build/bin');
  fs.mkdirSync(bin, { recursive: true });
  fs.writeFileSync(path.join(bin, 'gh'), '#!/bin/sh\necho called >> "$I1207_GH_LOG"\n', { mode: 0o755 });
  const env = { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}`, I1207_GH_LOG: ghLog };
  const bad = [
    [...clean, { ...clean.find(g => g.name === 'apptests'), scopeSkip: 'no App-facing change' }],
    [{ ...clean.find(g => g.name === 'apptests'), scopeSkip: 'no App-facing change' }, ...clean],
    ...['0', 0.5, null, undefined].map(exitCode => clean.map(g => g.name === 'apptests' ? { ...g, exitCode } : g)),
    ...[' apptests', 'AppTests'].map(name => clean.map(g => g.name === 'apptests' ? { ...g, name } : g))
  ];
  for (const gates of bad) {
    f.data.gates = gates;
    for (const mode of ['render', 'post', 'record']) assert.notEqual(f.call(mode, env).status, 0, `${mode}: ${JSON.stringify(gates)}`);
    assert.equal(fs.existsSync(ghLog), false);
    assert.equal(fs.readFileSync(f.saved, 'utf8'), good);
    fs.writeFileSync(f.saved, JSON.stringify({ ...JSON.parse(good), gates }));
    assert.notEqual(f.check().status, 0, JSON.stringify(gates));
    fs.writeFileSync(f.saved, good);
  }
});

test('i1207-F-3 incomplete input cannot overwrite a complete record', t => {
  const f = fixture(t);
  app(f, { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' });
  assert.equal(f.call('record').status, 0);
  const good = fs.readFileSync(f.saved, 'utf8');
  f.data.gates = f.data.gates.filter(g => g.name !== 'ledger');
  const refused = f.call('record');
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /incomplete.*existing.*record|complete record/i);
  assert.equal(fs.readFileSync(f.saved, 'utf8'), good);
});

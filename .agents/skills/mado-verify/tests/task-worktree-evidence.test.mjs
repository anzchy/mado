import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { RULES_PATH } from '../scripts/app-facing-rules.mjs';
import './app-scope-evidence.test.mjs';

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
  const legacy = path.join(home, '.agents/skills/mado-delegator/scripts/owner-gates.sh');
  fs.mkdirSync(path.dirname(legacy), { recursive: true });
  fs.writeFileSync(legacy, "app_facing='^(App/|AppTests/|project\\.yml$|Packages/MadoKit/Sources/MadoMacUI/)'\n");
  git(home, 'add', '.gitignore', 'sample.test.swift', '.agents');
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
  const record = (dir, pinned, appKeyLine) => {
    const head = git(dir, 'rev-parse', 'HEAD');
    const source = path.join(root, `${path.basename(dir)}-input.json`);
    const base = pinned?.mergeBase ?? git(dir, 'merge-base', 'origin/main', head), mainTip = pinned?.mainTip ?? git(dir, 'rev-parse', 'origin/main');
    fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head, mainTip, mergeBase: base, integrity: 'none', byType: [], notVerified: ['none'],
      commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: names.map(name => ({ name, command: name, exitCode: 0,
        ...(name === 'apptests' ? { keyLine: appKeyLine || 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) })) }));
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

test('D07 a pinned rules-only range refuses textual and structured App scope skips at record and check', t => {
  ensureReuseToolchain(t);
  const f = fixture(t), wt = f.worktree('648-rules');
  fs.writeFileSync(path.join(wt, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  const rulesFile = path.join(wt, RULES_PATH);
  fs.mkdirSync(path.dirname(rulesFile), { recursive: true });
  fs.writeFileSync(rulesFile, '{"version":1,"rules":[]}\n');
  git(wt, 'add', 'sample.test.swift', RULES_PATH);
  git(wt, 'commit', '-qm', 'rebase leaves rules file only');
  const head = git(wt, 'rev-parse', 'HEAD'), base = git(wt, 'rev-parse', 'origin/main');
  assert.deepEqual(git(wt, 'diff', '--name-only', '--no-renames', base, head).split('\n'), [RULES_PATH]);
  const source = path.join(f.root, 'rules-input.json');
  const clean = names.map(name => ({ name, command: name, exitCode: 0,
    ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }));
  const data = { issue: 648, task: 'i648', branch: 'test', head, mainTip: base, mergeBase: base,
    integrity: 'none', byType: [], notVerified: ['none'], role: 'implementer',
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: clean };
  const record = () => run('node', [evidence, 'record', source], wt);
  for (const claim of [{ keyLine: 'apptests=skip (no App-facing change)' }, { scopeSkip: 'no App-facing change' }]) {
    data.gates = clean.map(g => g.name === 'apptests' ? { ...g, ...claim } : g);
    fs.writeFileSync(source, JSON.stringify(data));
    const refused = record();
    assert.notEqual(refused.status, 0, JSON.stringify(claim));
    assert.match(refused.stderr, /App scope skip.*rules file/i);
  }
  data.gates = clean;
  fs.writeFileSync(source, JSON.stringify(data));
  assert.equal(record().status, 0);
  const saved = path.join(wt, '.build/mado-verify', `${head}.json`);
  for (const claim of [{ keyLine: 'apptests=skip (no App-facing change)' }, { scopeSkip: 'no App-facing change' }]) {
    const forged = JSON.parse(fs.readFileSync(saved, 'utf8'));
    forged.gates = clean.map(g => g.name === 'apptests' ? { ...g, ...claim } : g);
    if (claim.scopeSkip) forged.lanes.apptests.status = 'scope-skip';
    fs.writeFileSync(saved, JSON.stringify(forged));
    const refused = f.check(wt, head);
    assert.notEqual(refused.status, 0, JSON.stringify(claim));
    assert.match(refused.stderr, /App scope skip.*rules file/i);
  }
});

test('D07 linked evidence refuses a textual App scope skip before reuse review', t => {
  ensureReuseToolchain(t);
  const f = fixture(t), wt = f.worktree('648-linked-rules');
  const rulesFile = path.join(wt, RULES_PATH);
  fs.mkdirSync(path.dirname(rulesFile), { recursive: true });
  fs.writeFileSync(rulesFile, '{"version":1,"rules":[]}\n');
  git(wt, 'add', RULES_PATH); git(wt, 'commit', '-qm', 'rules');
  const head = git(wt, 'rev-parse', 'HEAD'), base = git(wt, 'rev-parse', 'origin/main');
  const source = path.join(f.root, 'linked-rules-input.json');
  const data = { issue: 648, task: 'i648', branch: 'test', head, base,
    link: { oldBase: base, oldHead: base, newBase: base, newHead: head },
    integrity: 'none', byType: [], notVerified: ['none'],
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9',
    gates: names.map(name => ({ name, command: name, exitCode: 0,
      ...(name === 'apptests' ? { keyLine: 'apptests=skip (no App-facing change)' } : {}) })) };
  fs.writeFileSync(source, JSON.stringify(data));
  const refused = run('node', [evidence, 'record', source], wt);
  assert.notEqual(refused.status, 0);
  assert.match(refused.stderr, /App scope skip.*rules file/i);
  const saved = f.record(wt, undefined, 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0');
  const forged = JSON.parse(fs.readFileSync(saved.file, 'utf8'));
  forged.link = data.link;
  forged.gates = data.gates;
  fs.writeFileSync(saved.file, JSON.stringify(forged));
  const checked = f.check(wt, head);
  assert.notEqual(checked.status, 0);
  assert.match(checked.stderr, /App scope skip.*rules file/i);
});

test('D07 fix1 refuses every App key-line skip spelling at record and check for ordinary and linked routes', t => {
  ensureReuseToolchain(t);
  const f = fixture(t), wt = f.worktree('648-rules-keylines');
  fs.writeFileSync(path.join(wt, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  const target = path.join(wt, RULES_PATH);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, '{"version":1,"rules":[]}\n');
  git(wt, 'add', 'sample.test.swift', RULES_PATH);
  git(wt, 'commit', '-qm', 'rules-only pinned range');
  const head = git(wt, 'rev-parse', 'HEAD'), base = git(wt, 'rev-parse', 'origin/main');
  assert.deepEqual(git(wt, 'diff', '--name-only', '--no-renames', base, head).split('\n'), [RULES_PATH]);
  const clean = names.map(name => ({ name, command: name, exitCode: 0,
    ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }));
  const source = path.join(f.root, 'rules-keylines-input.json');
  const data = { issue: 648, task: 'i648', branch: 'test', head, mainTip: base, mergeBase: base,
    integrity: 'none', byType: [], notVerified: ['none'],
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: clean };
  const link = { oldBase: base, oldHead: base, newBase: base, newHead: head };
  const record = value => {
    fs.writeFileSync(source, JSON.stringify(value));
    return run('node', [evidence, 'record', source], wt);
  };
  assert.equal(record(data).status, 0, 'an executed App result is valid on a rules-only range');
  const saved = path.join(wt, '.build/mado-verify', `${head}.json`);
  const cleanRecord = JSON.parse(fs.readFileSync(saved, 'utf8'));
  assert.equal(f.check(wt, head).status, 0, 'the executed App result checks');

  const claims = [
    { keyLine: 'apptests=skip(no App-facing change)' },
    { keyLine: 'APPTESTS=SKIP (NO APP-FACING CHANGE)' },
    { keyLine: 'apptests=skip (no App-facing change); extra trailing text' },
    { keyLine: 'apptests=skip (anything)' },
    { keyLine: 'apptests=pending (not run)' },
    { command: 'owner-gates.sh apptests=skip (anything)' },
  ];
  for (const claim of claims) for (const linked of [false, true]) {
    const gates = clean.map(g => g.name === 'apptests' ? { ...g, ...claim } : g);
    const input = linked ? { ...data, base, link, gates } : { ...data, gates };
    const refused = record(input);
    assert.notEqual(refused.status, 0, `record ${JSON.stringify(claim)} linked=${linked}`);
    assert.match(refused.stderr, /App scope skip.*rules file/i);

    const forged = { ...cleanRecord, gates, ...(linked ? { link } : {}) };
    fs.writeFileSync(saved, JSON.stringify(forged));
    const checked = f.check(wt, head);
    assert.notEqual(checked.status, 0, `check ${JSON.stringify(claim)} linked=${linked}`);
    assert.match(checked.stderr, /App scope skip.*rules file/i);
  }
});

test('D07 fix2 requires affirmative App evidence on a rules change for ordinary and linked records', t => {
  ensureReuseToolchain(t);
  const f = fixture(t), home = path.join(f.root, 'main-checkout');
  const rulesFile = path.join(home, RULES_PATH);
  fs.mkdirSync(path.dirname(rulesFile), { recursive: true });
  fs.writeFileSync(rulesFile, '{"version":1,"rules":[]}\n');
  git(home, 'add', RULES_PATH); git(home, 'commit', '-qm', 'rules base');
  const base = git(home, 'rev-parse', 'HEAD');
  git(home, 'update-ref', 'refs/remotes/origin/main', base);
  const wt = f.worktree('648-rules-result');
  fs.writeFileSync(path.join(wt, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  fs.writeFileSync(path.join(wt, RULES_PATH), '{\n  "version": 1,\n  "rules": []\n}\n');
  git(wt, 'add', 'sample.test.swift', RULES_PATH);
  git(wt, 'commit', '-qm', 'rules format only');
  const head = git(wt, 'rev-parse', 'HEAD');
  assert.deepEqual(git(wt, 'diff', '--name-only', '--no-renames', base, head).split('\n'), [RULES_PATH]);
  const source = path.join(f.root, 'rules-result-input.json');
  const saved = path.join(wt, '.build/mado-verify', `${head}.json`);
  const link = { oldBase: base, oldHead: base, newBase: base, newHead: head };
  const gatesWith = app => names.map(name => ({ name, command: name, exitCode: 0,
    ...(name === 'apptests' ? app : {}) }));
  const data = { issue: 648, task: 'i648', branch: 'test', head, mainTip: base, mergeBase: base,
    integrity: 'none', byType: [], notVerified: ['none'],
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: [] };
  const record = value => {
    fs.writeFileSync(source, JSON.stringify(value));
    return run('node', [evidence, 'record', source], wt);
  };

  for (const keyLine of ['Tests run: 2, Failures: 0, Errors: 0, Skipped: 0']) {
    const accepted = record({ ...data, gates: gatesWith({ keyLine }) });
    assert.equal(accepted.status, 0, accepted.stderr);
    assert.equal(JSON.parse(fs.readFileSync(saved, 'utf8')).lanes.apptests.status, 'executed');
    const checked = f.check(wt, head);
    assert.equal(checked.status, 0, checked.stderr);
    assert.match(checked.stdout, /^OK head=/m);
  }
  const cleanRecord = JSON.parse(fs.readFileSync(saved, 'utf8'));
  const claims = [
    { keyLine: 'apptests: skip (no App-facing change)' },
    {},
    { keyLine: 'apptests: complete' },
    { keyLine: 'Tests run: 2, Failures: 1, Errors: 0, Skipped: 0' },
  ];
  for (const claim of claims) for (const linked of [false, true]) {
    const gates = gatesWith(claim);
    const input = linked ? { ...data, base, link, gates } : { ...data, gates };
    const refused = record(input);
    assert.notEqual(refused.status, 0, `record ${JSON.stringify(claim)} linked=${linked}`);
    assert.match(refused.stderr, /App (scope skip|result) refused:.*rules file/i);
    fs.writeFileSync(saved, JSON.stringify({ ...cleanRecord, gates, ...(linked ? { link } : {}) }));
    const checked = f.check(wt, head);
    assert.notEqual(checked.status, 0, `check ${JSON.stringify(claim)} linked=${linked}`);
    assert.match(checked.stderr, /App (scope skip|result) refused:.*rules file/i);
    assert.doesNotMatch(checked.stdout, /^OK head=/m);
  }

  const docs = f.worktree('648-docs-result');
  fs.writeFileSync(path.join(docs, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  fs.mkdirSync(path.join(docs, 'docs'), { recursive: true });
  fs.writeFileSync(path.join(docs, 'docs/x.md'), 'docs change\n');
  git(docs, 'add', 'sample.test.swift', 'docs/x.md');
  git(docs, 'commit', '-qm', 'docs only');
  const docsHead = git(docs, 'rev-parse', 'HEAD');
  assert.deepEqual(git(docs, 'diff', '--name-only', '--no-renames', base, docsHead).split('\n'), ['docs/x.md']);
  const docsInput = { ...data, head: docsHead, gates: gatesWith({ keyLine: 'apptests=skip (no App-facing change)' }) };
  const docsSource = path.join(f.root, 'docs-result-input.json');
  fs.writeFileSync(docsSource, JSON.stringify(docsInput));
  const acceptedDocs = run('node', [evidence, 'record', docsSource], docs);
  assert.equal(acceptedDocs.status, 0, acceptedDocs.stderr);
  const checkedDocs = f.check(docs, docsHead);
  assert.equal(checkedDocs.status, 0, checkedDocs.stderr);
});

test('D07 unchanged rules still allow ordinary docs and MadoCore scope skips', t => {
  ensureReuseToolchain(t);
  const f = fixture(t);
  for (const [name, file] of [['docs', 'docs/x.md'], ['core', 'Packages/MadoKit/Sources/MadoCore/A.swift']]) {
    const wt = f.worktree(`648-${name}-skip`);
    const target = path.join(wt, file);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, name);
    git(wt, 'add', file); git(wt, 'commit', '-qm', name);
    const head = git(wt, 'rev-parse', 'HEAD'), base = git(wt, 'rev-parse', 'origin/main');
    const source = path.join(f.root, `${name}-input.json`);
    fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head, mainTip: base, mergeBase: base,
      integrity: 'none', byType: [], notVerified: ['none'],
      commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9',
      gates: names.map(gate => ({ name: gate, command: gate, exitCode: 0,
        ...(gate === 'apptests' ? { keyLine: 'apptests=skip (no App-facing change)' } : {}) })) }));
    const recorded = run('node', [evidence, 'record', source], wt);
    assert.equal(recorded.status, 0, recorded.stderr);
    const checked = f.check(wt, head);
    assert.equal(checked.status, 0, checked.stderr);
  }
});

test('D07 evidence rejects App scope skips for every rules path transition', t => {
  for (const kind of ['add', 'content', 'format', 'delete', 'rename-out', 'rename-in']) {
    const f = fixture(t), home = path.join(f.root, 'main-checkout');
    const rulesFile = path.join(home, RULES_PATH);
    fs.mkdirSync(path.dirname(rulesFile), { recursive: true });
    if (!['add', 'rename-in'].includes(kind)) fs.writeFileSync(rulesFile, '{"version":1,"rules":[]}\n');
    if (kind === 'rename-in') fs.writeFileSync(`${rulesFile}.old`, '{"version":1,"rules":[]}\n');
    git(home, 'add', '-A'); git(home, 'commit', '--allow-empty', '-qm', 'policy base');
    const base = git(home, 'rev-parse', 'HEAD');
    git(home, 'update-ref', 'refs/remotes/origin/main', base);
    const wt = f.worktree('648-variation'), target = path.join(wt, RULES_PATH);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(path.join(wt, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
    if (kind === 'add') fs.writeFileSync(target, '{"version":1,"rules":[]}\n');
    if (kind === 'content') fs.writeFileSync(target, '{"version":1,"rules":[{"type":"exact","path":"docs/x"}]}\n');
    if (kind === 'format') fs.writeFileSync(target, '{\n "version": 1,\n "rules": []\n}\n');
    if (kind === 'delete') fs.rmSync(target);
    if (kind === 'rename-out') git(wt, 'mv', RULES_PATH, `${RULES_PATH}.old`);
    if (kind === 'rename-in') git(wt, 'mv', `${RULES_PATH}.old`, RULES_PATH);
    git(wt, 'add', '-A'); git(wt, 'commit', '-qm', kind);
    const head = git(wt, 'rev-parse', 'HEAD');
    assert.ok(git(wt, 'diff', '--name-only', '--no-renames', base, head).split('\n').includes(RULES_PATH), kind);
    const source = path.join(f.root, 'input.json');
    fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head, mainTip: base, mergeBase: base,
      integrity: 'none', byType: [], notVerified: ['none'],
      commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9',
      gates: names.map(name => ({ name, command: name, exitCode: 0,
        ...(name === 'apptests' ? { keyLine: 'apptests=skip (no App-facing change)' } : {}) })) }));
    const refused = run('node', [evidence, 'record', source], wt);
    assert.notEqual(refused.status, 0, kind);
    assert.match(refused.stderr, /App scope skip.*rules file/i, kind);
  }
});

test('D07 same pinned pair forces all three public entries and refuses ordinary and linked App skips', t => {
  ensureReuseToolchain(t);
  const f = fixture(t), wt = f.worktree('648-same-pair');
  fs.writeFileSync(path.join(wt, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  const target = path.join(wt, RULES_PATH);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, '{"version":1,"rules":[]}\n');
  git(wt, 'add', 'sample.test.swift', RULES_PATH);
  git(wt, 'commit', '-qm', 'rules-only rebase result');
  const head = git(wt, 'rev-parse', 'HEAD'), mainTip = git(wt, 'rev-parse', 'origin/main');
  const mergeBase = git(wt, 'merge-base', mainTip, head);
  assert.equal(mergeBase, mainTip);
  const diff = run('git', ['diff', '--name-only', '-z', '--no-renames', mergeBase, head], wt);
  assert.equal(diff.status, 0, diff.stderr);
  assert.equal(diff.stdout, `${RULES_PATH}\0`, 'the same pinned pair contains only the rules path');
  const diffFile = path.join(f.root, 'same-pair.nul');
  fs.writeFileSync(diffFile, diff.stdout);
  const delegator = fileURLToPath(new URL('../../mado-delegator/scripts/', import.meta.url));
  const selected = run('node', [path.join(delegator, 'owner-gates-tools.mjs'), 'select', diffFile, wt, mergeBase, head], wt);
  assert.equal(selected.status, 0, selected.stderr);
  assert.match(selected.stdout, /^app-facing=1$/m, 'local full gates must select App tests');
  const hosted = run('node', [path.join(delegator, 'hosted-preaudit.mjs'), 'app-facing',
    '--worktree', wt, '--base', mergeBase, '--main-tip', mainTip, '--head', head], wt);
  assert.equal(hosted.status, 0, hosted.stderr);
  assert.equal(hosted.stdout, 'app-facing=yes\n');

  const clean = names.map(name => ({ name, command: name, exitCode: 0,
    ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }));
  const skip = clean.map(g => g.name === 'apptests'
    ? { ...g, keyLine: 'apptests=skip (no App-facing change)' } : g);
  const source = path.join(f.root, 'same-pair-input.json');
  const data = { issue: 648, task: 'i648', branch: 'test', head, mainTip, mergeBase,
    integrity: 'none', byType: [], notVerified: ['none'],
    commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: skip };
  const record = value => {
    fs.writeFileSync(source, JSON.stringify(value));
    return run('node', [evidence, 'record', source], wt);
  };
  for (const value of [data, { ...data, base: mergeBase, link: {
    oldBase: mergeBase, oldHead: mergeBase, newBase: mergeBase, newHead: head } }]) {
    const refused = record(value);
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /App scope skip.*rules file/i);
  }
  const saved = f.record(wt, undefined, 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0');
  for (const linked of [false, true]) {
    const forged = JSON.parse(fs.readFileSync(saved.file, 'utf8'));
    forged.gates = skip;
    if (linked) forged.link = { oldBase: mergeBase, oldHead: mergeBase, newBase: mergeBase, newHead: head };
    fs.writeFileSync(saved.file, JSON.stringify(forged));
    const refused = f.check(wt, head);
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /App scope skip.*rules file/i);
  }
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
  fs.copyFileSync(path.join(verifyScripts, 'app-facing-rules.mjs'), path.join(wt, '.agents/skills/mado-verify/scripts/app-facing-rules.mjs'));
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
  const gates = names.map(name => ({ name, command: name, exitCode: 0,
    ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }));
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
      name === 'swift' || name === 'lcov' ? { ...old.gates.find(g => g.name === name), reusedFrom: oldHead } : { name, command: name, exitCode: 0,
        ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }),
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

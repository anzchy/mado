// #1170: dispatch-agy-audit.sh fixture checks, the #1132 private Herdr hook, and #1005 T1-T3 and D1-D7. Part of the
// agy-audit-dispatch family; the shared fixtures are in agy-audit-dispatch.helpers.mjs. The #1132 cases run this file
// itself (import.meta.url) to select its env-gated inner sentinel test, so they and the sentinel stay together here.
import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  fakeDir, privateHerdr, runHungBunProbe, runNodeDiagnostic, templatePath, SKIP_FLAG, ROUND, PANE, AUDITORS,
  SHORT, PLACEHOLDERS, bunAvailable, git, assertObjectAbsent, esc, out, readText, listing, files, noLeak,
  realTmpDir, scenario, INNER_ID, privateProbe, hookChild, promptFor, assertDispatched, dispatchAndFinish,
  assertRefused, assertConserved, REFUSALS, narrow
} from './agy-audit-dispatch.helpers.mjs';

test('i1194 footer-hidden input is ready, while unsafe rows and mismatched text refuse', () => {
  // Execute the production Screen parser against synthetic panes, without starting agy or Herdr.
  const probe = String.raw`
import ast, re, sys
source = open(sys.argv[1], encoding='utf-8').read().split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
tree = ast.parse(source)
names = {'RULE', 'MODE', 'CARD', 'ANSI', 'FRAME', 'MARKER', 'box_text', 'squash', 'Screen'}
nodes = [node for node in tree.body if (isinstance(node, (ast.FunctionDef, ast.ClassDef)) and node.name in names)
         or (isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id in names for t in node.targets))]
scope = {'re': re}
exec(compile(ast.Module(body=nodes, type_ignores=[]), sys.argv[1], 'exec'), scope)
Screen = scope['Screen']
rule = '────────────────────────────────────────────'
def pane(value, below=None):
    return '\n'.join(['Antigravity CLI', rule, '> ' + value, rule, *(below or [])])
prompt = 'Final audit round i1194 at head abc'
assert Screen(pane(prompt, ['? for shortcuts     Gemini 4 Neon · medium'])).ready(prompt)
assert Screen(pane(prompt)).ready(prompt)
assert not Screen(pane(prompt, ['Requesting permission', '> 1. Yes'])).ready(prompt)
assert not Screen(pane(prompt, ['unexpected status'])).ready(prompt)
assert not Screen(pane('other text')).ready(prompt)
assert not Screen(pane(prompt, ['plan · Gemini 4 Neon · medium'])).ready(prompt)
`;
  const r = spawnSync('python3', ['-c', probe, fileURLToPath(new URL('./dispatch-agy-audit.sh', import.meta.url))],
    { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
});

test('agy dispatch fixture launches at most two Git setup commands per scenario', t => {
  const s = scenario(t);
  assert.ok(s.setupGitLaunches <= 2, `fixture setup launched git ${s.setupGitLaunches} times`);
});

test('agy fixture copies preserve base to c1 to head and isolation after mutation', t => {
  const a = scenario(t, { wtParent: 'nested parent/with "quotes" > sign' });
  assert.equal(git(a.repo, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(a.repo, 'rev-parse', 'HEAD'), a.base);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD'), a.head);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD^'), a.c1);
  assert.equal(git(a.wt, 'rev-parse', 'HEAD^^'), a.base);
  git(a.repo, 'config', 'audit.fixture', 'only-a');
  fs.writeFileSync(path.join(a.wt, 'only-a.txt'), 'staged only in a\n');
  git(a.wt, 'add', 'only-a.txt');
  assert.match(git(a.wt, 'ls-files', '--stage'), /only-a\.txt/);
  git(a.wt, 'commit', '-q', '-m', 'only a moves');
  const aOnlyCommit = git(a.wt, 'rev-parse', 'HEAD');
  assert.equal(git(a.wt, 'cat-file', '-t', `${aOnlyCommit}^{commit}`), 'commit');
  const b = scenario(t);
  const common = s => fs.realpathSync(path.resolve(s.wt, git(s.wt, 'rev-parse', '--git-common-dir')));
  assert.notEqual(common(a), common(b));
  assertObjectAbsent(b.wt, aOnlyCommit);
  assert.equal(git(b.repo, 'rev-parse', '--abbrev-ref', 'HEAD'), 'HEAD');
  assert.equal(git(b.repo, 'rev-parse', 'HEAD'), b.base);
  assert.equal(git(b.repo, 'rev-parse', 'main'), b.base);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD'), b.head);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD^'), b.c1);
  assert.equal(git(b.wt, 'rev-parse', 'HEAD^^'), b.base);
  assert.equal(git(b.wt, 'ls-files', '--stage').includes('only-a.txt'), false);
  assert.doesNotMatch(git(b.repo, 'config', '--local', '--list'), /audit\.fixture=/);
  assert.equal(b.head, a.head);
  assert.ok(fs.readFileSync(path.join(a.wt, '.git'), 'utf8').includes(a.repo));
  assert.ok(fs.readFileSync(path.join(b.wt, '.git'), 'utf8').includes(b.repo));
});

test('agy Herdr fixtures isolate states across concurrent launches and malformed input', async t => {
  const a = scenario(t);
  const b = scenario(t);
  const command = ['pane', 'read', PANE, '--source', 'visible'];
  const launch = s => new Promise((resolve, reject) => {
    const child = spawn(path.join(s.bin, 'herdr'), command, { env: s.env });
    let stdout = '';
    let stderr = '';
    child.stdout.on('data', chunk => { stdout += chunk; });
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.on('error', reject);
    child.on('close', (status, signal) => resolve({ status, signal, stdout, stderr, pid: child.pid }));
  });
  a.editPane(p => { p.input = 'only-a'; });
  b.editPane(p => { p.input = 'only-b'; });
  const [ar, br] = await Promise.all([launch(a), launch(b)]);
  assert.equal(ar.status, 0, ar.stderr);
  assert.equal(br.status, 0, br.stderr);
  assert.notEqual(ar.pid, br.pid);
  assert.match(ar.stdout, /only-a/);
  assert.doesNotMatch(ar.stdout, /only-b/);
  assert.match(br.stdout, /only-b/);
  assert.doesNotMatch(br.stdout, /only-a/);
  fs.writeFileSync(a.statePath, '{malformed');
  const broken = await launch(a);
  assert.notEqual(broken.status, 0);
  assert.equal(broken.signal, null);
  const again = await launch(b);
  assert.equal(again.status, 0, again.stderr);
  assert.match(again.stdout, /only-b/);
});

test('agy Herdr launcher keeps a real child for each CLI call', t => {
  const s = scenario(t, { traceHerdr: true });
  const before = s.herdrState().calls.length;
  const r = spawnSync(path.join(s.bin, 'herdr'), ['pane', 'read', PANE], { env: s.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(s.herdrState().calls.length, before + 1);
  const trace = path.join(s.dir, 'herdr-processes.jsonl');
  if (bunAvailable) {
    assert.ok(fs.existsSync(trace), 'fixture CLI did not record its real child process');
    const rows = fs.readFileSync(trace, 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(rows.length, before + 1);
    assert.equal(rows.at(-1).pid, r.pid);
    assert.deepEqual(rows.at(-1).argv, ['pane', 'read', PANE]);
    assert.match(rows.at(-1).runtime, /bun/);
  } else {
    assert.equal(fs.realpathSync(path.join(s.bin, 'herdr')), path.join(fakeDir, 'fake-herdr-pane.cjs'));
    assert.ok(r.pid > 0);
  }
});

test('agy Herdr Node fallback keeps the same CLI state transition', t => {
  const s = scenario(t, { herdrRuntime: 'node' });
  assert.equal(fs.realpathSync(path.join(s.bin, 'herdr')), path.join(fakeDir, 'fake-herdr-pane.cjs'));
  const r = s.run();
  assertDispatched(s, r, 1);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, promptFor(s, 1)], ['pane', 'send-keys', PANE, 'Enter']]);
});

test('agy Herdr child timeout terminates its direct child', t => {
  const s = scenario(t);
  s.editPane(p => { p.input = '/clear'; });
  s.setScenario({ slowClearGuardGet: 2 });
  const r = spawnSync(path.join(s.bin, 'herdr'), ['agent', 'get', 'agy-auditor'],
    { env: s.env, encoding: 'utf8', timeout: 100 });
  assert.equal(r.error?.code, 'ETIMEDOUT');
  assert.equal(r.signal, 'SIGTERM');
  assert.throws(() => process.kill(r.pid, 0), { code: 'ESRCH' });
});

test('agy Bun probe is bounded and reports a hung executable', t => {
  const dir = realTmpDir('mado-i1132-probe-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bun = path.join(dir, 'bun');
  fs.writeFileSync(bun, '#!/bin/sh\nexec sleep 5\n', { mode: 0o755 });
  const r = runHungBunProbe(import.meta.url,
    { env: { ...process.env, PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, `module load hung: ${out(r)}`);
  assert.notEqual(r.status, 0, 'a hung Bun probe silently selected Node');
  assert.match(r.stderr, /Bun version probe timed out/);
});

test('agy Node diagnostic selection names its runtime', t => {
  const dir = realTmpDir('mado-i1132-node-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const r = runNodeDiagnostic(import.meta.url,
    { env: { ...process.env, MADO_AGY_FIXTURE_RUNTIME: 'node', PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.status, 0, out(r));
  assert.match(r.stderr, /agy fixture runtime: Node v\d+/);
  assert.deepEqual(r.validation, { accepted: true, reason: null }, 'the real diagnostic call accepted no selected inner test');
  assert.deepEqual(r.inner, { identity: 'i1132 replacement inner context sentinel', pass: 1, fail: 0, skipped: false, complete: true });
});

// The inner test exists only in the selected child. Its diagnostic is emitted by the body, not module loading.
if (process.env.MADO_AGY_REPLACEMENT_INNER_NONCE) {
  test('i1132 replacement inner context sentinel', () => {
    console.error(`agy-inner-selected ${process.env.MADO_AGY_REPLACEMENT_INNER_NONCE}`);
  });
}

test('i1132 replacement child test runs with an isolated Node environment', t => {
  const nonce = crypto.randomUUID();
  const inherited = { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context' };
  const childEnv = { ...inherited, MADO_AGY_FIXTURE_RUNTIME: 'node', MADO_AGY_REPLACEMENT_INNER_NONCE: nonce };
  delete childEnv.NODE_TEST_CONTEXT;
  const before = { ...process.env };
  const r = spawnSync(process.execPath, ['--test', '--test-reporter=tap', '--test-name-pattern=^i1132 replacement inner context sentinel$', fileURLToPath(import.meta.url)],
    { env: childEnv, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, `selected child failed to complete: ${out(r)}`);
  assert.equal(r.status, 0, out(r));
  assert.match(r.stdout, new RegExp(`agy-inner-selected ${esc(nonce)}`));
  assert.deepEqual({ ...process.env }, before, 'child selection changed the parent environment');
});

test('i1132 replacement private hook cleans nonce directories on success and failure', t => {
  const root = realTmpDir('mado-i1132-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const before = { ...process.env };
  for (const throws of [false, true]) {
    const nonce = crypto.randomUUID();
    const hookDir = path.join(root, `nonce-${nonce}`);
    const env = { ...process.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce };
    const r = spawnSync(process.execPath, ['--require', privateHerdr, '-e', throws ? 'throw new Error("injected child failure")' : 'process.stdout.write("child body ran\\n")'],
      { env, encoding: 'utf8', timeout: 4000 });
    assert.equal(r.error, undefined, `private hook child did not complete: ${out(r)}`);
    assert.equal(r.status, throws ? 1 : 0, out(r));
    assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`), 'private hook did not run its cleanup');
    if (throws) assert.match(r.stderr, /injected child failure/);
    else assert.equal(r.stdout, 'child body ran\n');
    assert.equal(fs.existsSync(hookDir), false, `private hook left ${hookDir}`);
    assert.deepEqual({ ...process.env }, before, 'a child run changed the parent environment');
  }
  assert.deepEqual(fs.readdirSync(root), [], 'private hook left a nonce or temporary file');
});

test('i1132 replacement hung Bun helper probes despite inherited explicit Node mode', t => {
  const dir = realTmpDir('mado-i1132-hung-child-');
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.writeFileSync(path.join(dir, 'bun'), '#!/bin/sh\nexec sleep 5\n', { mode: 0o755 });
  const before = { ...process.env };
  const r = runHungBunProbe(import.meta.url,
    { env: { ...process.env, MADO_AGY_FIXTURE_RUNTIME: 'node', PATH: `${dir}:${process.env.PATH}` }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, out(r));
  assert.equal(r.signal, null, out(r));
  assert.notEqual(r.status, 0, 'the hung Bun probe inherited explicit Node selection');
  assert.match(r.stderr, /Bun version probe timed out/);
  assert.deepEqual({ ...process.env }, before, 'hung probe changed the parent environment');
});

test('i1132 replacement diagnostic executes exact innermost child once with a real hook', t => {
  const root = realTmpDir('mado-i1132-inner-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const before = { ...process.env };
  const r = runNodeDiagnostic(import.meta.url, { env: { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context',
    MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 });
  assert.equal(r.error, undefined, out(r));
  assert.equal(r.status, 0, out(r));
  assert.deepEqual(r.inner, { identity: INNER_ID, pass: 1, fail: 0, skipped: false, complete: true }, 'the innermost selected result was not verified');
  assert.deepEqual(r.validation, { accepted: true, reason: null });
  assert.match(r.stdout, new RegExp(`^ok 1 - ${esc(INNER_ID)}$`, 'm'));
  assert.match(r.stderr, /agy fixture runtime: Node v\d+/);
  assert.match(r.stderr, new RegExp(`agy-inner-selected ${esc(nonce)}`));
  assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.equal(fs.existsSync(hookDir), false, 'the selected child left its hook directory');
  assert.deepEqual({ ...process.env }, before, 'diagnostic child changed the parent environment');
});

test('i1132 replacement wrong innermost name is rejected despite child exit zero', t => {
  const root = realTmpDir('mado-i1132-wrong-name-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const wrong = 'i1132 replacement nonexistent inner identity';
  const before = { ...process.env };
  const r = runNodeDiagnostic(import.meta.url, { env: { ...process.env, NODE_TEST_CONTEXT: 'inherited-parent-context',
    MADO_FIXTURE_AGY_HOOK_DIR: hookDir, MADO_FIXTURE_AGY_HOOK_NONCE: nonce }, encoding: 'utf8', timeout: 4000 }, wrong);
  assert.equal(r.status, 0, `the negative control did not expose Node's zero-exit skip: ${out(r)}`);
  assert.deepEqual(r.validation, { accepted: false, reason: 'identity' });
  assert.equal(r.inner?.pass, 0);
  assert.doesNotMatch(r.stdout, new RegExp(`^ok 1 - ${esc(wrong)}$`, 'm'));
  assert.equal(fs.existsSync(hookDir), false);
  assert.deepEqual({ ...process.env }, before);
});

test('i1132 replacement inner validator rejects each missing fact', () => {
  assert.equal(typeof privateProbe.validateSelectedNodeResult, 'function', 'private inner-result validator is absent');
  const exact = { identity: INNER_ID, pass: 1, fail: 0, skipped: false, complete: true };
  assert.deepEqual(privateProbe.validateSelectedNodeResult(exact, INNER_ID), { accepted: true, reason: null });
  for (const [field, value, reason] of [
    ['identity', 'other test', 'identity'], ['pass', 0, 'pass'], ['fail', 1, 'fail'],
    ['skipped', true, 'skipped'], ['complete', false, 'complete'],
  ]) {
    assert.deepEqual(privateProbe.validateSelectedNodeResult({ ...exact, [field]: value }, INNER_ID),
      { accepted: false, reason }, `${field} was not required`);
  }
  assert.deepEqual(privateProbe.validateSelectedNodeResult({}, INNER_ID), { accepted: false, reason: 'complete' });
});

test('i1132 replacement inner TAP parser rejects contradictory status and ordinal', () => {
  assert.equal(typeof privateProbe.parseSelectedTap, 'function', 'private inner TAP parser is absent');
  const exact = ['TAP version 13', `# Subtest: ${INNER_ID}`, `ok 1 - ${INNER_ID}`,
    '1..1', '# tests 1', '# pass 1', '# fail 0', '# cancelled 0', '# skipped 0', '# todo 0', ''].join('\n');
  assert.deepEqual(privateProbe.validateSelectedNodeResult(privateProbe.parseSelectedTap(exact), INNER_ID),
    { accepted: true, reason: null });
  for (const mutated of [exact.replace(`ok 1 - ${INNER_ID}`, `not ok 1 - ${INNER_ID}`),
    exact.replace(`ok 1 - ${INNER_ID}`, `ok 2 - ${INNER_ID}`),
    exact.replace(`# Subtest: ${INNER_ID}`, '# Subtest: wrong identity')]) {
    assert.deepEqual(privateProbe.validateSelectedNodeResult(privateProbe.parseSelectedTap(mutated), INNER_ID),
      { accepted: false, reason: 'complete' }, 'contradictory inner TAP was accepted');
  }
});

test('i1132 replacement normal Herdr CLI ignores private hook environment', t => {
  const s = scenario(t, { traceHerdr: true });
  const root = realTmpDir('mado-i1132-cli-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const hookDir = path.join(root, 'nonce-cli');
  const args = ['pane', 'read', PANE, '--source', 'visible'];
  const before = s.herdrState().calls.length;
  const ordinary = spawnSync(path.join(s.bin, 'herdr'), args, { env: s.env, encoding: 'utf8', timeout: 4000 });
  assert.equal(ordinary.status, 0, out(ordinary));
  const withFlags = spawnSync(path.join(s.bin, 'herdr'), args, { env: { ...s.env, MADO_FIXTURE_AGY_HOOK_DIR: hookDir,
    MADO_FIXTURE_AGY_HOOK_NONCE: 'cli' }, encoding: 'utf8', timeout: 4000 });
  assert.equal(withFlags.status, 0, out(withFlags));
  assert.equal(withFlags.stdout, ordinary.stdout, 'hook flags changed the fake pane response');
  assert.equal(s.herdrState().calls.length, before + 2, 'hook flags bypassed the fake pane');
  assert.doesNotMatch(withFlags.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.existsSync(hookDir), false);
  if (bunAvailable) {
    const rows = fs.readFileSync(path.join(s.dir, 'herdr-processes.jsonl'), 'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(rows.length, before + 2);
    assert.deepEqual(rows.at(-1).argv, args);
  }
});

test('i1132 replacement hook cleans only its owned nonce and preserves a sibling', t => {
  const root = realTmpDir('mado-i1132-owned-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const sibling = path.join(root, 'nonce-sibling');
  fs.mkdirSync(sibling);
  const siblingFile = path.join(sibling, 'keep');
  fs.writeFileSync(siblingFile, 'keep-sibling-bytes');
  const before = { ...process.env };
  for (const throws of [false, true]) {
    const nonce = crypto.randomUUID();
    const hookDir = path.join(root, `nonce-${nonce}`);
    const r = hookChild(hookDir, nonce, throws ? 'throw new Error("owned child failure")' : 'process.stdout.write("owned child success")');
    assert.equal(r.status, throws ? 1 : 0, out(r));
    assert.match(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
    assert.equal(fs.existsSync(hookDir), false);
    assert.equal(fs.readFileSync(siblingFile, 'utf8'), 'keep-sibling-bytes');
    assert.deepEqual({ ...process.env }, before);
  }
});

test('i1132 replacement preexisting hook target is refused without deletion', t => {
  const root = realTmpDir('mado-i1132-preexisting-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  fs.mkdirSync(hookDir);
  const sentinel = path.join(hookDir, 'keep');
  fs.writeFileSync(sentinel, 'preexisting-bytes');
  const before = fs.lstatSync(hookDir);
  const r = hookChild(hookDir, nonce, 'process.stdout.write("should not run")');
  assert.notEqual(r.status, 0, out(r));
  assert.match(r.stderr, /hook target already exists/);
  assert.doesNotMatch(r.stderr, /agy-private-hook-cleaned/);
  assert.equal(r.stdout, '');
  assert.equal(fs.readFileSync(sentinel, 'utf8'), 'preexisting-bytes');
  const after = fs.lstatSync(hookDir);
  assert.equal(after.ino, before.ino);
  assert.equal(after.mode, before.mode);
});

test('i1132 replacement wrong nonce and invalid parent preserve neighboring content', t => {
  const root = realTmpDir('mado-i1132-bad-hook-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const neighbor = path.join(root, 'neighbor');
  fs.writeFileSync(neighbor, 'neighbor-bytes');
  const wrong = path.join(root, 'nonce-A');
  const mismatch = hookChild(wrong, 'B', 'process.stdout.write("should not run")');
  assert.notEqual(mismatch.status, 0, out(mismatch));
  assert.match(mismatch.stderr, /hook nonce does not match directory/);
  assert.doesNotMatch(mismatch.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.existsSync(wrong), false);
  const parentFile = path.join(root, 'ordinary-file');
  fs.writeFileSync(parentFile, 'parent-bytes');
  const badPath = path.join(parentFile, 'nonce-C');
  const invalid = hookChild(badPath, 'C', 'process.stdout.write("should not run")');
  assert.notEqual(invalid.status, 0, out(invalid));
  assert.match(invalid.stderr, /hook parent is not a directory/);
  assert.doesNotMatch(invalid.stderr, /agy-private-hook-cleaned/);
  assert.equal(fs.readFileSync(neighbor, 'utf8'), 'neighbor-bytes');
  assert.equal(fs.readFileSync(parentFile, 'utf8'), 'parent-bytes');
  assert.deepEqual(fs.readdirSync(root).sort(), ['neighbor', 'ordinary-file']);
});

test('i1132 replacement hook refuses a replacement directory at exit', t => {
  const root = realTmpDir('mado-i1132-replaced-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const moved = path.join(root, 'owned-moved');
  const body = `const fs=require('node:fs');fs.renameSync(${JSON.stringify(hookDir)},${JSON.stringify(moved)});`
    + `fs.mkdirSync(${JSON.stringify(hookDir)});fs.writeFileSync(${JSON.stringify(path.join(hookDir, 'keep'))},'replacement-bytes');`;
  const r = hookChild(hookDir, nonce, body);
  assert.doesNotMatch(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.match(r.stderr, /hook ownership lost/);
  assert.equal(fs.readFileSync(path.join(hookDir, 'keep'), 'utf8'), 'replacement-bytes');
  assert.equal(fs.readFileSync(path.join(moved, 'nonce'), 'utf8'), nonce);
  assert.notEqual(fs.lstatSync(hookDir).ino, fs.lstatSync(moved).ino);
});

test('i1132 replacement hook refuses a symlink to its moved original', t => {
  const root = realTmpDir('mado-i1132-symlink-');
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const nonce = crypto.randomUUID();
  const hookDir = path.join(root, `nonce-${nonce}`);
  const moved = path.join(root, 'owned-moved');
  const body = `const fs=require('node:fs');fs.renameSync(${JSON.stringify(hookDir)},${JSON.stringify(moved)});`
    + `fs.writeFileSync(${JSON.stringify(path.join(moved, 'keep'))},'target-bytes');`
    + `fs.symlinkSync(${JSON.stringify(moved)},${JSON.stringify(hookDir)});`;
  const r = hookChild(hookDir, nonce, body);
  assert.doesNotMatch(r.stderr, new RegExp(`agy-private-hook-cleaned ${esc(nonce)}`));
  assert.match(r.stderr, /hook ownership lost/);
  assert.equal(fs.lstatSync(hookDir).isSymbolicLink(), true);
  assert.equal(fs.readFileSync(path.join(moved, 'keep'), 'utf8'), 'target-bytes');
  assert.equal(fs.readFileSync(path.join(moved, 'nonce'), 'utf8'), nonce);
});

// ---------------------------------------------------------------------------------------------------------------
// The synthesis request template.

test('i1005 T1 the synthesis template has exactly the eleven placeholders, each at least once', () => {
  const text = readText(templatePath, 'the synthesis template');
  const found = [...new Set((text.match(/\{\{[^}]*\}\}/g) || []).map(p => p.slice(2, -2)))].sort();
  assert.deepEqual(found, [...PLACEHOLDERS].sort());
});

test('i1005 T2 the filled request round-trips to the template (no placeholder left, none swapped)', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const filled = readText(a.request, 'the filled synthesis request');
  assert.ok(!filled.includes('{{'), 'a placeholder was left unfilled');
  const values = { ROUND, HEAD: s.head, BASE: s.base, TREE: a.tree, AUDIT_REQUEST: a.requests.gpt, OPUS_AUDIT_REQUEST: a.requests.opus,
    GPT_REPORT: a.stage1.gpt, OPUS_REPORT: a.stage1.opus, DIFF: a.diff, REPORT: a.report, REPORT_TASK: `${ROUND}-agy1` };
  let back = filled;
  for (const [key, value] of Object.entries(values).sort((x, y) => y[1].length - x[1].length)) back = back.split(value).join(`{{${key}}}`);
  assert.equal(back, readText(templatePath, 'the synthesis template'));
});

test('i1005 T3 the filled request carries the rules and the report shape, and names only round files', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  const raw = readText(a.request, 'the filled synthesis request');
  const text = raw.replace(/\s+/g, ' ');
  for (const re of [/CONFIRMED/, /REFUTED/, /UNVERIFIABLE/, new RegExp(esc(`${a.tree}/docs/agents/audit-dimensions.md`)), /no shell commands/i, /file read tool/i,
    new RegExp(`Report-Task: ${ROUND}-agy1\\b`), /STAGE1 gpt=/, /COUNT C/, /BLOCKING C/, /VERDICT/, new RegExp(`\\bonly\\b.{0,80}${esc(a.report)}`, 'i')]) {
    assert.match(text, re);
  }
  // Every absolute path the auditor is told to read lies in this attempt's round folder; it may write only the report.
  const paths = [...raw.matchAll(/(\/[^\s`'")]+)/g)].map(m => m[1].replace(/[.,:;]+$/, ''));
  for (const p of paths) assert.ok(p.startsWith(a.round + '/') || p === a.report || p.startsWith(a.tree), `the request names ${p} outside the round folder`);
  assert.ok(!raw.includes(s.wt), 'the request names the task worktree, which the auditor cannot read');
});

// ---------------------------------------------------------------------------------------------------------------
// Dispatch.

test('i1005 D1 happy path: round files, /clear, the prompt with Enter, the acknowledgment and the record', t => {
  const s = scenario(t);
  const r = s.run();
  assertDispatched(s, r, 1);
  noLeak(r, 'D1');
  const a = s.attempt(1);
  const round = files(a.round).filter(f => !f.startsWith('tree/'));
  assert.deepEqual(round, ['diff.patch', 'prompt.txt', 'request.md', `stage1/gpt-report/${ROUND}.md`, `stage1/gpt-request/${path.basename(s.requests['gpt-auditor'])}`,
    `stage1/opus-report/${ROUND}.md`, `stage1/opus-request/${path.basename(s.requests['opus-auditor'])}`].sort());
  for (const name of AUDITORS) {
    assert.equal(readText(a.stage1[SHORT[name]], `${name} report copy`), fs.readFileSync(s.reports[name], 'utf8'));
    assert.equal(readText(a.requests[SHORT[name]], `${name} request copy`), fs.readFileSync(s.requests[name], 'utf8'));
  }
  assert.equal(fs.existsSync(a.report), false, 'the dispatcher wrote the report');
  const prompt = promptFor(s, 1);
  assert.equal(readText(a.prompt, 'the prompt file'), prompt);
  // Exactly: /clear typed, Enter, the prompt typed, Enter; never herdr agent prompt (it presses Enter whatever is on
  // the screen, and approves a card herdr shows as done; fix2 probe).
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter'],
    ['pane', 'send-text', PANE, prompt], ['pane', 'send-keys', PANE, 'Enter']]);
  assert.ok(!s.calls().some(a => a[0] === 'agent' && a[1] === 'prompt'), 'herdr agent prompt was used');
  const p = s.herdrState().panes[PANE];
  assert.deepEqual(p.conversation, [prompt], 'the earlier conversation was not cleared, or the prompt was not submitted');
  assert.equal(p.agent.status, 'working');
  const rec = s.finalRecord();
  assert.equal(rec.task, ROUND);
  assert.equal(rec.head, s.head);
  assert.equal(rec.attempts.length, 1);
  const at = rec.attempts[0];
  assert.equal(at.head, s.head);
  assert.equal(at.report, a.report);
  assert.equal(at.report_task, `${ROUND}-agy1`);
  assert.equal(at.round_dir, a.round);
  assert.equal(at.pane, PANE);
  assert.deepEqual(at.stage1, { gpt: s.reports['gpt-auditor'], opus: s.reports['opus-auditor'] });
  assert.match(at.dispatched_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  assert.equal(at.acked, true);
  for (const c of s.calls()) assert.ok(!c.join(' ').includes(SKIP_FLAG), 'the skip-permissions flag reached herdr');
});

test('i1005 D2 the diff file is the real range and a configured diff.external never runs', t => {
  const s = scenario(t);
  const ext = path.join(s.dir, 'ext.sh');
  const marker = path.join(s.dir, 'MARKER');
  fs.writeFileSync(ext, `#!/bin/sh\ntouch '${marker}'\necho EXT\n`, { mode: 0o755 });
  git(s.wt, 'config', 'diff.external', ext);
  dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff file');
  assert.ok(patch.includes('fix a'), 'the log of the range is in the file');
  assert.match(patch, /^-one$/m);
  assert.match(patch, /^\+two$/m);
  assert.ok(!patch.includes('EXT'), 'the external diff tool output is in the file');
  assert.equal(fs.existsSync(marker), false, 'the external diff tool ran');
});

test('i1005 D3 the diff file covers base..head, every commit of the range and only it', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1);
  const patch = readText(s.attempt(1).diff, 'the diff file');
  for (const text of ['add b', 'fix a', 'src/b.txt', 'src/a.txt']) assert.ok(patch.includes(text), text);
  const narrow = scenario(t);
  dispatchAndFinish(narrow, 1, { base: narrow.c1 });
  const inner = readText(narrow.attempt(1).diff, 'the diff file');
  assert.ok(inner.includes('fix a') && inner.includes('src/a.txt'), inner);
  assert.ok(!inner.includes('src/b.txt') && !inner.includes('add b'), 'a commit before --base is in the file');
});

test('i1005 D4 the tree is the head\'s tracked files only (no untracked file, no .git, head content)', t => {
  const s = scenario(t);
  fs.writeFileSync(path.join(s.wt, 'src', 'a.txt'), 'dirty, not committed\n');
  dispatchAndFinish(s, 1);
  const a = s.attempt(1);
  assert.deepEqual(files(a.tree), ['src/a.txt', 'src/b.txt']);
  assert.equal(readText(path.join(a.tree, 'src', 'a.txt'), 'tree a.txt'), 'two\n');
});
for (const row of REFUSALS) {
  test(`i1005 D5 refused, nothing written or typed: ${row.name}`, t => {
    const s = scenario(t);
    const { over, argv, dirOf } = row.prep(s);
    assertConserved(s, () => (argv ? s.runArgs(argv) : s.run(over)), row.reason, { usage: row.usage, label: row.name, dirOf });
    assert.equal(fs.existsSync(s.finalPath), false, `${row.name}: a final record was written`);
  });
}

test('i1005 D6 /clear that leaves the conversation is refused: no round file, no prompt, no attempt counted', t => {
  const s = scenario(t, { scenario: { clearFails: true } });
  const before = listing(s.agyDir);
  const r = s.run();
  assertRefused(r, /clear/, { label: 'D6' });
  assert.deepEqual(listing(s.agyDir), before, 'a refused dispatch wrote round files');
  assert.equal(fs.existsSync(s.finalPath), false);
  assert.deepEqual(s.changing(), [['pane', 'send-text', PANE, '/clear'], ['pane', 'send-keys', PANE, 'Enter']]);
  s.setScenario({});
  dispatchAndFinish(s, 1);
});

test('i1005 D7 attempts go 1 -> 2 -> refused (ask the owner); a new head starts at 1 and moves the old files aside', t => {
  const s = scenario(t);
  dispatchAndFinish(s, 1, {}, { report: 'attempt 1 report\n' });
  const second = dispatchAndFinish(s, 2);
  noLeak(second, 'D7 run 2');
  const before = fs.readFileSync(s.finalPath);
  assertConserved(s, () => s.run(), /ask the owner/, { label: 'D7 run 3' });
  assert.deepEqual(fs.readFileSync(s.finalPath), before, 'a refused third attempt changed the record');
  assert.deepEqual(s.finalRecord().attempts.map(a => a.report_task), [`${ROUND}-agy1`, `${ROUND}-agy2`]);

  const head1 = s.head;
  fs.writeFileSync(path.join(s.wt, 'src', 'a.txt'), 'three\n');
  git(s.wt, 'commit', '-q', '-am', 'fix2');
  const head2 = git(s.wt, 'rev-parse', 'HEAD');
  s.writeStage1(s.stage1Record(head2));
  for (const name of AUDITORS) s.writeReport(name, s.stage1Text(name, head2));
  s.head = head2;
  const moved = s.run({ head: head2 });
  assertDispatched(s, moved, 1, { head: head2 });
  const a = s.attempt(1);
  const tag = head1.slice(0, 7);
  assert.equal(readText(`${a.report}.${tag}.prev`, 'the moved-aside head1 report'), 'attempt 1 report\n');
  assert.ok(fs.existsSync(path.join(`${a.round}.${tag}.prev`, 'request.md')), 'the head1 round folder was not moved aside');
  assert.ok(readText(a.request, 'the head2 request').includes(head2), 'the head2 request names head2');
  assert.equal(readText(path.join(a.tree, 'src', 'a.txt'), 'the head2 tree'), 'three\n');
  const rec = s.finalRecord();
  assert.deepEqual(rec.attempts.map(x => [x.head, x.report_task]), [[head2, `${ROUND}-agy1`]]);
});

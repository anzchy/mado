import { chmodSync } from 'node:fs';
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';
import { cacheKey, FORMAT } from './cache-key.mjs';
import { verdict } from './walking-skeleton.mjs';
import { snapshot } from '../perf/gate-progress.mjs';
import { summaryLine } from '../../.agents/skills/mado-verify/scripts/tdd-separation.mjs';

const hash = c => c.repeat(64);
const base = { workspace: '/Users/runner/work/mado/mado', family: 'spm', manifest: hash('a'), inputs: hash('b'), os: 'macOS', arch: 'ARM64',
  xcodeVersion: 'Xcode 26.6\nBuild version 17F113\n',
  swiftVersion: 'swift-driver version: 1.148.6 Apple Swift version 6.3.3 (swiftlang-6.3.3.1.3 clang-2100.1.1.101)\nTarget: arm64-apple-macosx26.0\n' };

test('key names family, format, runner, Xcode build, toolchain, workspace, manifest and inputs; prefix drops only the inputs', () => {
  const { key, prefix } = cacheKey(base);
  assert.equal(FORMAT, 1);
  assert.match(prefix, new RegExp(`^spm-v${FORMAT}-macOS-ARM64-xcode17F113-swift[0-9a-f]{16}-workspace${digest(base.workspace)}-${hash('a')}-$`));
  assert.equal(key, `${prefix}${hash('b')}`);
});

test('every input that can change the build changes the key, and all but the inputs hash change the prefix', () => {
  const { key, prefix } = cacheKey(base);
  const variants = {
    family: { family: 'dd' }, os: { os: 'Linux' }, arch: { arch: 'X64' },
    xcode: { xcodeVersion: 'Xcode 26.7\nBuild version 17G1\n' },
    swift: { swiftVersion: 'Apple Swift version 6.3.4 (swiftlang-6.3.4)\n' },
    manifest: { manifest: hash('c') },
  };
  for (const [name, change] of Object.entries(variants)) {
    const other = cacheKey({ ...base, ...change });
    assert.notEqual(other.prefix, prefix, name);
    assert.notEqual(other.key, key, name);
  }
  const inputs = cacheKey({ ...base, inputs: hash('d') });
  assert.equal(inputs.prefix, prefix);
  assert.notEqual(inputs.key, key);
});

test('missing or malformed parts are errors, never a weaker key', () => {
  for (const change of [{ family: 'x' }, { manifest: '' }, { inputs: '' }, { inputs: 'abc' }, { os: '' }, { arch: undefined },
    { xcodeVersion: 'Xcode 26.6' }, { swiftVersion: 'Target: arm64' }]) {
    assert.throws(() => cacheKey({ ...base, ...change }), undefined, JSON.stringify(change));
  }
});

const digest = value => createHash('sha256').update(value).digest('hex').slice(0, 16);
const workspaces = ['/Users/runner/work/legacy-app/legacy-app', base.workspace,
  '/opt/runner/work/mado/mado', '/tmp/CI checkout/项目/mado'];

for (const family of ['spm', 'dd']) {
  test(`${family}: checkout paths isolate keys and prefixes while preserving every other component`, () => {
    const results = workspaces.map(workspace => {
      const args = { ...base, family, workspace };
      const result = cacheKey(args);
      const originalPrefix = `${family}-v1-macOS-ARM64-xcode17F113-swift${digest(base.swiftVersion.trim().split('\n')[0])}-`;
      const expectedPrefix = `${originalPrefix}workspace${digest(workspace)}-${base.manifest}-`;
      assert.deepEqual(result, { prefix: expectedPrefix, key: expectedPrefix + base.inputs });
      assert.deepEqual(cacheKey(args), result, 'same workspace is deterministic');
      assert.equal(result.prefix.replace(`workspace${digest(workspace)}-`, ''), originalPrefix + base.manifest + '-');
      assert.equal(result.key.replace(`workspace${digest(workspace)}-`, ''), originalPrefix + base.manifest + '-' + base.inputs);
      return result;
    });
    assert.equal(new Set(results.map(result => result.key)).size, workspaces.length);
    assert.equal(new Set(results.map(result => result.prefix)).size, workspaces.length);
  });

  test(`${family}: missing, empty or non-absolute workspace is an error`, () => {
    const { workspace, ...withoutWorkspace } = { ...base, family };
    assert.throws(() => cacheKey(withoutWorkspace), /workspace/i);
    for (const workspace of [undefined, null, '', 'relative/checkout']) {
      assert.throws(() => cacheKey({ ...base, family, workspace }), /workspace/i);
    }
  });
}

// Real toolchain/process/filesystem integration; the production build caches target macOS.
test('CLI reads GITHUB_WORKSPACE for both cache families and rejects missing or empty workspace',
  { skip: process.platform !== 'darwin' }, t => {
    const directory = mkdtempSync(join(tmpdir(), 'mado-cache-key-'));
    t.after(() => rmSync(directory, { recursive: true, force: true }));
    const versions = {
      xcodeVersion: execFileSync('xcodebuild', ['-version'], { encoding: 'utf8' }),
      swiftVersion: execFileSync('xcrun', ['swift', '--version'], { encoding: 'utf8' }),
    };
    let invocation = 0;
    const invoke = (family, workspace) => {
      const output = join(directory, `output-${invocation++}`);
      const env = { ...process.env, RUNNER_OS: base.os, RUNNER_ARCH: base.arch, GITHUB_OUTPUT: output };
      delete env.GITHUB_WORKSPACE;
      if (workspace !== undefined) env.GITHUB_WORKSPACE = workspace;
      const run = spawnSync(process.execPath, [fileURLToPath(new URL('./cache-key.mjs', import.meta.url)),
        family, base.manifest, base.inputs], { cwd: directory, env, encoding: 'utf8', timeout: 30000 });
      assert.ifError(run.error);
      assert.equal(run.signal, null);
      return { run, content: existsSync(output) ? readFileSync(output, 'utf8') : '' };
    };
    for (const family of ['spm', 'dd']) {
      const contents = workspaces.slice(0, 2).map(workspace => {
        const { run, content } = invoke(family, workspace);
        assert.equal(run.status, 0, run.stdout + run.stderr);
        const { key, prefix } = cacheKey({ ...base, ...versions, family, workspace });
        assert.equal(run.stdout, `cache-key: ${key}\n`);
        assert.equal(content, `key=${key}\nprefix=${prefix}\n`);
        return content;
      });
      assert.notEqual(contents[0], contents[1]);
      for (const workspace of [undefined, '']) {
        const { run, content } = invoke(family, workspace);
        assert.notEqual(run.status, 0);
        assert.match(run.stderr, /workspace/i);
        assert.doesNotMatch(run.stdout, /cache-key:/);
        assert.equal(content, '');
      }
    }
  });

test('coverage cache key includes the exact atomic instrumentation identity', () => {
  const regular = cacheKey(base);
  const atomic = cacheKey({ ...base, family: 'spm-coverage' });
  assert.match(atomic.prefix, /^spm-coverage-v1-atomic[0-9a-f]{16}-/);
  assert.notEqual(atomic.prefix, regular.prefix);
  assert.equal(atomic.key, atomic.prefix + base.inputs);
});

test('#1124 a successful build cannot hide subsequent failed checks in the owner summary', () => {
  const head = 'a'.repeat(40);
  const separation = summaryLine({ verdict: 'error', mode: 'mandatory', reason: 'cannot write report' });
  const summary = `head=${head}\nxcodebuild=0\nfuture-lane=1\n${separation}\n`;
  for (const end of ['', 'DONE\n']) {
    const view = snapshot(summary + end, head);
    assert.deepEqual(view.failures, { 'future-lane': 1, 'tdd-separation': 1 });
    assert.equal(view.diagnosticOnly, true);
  }
});

// Only this workflow's lowercase event names, boolean inputs and logical operators
// share JS semantics. Fail on unfamiliar syntax instead of guessing how Actions treats it.
function evaluate(expression, event, tests) {
  if (expression.startsWith('${{ ') && expression.endsWith(' }}')) expression = expression.slice(4, -3);
  assert.match(expression, /^(?:github\.event_name|inputs\.app_tests|'[a-z_-]+'|[ ()]|!=|==|&&|\|\|)+$/);
  return runInNewContext(expression, { github: { event_name: event }, inputs: { app_tests: tests } });
}

test('#1124 restored DerivedData still gets one unsigned, incrementally hashed build for the requested mode', t => {
  const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
  const block = id => workflow.split(new RegExp(`^  ${id}:\\n`, 'm'))[1].split(/^  [\w-]+:\n/m)[0];
  // #1140: the one build is in App build; App tests runs the union, which the App test outcome is read from.
  const app = block('app-build');
  assert.equal(app.match(/\bxcodebuild\b/g)?.length, 1);
  const steps = app.split(/^      - name: /m);
  const build = steps.find(step => step.startsWith('Build unsigned app\n'));
  const check = steps.find(step => step.startsWith('Build App tests\n'));
  const plan = steps.find(step => step.startsWith('Plan App groups\n'));
  const runTests = block('app-tests').split(/^      - name: /m).find(step => step.startsWith('Run App tests\n'));
  const action = build.match(/^          BUILD_ACTION: \$\{\{ (.+) \}\}$/m)[1];
  const condition = step => step.match(/^        if: (.+)$/m)[1];
  assert.ok(steps.findIndex(step => step.startsWith('Restore DerivedData\n')) > 0);
  assert.ok(steps.indexOf(build) > steps.findIndex(step => step.startsWith('Restore DerivedData\n')));
  const script = build.match(/^        run: \|\n((?:          .*\n)+)/m)[1];
  const cwd = mkdtempSync(join(tmpdir(), 'mado-cached-build-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  for (const command of ['xcodebuild', 'node']) {
    writeFileSync(join(cwd, command), `#!/bin/sh\necho ${command}\nprintf '%s\\n' "$@"\n`, { mode: 0o755 });
  }
  for (const [event, tests, expected, enabled] of [
    ['pull_request', undefined, 'build-for-testing', true], ['push', undefined, 'build-for-testing', true],
    ['workflow_dispatch', true, 'build-for-testing', true], ['workflow_dispatch', false, 'build', false],
  ]) {
    const BUILD_ACTION = evaluate(action, event, tests);
    assert.equal(BUILD_ACTION, expected);
    const verifyBundles = evaluate(condition(check), event, tests);
    const planned = evaluate(condition(plan), event, tests);
    const execute = evaluate(condition(runTests), event, tests);
    assert.equal(verifyBundles, enabled);
    assert.equal(planned, enabled);
    assert.equal(execute, enabled);
    const run = spawnSync('/bin/bash', ['-e', '-c', script], { cwd, encoding: 'utf8', env: { PATH: cwd, BUILD_ACTION } });
    assert.equal(run.status, 0, run.stderr);
    assert.deepEqual(run.stdout.trim().split('\n'), [
      'xcodebuild', expected, '-scheme', 'Mado', '-destination', 'platform=macOS',
      'CODE_SIGNING_ALLOWED=NO', '-derivedDataPath', '.build/dd-ci',
      'OTHER_SWIFT_FLAGS=$(inherited) -enable-incremental-file-hashing',
      'node', 'scripts/name-checks/built-product.mjs', '.build/dd-ci/Build/Products/Debug/Mado.app',
      '--entitlements', 'App/Resources/Mado.entitlements',
    ], event);
    const result = verdict({ CHANGES: 'success', NATIVE: 'true', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'success',
      MACUI: 'success', APP_JOB: 'success', UNSIGNED_BUILD: 'success', EVENT_NAME: event,
      APP_TESTS: String(tests ?? ''), APP_TEST_STEP: execute ? 'success' : 'skipped',
      APP_RETRIED: 'false', APP_FORMAL: String(execute) });
    assert.equal(result.ok, true, result.reason);
    assert.equal(result.formalAppEvidence, enabled);
  }

  const verify = check.match(/^        run: \|\n((?:          .*\n)+)/m)[1];
  const products = join(cwd, '.build/dd-ci/Build/Products/Debug');
  const binaries = [join(products, 'MadoAppTests.xctest/Contents/MacOS/MadoAppTests'),
    join(products, 'Mado.app/Contents/PlugIns/MadoHostedFocusTests.xctest/Contents/MacOS/MadoHostedFocusTests')];
  for (const file of binaries) {
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, '', { mode: 0o755 });
  }
  const verifyStatus = () => spawnSync('/bin/bash', ['-e', '-c', verify], { cwd, env: { PATH: cwd } }).status;
  assert.equal(verifyStatus(), 0);
  for (const file of binaries) {
    renameSync(file, file + '.missing');
    assert.equal(verifyStatus(), 1, file);
    renameSync(file + '.missing', file);
    chmodSync(file, 0o644);
    assert.equal(verifyStatus(), 1, file);
    chmodSync(file, 0o755);
    assert.equal(verifyStatus(), 0);
  }
});

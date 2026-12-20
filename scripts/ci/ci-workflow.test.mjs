// Structural checks on .github/workflows/ci.yml that keep the required checks and the main-branch guarantees intact.
import test from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { verdict as oldBaseVerdict } from './fixtures/walking-skeleton-b213bb18.mjs';

const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
const BASELINE_BUILD = "xcodebuild \"$BUILD_ACTION\" -scheme Mado -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -derivedDataPath .build/dd-ci";
const HASHING_SETTING = "'OTHER_SWIFT_FLAGS=$(inherited) -enable-incremental-file-hashing'";
const jobBlock = id => {
  const match = workflow.match(new RegExp(`^  ${id}:\\n([\\s\\S]*?)(?=^  [a-z][a-z0-9-]*:\\n|(?![\\s\\S]))`, 'm'));
  assert.ok(match, `job ${id} exists`);
  return match[1];
};

test('main pushes and dispatches never share a concurrency group; pull requests cancel older runs', () => {
  assert.match(workflow, /^  group: \$\{\{ github\.workflow \}\}-\$\{\{ github\.event_name == 'pull_request' && github\.ref \|\| github\.run_id \}\}$/m);
  assert.match(workflow, /^  cancel-in-progress: \$\{\{ github\.event_name == 'pull_request' \}\}$/m);
});

test('App tests has a static readable job name even when the job is skipped', () => {
  const name = jobBlock('app-tests').match(/^    name: (.+)$/m)?.[1];
  assert.doesNotMatch(name ?? '', /\$\{\{|\}\}/, 'skipped jobs must not expose an unevaluated expression');
  assert.equal(name, 'App tests');
});

for (const [job, name] of [['app-build', 'Build App tests'], ['app-build', 'Plan App groups'], ['app-tests', 'Download App plan'],
  ['app-tests', 'Download App group results'], ['app-tests', 'Run App tests']]) {
  test(`App-test step ${name} in ${job} retains the dispatch input condition`, () => {
    assert.match(stepIn(job, name), /^        if: github\.event_name != 'workflow_dispatch' \|\| inputs\.app_tests$/m,
      `${name} must respect dispatch app_tests=false`);
  });
}

test('required checks retain their public names', () => {
  assert.match(jobBlock('walking-skeleton'), /^    name: Walking skeleton$/m);
  const prBody = readFileSync(new URL('../../.github/workflows/pr-body.yml', import.meta.url), 'utf8');
  const prGates = readFileSync(new URL('../../.github/workflows/pr-body-gates.yml', import.meta.url), 'utf8');
  assert.ok(prBody.split('\n').includes('    name: Agent tooling'));
  assert.ok(prBody.split('\n').includes('    name: Agent tooling tests'));
  assert.equal(prBody.split('\n').filter(line => line === '    name: Agent tooling').length, 1);
  assert.ok(prGates.split('\n').includes('    name: PR body Gates'));
});

test('App build keeps the exact unsigned build as its own step, and Walking skeleton reads that step through App tests', () => {
  assert.doesNotMatch(workflow, /^  unsigned-build:$/m, 'no separate unsigned-build job');
  const app = jobBlock('app-build');
  const steps = app.split(/^      - name: /m);
  const build = steps.find(step => step.startsWith('Build unsigned app\n'));
  assert.ok(build, 'Build unsigned app step exists');
  assert.match(build, /^        id: unsigned-build$/m);
  // Only the action varies. Preserve the exact unsigned arguments and hashing flag (#479).
  assert.ok(build.includes("          BUILD_ACTION: ${{ (github.event_name != 'workflow_dispatch' || inputs.app_tests) && 'build-for-testing' || 'build' }}\n"));
  const run = build.match(/^        run: \|\n((?:          .*\n)+)/m)?.[1].trimEnd().split('\n');
  assert.deepEqual(run, [
    `          ${BASELINE_BUILD} ${HASHING_SETTING}`,
    '          node scripts/name-checks/built-product.mjs .build/dd-ci/Build/Products/Debug/Mado.app --entitlements App/Resources/Mado.entitlements',
  ]);
  assert.doesNotMatch(build, /^        if:/m, 'the unsigned build runs on every event');
  assert.match(app, /^      unsigned_build: \$\{\{ steps\.unsigned-build\.outcome \}\}$/m);
  assert.ok(app.indexOf('Build unsigned app\n') < app.indexOf('Build App tests\n'));
  assert.ok(app.indexOf('Build App tests\n') < app.indexOf('Plan App groups\n'));
  assert.ok(app.indexOf('Plan App groups\n') < app.indexOf('Seal App products\n'));
  assert.match(app, /^    if: needs\.changes\.outputs\.native == 'true'$/m);
  for (const name of ['Build unsigned app', 'Build App tests', 'Plan App groups', 'Seal App products']) {
    assert.equal(steps.filter(step => step.startsWith(name + '\n')).length, 1);
    assert.doesNotMatch(stepIn('app-build', name), /^        continue-on-error:/m);
  }
  for (const job of ['app-group', 'app-tests']) {
    assert.equal(jobBlock(job).split(/^      - name: /m).filter(step => step.startsWith('Run App tests\n')).length, 1, job);
    assert.doesNotMatch(stepIn(job, 'Run App tests'), /^        continue-on-error:/m, job);
  }
  assert.match(jobBlock('app-tests'), /^      unsigned_build: \$\{\{ needs\.app-build\.outputs\.unsigned_build \}\}$/m);
  const skeleton = jobBlock('walking-skeleton');
  assert.match(skeleton, /^    if: always\(\)$/m);
  for (const need of ['ledger-check', 'package-tests', 'app-tests']) {
    assert.match(skeleton, new RegExp(`^    needs: \\[.*\\b${need}\\b.*\\]$`, 'm'), need);
  }
  assert.doesNotMatch(skeleton, /package-macui-tests/, '#1157: MacUI runs inside package-tests');
  assert.match(skeleton, /^          UNSIGNED_BUILD: \$\{\{ needs\.app-tests\.outputs\.unsigned_build \}\}$/m);
});

// The verdict step's shell script, as GitHub runs it.
const verdictScript = () => {
  const skeleton = jobBlock('walking-skeleton');
  const match = skeleton.match(/^        run: \|\n((?:^          .*\n|^\n)+)/m);
  assert.ok(match, 'the verdict step has a run block');
  return match[1].replace(/^ {10}/gm, '');
};
const allSucceeded = { CHANGES: 'success', NATIVE: 'true', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'success', MACUI: 'success',
  APP_JOB: 'success', UNSIGNED_BUILD: 'success', APP_TEST_STEP: 'success', APP_RETRIED: 'false', APP_FORMAL: 'true', APP_DIAGNOSTIC: 'false', EVENT_NAME: 'push' };
const runVerdict = (t, env, { trustedScript = false, baseFixture = false } = {}) => {
  const directory = mkdtempSync(join(tmpdir(), 'mado-walking-skeleton-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  if (trustedScript || baseFixture) {
    mkdirSync(join(directory, 'trusted/scripts/ci'), { recursive: true });
    copyFileSync(fileURLToPath(new URL(baseFixture ? './fixtures/walking-skeleton-b213bb18.mjs' : './walking-skeleton.mjs', import.meta.url)),
      join(directory, 'trusted/scripts/ci/walking-skeleton.mjs'));
  }
  return spawnSync('bash', ['-e', '-c', verdictScript()],
    { cwd: directory, env: { PATH: process.env.PATH, COVERAGE: env.NATIVE === 'false' ? 'skipped' : 'success', COVERAGE_ENFORCE: 'false', ...env }, encoding: 'utf8' });
};

test('Walking skeleton runs the verdict from a checkout of the trusted base, never from the pull request head', () => {
  const skeleton = jobBlock('walking-skeleton');
  assert.match(skeleton, /ref: \$\{\{ github\.event\.pull_request\.base\.sha \|\| github\.sha \}\}\n(?:          .*\n)*?          path: trusted\n/);
  const script = verdictScript();
  // F1 adds a head-workflow App minimum before invoking the trusted verdict.
  assert.match(script, /^if \[ -f trusted\/scripts\/ci\/walking-skeleton\.mjs \]; then\n  node trusted\/scripts\/ci\/walking-skeleton\.mjs\n/m);
  assert.doesNotMatch(script, /(^|[^/])scripts\/ci\/walking-skeleton\.mjs/m, 'no path outside trusted/');
});

test('with the trusted script, the step follows its verdict', t => {
  const pass = runVerdict(t, allSucceeded, { trustedScript: true });
  assert.equal(pass.status, 0, pass.stdout + pass.stderr);
  assert.match(pass.stdout, /walking-skeleton: PASS/);
  for (const key of ['APP_JOB', 'APP_TEST_STEP', 'UNSIGNED_BUILD']) {
    for (const value of ['failure', 'cancelled', 'skipped', '']) {
      const fail = runVerdict(t, { ...allSucceeded, [key]: value }, { trustedScript: true });
      assert.equal(fail.status, 1, `${key}=${value}`);
    }
  }
  const diagnostic = runVerdict(t, { ...allSucceeded, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false', APP_TEST_STEP: 'skipped' }, { trustedScript: true });
  assert.equal(diagnostic.status, 0, diagnostic.stdout + diagnostic.stderr);
  assert.match(diagnostic.stdout, /tests not run/);
  assert.match(diagnostic.stdout, /formal App evidence: false/);
  const docs = runVerdict(t, { CHANGES: 'success', NATIVE: 'false', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'skipped',
    MACUI: 'skipped', APP_JOB: 'skipped', UNSIGNED_BUILD: '', APP_TEST_STEP: '' }, { trustedScript: true });
  assert.equal(docs.status, 0, docs.stdout + docs.stderr);
});

test('a base without the script falls back to requiring every job and the build step to succeed, with no skip', t => {
  const pass = runVerdict(t, allSucceeded);
  assert.equal(pass.status, 0, pass.stdout + pass.stderr);
  assert.match(pass.stdout, /walking-skeleton: PASS \(strict fallback/);
  for (const key of ['CHANGES', 'LEDGER', 'PACKAGE', 'APP_JOB', 'UNSIGNED_BUILD', 'APP_TEST_STEP']) {
    for (const value of ['failure', 'cancelled', 'skipped', '']) {
      const result = runVerdict(t, { ...allSucceeded, [key]: value });
      assert.equal(result.status, 1, `${key}=${value}`);
      const reason = ['APP_JOB', 'APP_TEST_STEP'].includes(key) ? /walking-skeleton: FAIL \(App minimum/ : /walking-skeleton: FAIL \(strict fallback/;
      assert.match(result.stdout, reason, `${key}=${value}`);
    }
  }
  for (const native of ['false', '', 'TRUE']) {
    const result = runVerdict(t, { ...allSucceeded, NATIVE: native });
    assert.equal(result.status, 1, `NATIVE=${native}`);
  }
  const docsOnly = runVerdict(t, { CHANGES: 'success', NATIVE: 'false', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'skipped',
    MACUI: 'skipped', APP_JOB: 'skipped', UNSIGNED_BUILD: '' });
  assert.equal(docsOnly.status, 1, 'the fallback never accepts a docs-only skip');
});

test('the ledger and release checks run on macOS', () => {
  const ledger = jobBlock('ledger-check');
  assert.match(ledger, /^    runs-on: macos-26$/m);
  assert.match(ledger, /^        run: node scripts\/ledger\/build\.mjs --check$/m);
  assert.doesNotMatch(ledger, /^    if:/m);
});

test('native jobs run only on the classifier saying so; Walking skeleton always reports and reads the classifier', () => {
  const changes = jobBlock('changes');
  assert.match(changes, /^    runs-on: ubuntu-latest$/m);
  assert.doesNotMatch(changes, /^    if:/m, 'the classifier runs on every event');
  assert.match(changes, /^      native: \$\{\{ steps\.classify\.outputs\.native \}\}$/m);
  assert.match(changes, /ref: \$\{\{ github\.event\.pull_request\.base\.sha \|\| github\.sha \}\}\n          path: trusted/);
  assert.match(changes, /^            node trusted\/scripts\/ci\/native-inputs\.mjs$/m);
  assert.match(changes, /^            echo 'native=true' >> "\$GITHUB_OUTPUT"$/m, 'a base without the classifier runs native jobs');
  assert.match(changes, /^      pull-requests: read$/m);
  for (const id of ['package-tests', 'app-build']) {
    const job = jobBlock(id);
    assert.match(job, /^    needs: changes$/m, id);
    assert.match(job, /^    if: needs\.changes\.outputs\.native == 'true'$/m, id);
  }
  // The aggregator reports even when a group failed, and skips (like the single App job) for docs-only input.
  assert.match(jobBlock('app-tests'), /^    needs: \[changes, app-build, app-group\]$/m);
  assert.match(jobBlock('app-tests'), /^    if: \$\{\{ !cancelled\(\) && needs\.changes\.outputs\.native == 'true' \}\}$/m);
  const skeleton = jobBlock('walking-skeleton');
  assert.match(skeleton, /^    needs: \[changes, /m);
  assert.match(skeleton, /^          CHANGES: \$\{\{ needs\.changes\.result \}\}$/m);
  assert.match(skeleton, /^          NATIVE: \$\{\{ needs\.changes\.outputs\.native \}\}$/m);
  assert.doesNotMatch(workflow, /paths-ignore:|^\s+paths:/m, 'no workflow-level path filters: required checks must report');
});

test('build caches: restored except on cold runs; saved by main push or explicit cold coverage seed', () => {
  const restores = [...workflow.matchAll(/^      - name: (Restore [^\n]+)\n([\s\S]*?)(?=^      - name: |^  [a-z]|(?![\s\S]))/gm)];
  const saves = [...workflow.matchAll(/^      - name: (Save [^\n]+)\n([\s\S]*?)(?=^      - name: |^  [a-z]|(?![\s\S]))/gm)];
  assert.deepEqual(restores.map(match => match[1]),
    ['Restore SwiftPM build', 'Restore DerivedData', 'Restore Playwright browsers']);
  assert.deepEqual(saves.map(match => match[1]), ['Save SwiftPM build', 'Save DerivedData', 'Save Playwright browsers']);
  for (const [, name, body] of restores) {
    const condition = name === 'Restore Playwright browsers' ? "github.event_name != 'push'" : "github.event_name != 'push' && !inputs.cold";
    assert.ok(body.includes(`\n        if: ${condition}\n`) || body.startsWith(`        if: ${condition}\n`), name);
    assert.match(body, /uses: actions\/cache\/restore@[0-9a-f]{40} # v/);
    if (name === 'Restore Playwright browsers') {
      assert.match(body, /^          key: playwright-v1-\$\{\{ runner\.os \}\}-\$\{\{ runner\.arch \}\}-\$\{\{ steps\.playwright\.outputs\.version \}\}$/m);
      assert.doesNotMatch(body, /restore-keys:/, 'browsers restore only for the exact Playwright version');
      continue;
    }
    assert.match(body, /^          key: \$\{\{ steps\.(spm|dd)-key\.outputs\.key \}\}$/m);
    assert.match(body, /^          restore-keys: \$\{\{ steps\.(spm|dd)-key\.outputs\.prefix \}\}$/m);
  }
  for (const [, , body] of saves) {
    assert.match(body, /^        if: success\(\) && (?:\(\(github\.event_name == 'push' && github\.ref == 'refs\/heads\/main'\) \|\| \(github\.event_name == 'workflow_dispatch' && inputs\.cold && inputs\.coverage_cache_seed && inputs\.swift_filter == ''\)\)|github\.event_name == 'push' && github\.ref == 'refs\/heads\/main')$/m);
    assert.match(body, /uses: actions\/cache\/save@[0-9a-f]{40} # v/);
  }
  assert.ok(jobBlock('package-tests').includes('Save SwiftPM build'), 'the one Package tests job saves the shared .build (#1157)');
  assert.doesNotMatch(workflow, /^  package-macui-tests:$/m);
  assert.equal([...workflow.matchAll(/run: node scripts\/ci\/cache-key\.mjs (spm-coverage|dd) "\$MANIFEST" "\$INPUTS"$/gm)].length, 2);
  assert.doesNotMatch(workflow, /actions\/cache@/, 'no combined restore-and-save cache action in ci.yml');
});

test('every cached build uses incremental file hashing, with identical flags in the build and both --skip-build groups', () => {
  // #1157: one `swift build --build-tests`, then two `swift test --skip-build`; identical flags, so nothing recompiles.
  const swift = [...workflow.matchAll(/^ {10}swift (?:build|test) .*$/gm)].map(match => match[0]);
  assert.equal(swift.length, 3);
  assert.deepEqual(swift.map(line => line.trim().split(' ').slice(0, 3).join(' ')),
    ['swift build --build-tests', 'swift test --skip-build', 'swift test --skip-build']);
  const flags = ' --enable-code-coverage -Xswiftc -Xllvm -Xswiftc -instrprof-atomic-counter-update-all -Xswiftc -enable-incremental-file-hashing';
  for (const line of swift) assert.ok(line.includes(flags), line);
  const xcode = [...workflow.matchAll(/(?:run: |^ {10})xcodebuild .*$/gm)].map(match => 'run: ' + match[0].trim().replace(/^run: /, ''));
  assert.deepEqual(xcode, [`run: ${BASELINE_BUILD} ${HASHING_SETTING}`]);
  assert.equal(jobBlock('app-build').match(/\bxcodebuild\b/g)?.length, 1);
});

test('the classification ledger and verdict jobs read the repo only and keep no token in their checkouts', () => {
  for (const id of ['changes', 'ledger-check', 'walking-skeleton']) {
    const job = jobBlock(id);
    assert.match(job, new RegExp(`^    runs-on: ${id === 'ledger-check' ? 'macos-26' : 'ubuntu-latest'}$`, 'm'), id);
    assert.match(job, /^    permissions:\n      contents: read\n/m, id);
    assert.doesNotMatch(job, /^      [a-z-]+: write$/m, id);
    const checkouts = job.split(/^      - name: /m).filter(step => step.includes('uses: actions/checkout@'));
    assert.ok(checkouts.length > 0, id);
    for (const step of checkouts) assert.match(step, /^          persist-credentials: false$/m, id);
  }
});

// #606: execute the actual routing shell with harmless node stand-ins.
test('dispatch repeat routing leaves push, PR, default dispatch and build-only behavior intact', t => {
  const app = jobBlock('app-group');
  assert.match(workflow, /app_filter:\n(?:.*\n)*?        type: string\n/);
  assert.match(workflow, /app_repeat:\n(?:.*\n)*?        type: number\n        default: 1/);
  assert.match(app, /timeout-minutes: \$\{\{ github.event_name == 'workflow_dispatch' && inputs.app_repeat > 1 && 120 \|\| 45 \}\}/);
  const step = app.split(/^      - name: /m).find(s => s.startsWith('Run App tests\n'));
  assert.match(step, /REPEAT_ENABLED: \$\{\{ github.event_name == 'workflow_dispatch' && inputs.app_repeat > 1 \}\}/);
  assert.match(step, /APP_FILTER: \$\{\{ inputs.app_filter \}\}/);
  assert.match(step, /APP_REPEAT: \$\{\{ inputs.app_repeat \}\}/);
  const script = step.match(/^        run: \|\n((?:          .*\n)+)/m)?.[1].replace(/^ {10}/gm, '');
  assert.ok(script);
  const directory = mkdtempSync(join(tmpdir(), 'app-repeat-route-'));
  t.after(() => rmSync(directory, {recursive:true,force:true}));
  for (const [event, repeat, expected] of [['push',3,'scripts/tdd/app-lane.mjs'],['pull_request',3,'scripts/tdd/app-lane.mjs'],
    ['workflow_dispatch',1,'scripts/tdd/app-lane.mjs'],['workflow_dispatch',3,'scripts/ci/app-repeat.mjs']]) {
    const run = spawnSync('bash', ['-e', '-c', `scripts/heavy-lock.sh() { "$@"; }; node() { echo "$@"; };\n${script}`], {
      cwd: directory, env: {...process.env, REPEAT_ENABLED: String(event === 'workflow_dispatch' && repeat > 1), APP_JOB_STARTED_MS:'0',
        APP_GROUP_MODE: 'single'}, encoding:'utf8'});
    assert.equal(run.status, 0, run.stderr);
    assert.equal(run.stdout.trim(), expected);
  }
  const upload = app.split(/^      - name: /m).find(s => s.startsWith('Upload App repeat logs\n'));
  assert.match(upload, /if: always\(\) && github.event_name == 'workflow_dispatch' && inputs.app_tests && inputs.app_repeat > 1/);
  assert.match(upload, /name: app-repeat\n/);
  assert.match(upload, /path: .build\/app-repeat/);
  const originalUpload = app.split(/^      - name: /m).find(s => s.startsWith('Upload first App attempt\n'));
  assert.match(originalUpload, /^        if: always\(\)$/m);
  // Single-group runs keep today's artifact name; each formal group gets its own so the uploads cannot collide.
  assert.match(originalUpload, /name: app-lane-attempt1\$\{\{ needs\.app-build\.outputs\.mode == 'two-group' && format\('-group-\{0\}', matrix\.group\) \|\| '' \}\}\n/);
});

test('dispatch validates all repeat inputs before building, and repeat upload is nonfatal', () => {
  const app = jobBlock('app-build');
  const validate = app.split(/^      - name: /m).find(s => s.startsWith('Validate App repeat input\n'));
  assert.ok(validate);
  assert.match(validate, /^        if: github.event_name == 'workflow_dispatch'$/m);
  assert.match(validate, /APP_REPEAT: \$\{\{ inputs.app_repeat \}\}/);
  assert.match(validate, /run: node scripts\/ci\/app-repeat.mjs --validate/);
  assert.ok(app.indexOf('Validate App repeat input') < app.indexOf('Build unsigned app'));
  const upload = stepIn('app-group', 'Upload App repeat logs');
  assert.match(upload, /^        continue-on-error: true$/m);
});


const stepIn = (job, name) => {
  const step = jobBlock(job).split(/^      - name: /m).find(s => s.startsWith(`${name}\n`));
  assert.ok(step, `${job} has step ${name}`);
  return step;
};
const shellBlock = step => {
  const script = step.match(/^        run: \|\n((?:          .*\n)+)/m)?.[1].replace(/^ {10}/gm, '');
  assert.ok(script, 'step has a shell run block');
  return script;
};

test('Build App tests requires both test executables before the runner can start', t => {
  const script = shellBlock(stepIn('app-build', 'Build App tests'));
  for (const retained of [false, true]) for (const hosted of [false, true]) {
    const cwd = mkdtempSync(join(tmpdir(), 'mado-test-products-'));
    t.after(() => rmSync(cwd, { recursive: true, force: true }));
    for (const [name, present] of [['MadoAppTests', retained], ['MadoHostedFocusTests', hosted]]) {
      const plugins = name === 'MadoAppTests' ? '' : 'Mado.app/Contents/PlugIns';
      const dir = join(cwd, '.build/dd-ci/Build/Products/Debug', plugins, name + '.xctest/Contents/MacOS');
      mkdirSync(dir, { recursive: true });
      if (present) writeFileSync(join(dir, name), '#!/bin/sh\n', { mode: 0o755 });
    }
    const run = spawnSync('/bin/bash', ['-e', '-c', script + 'echo ready'], { cwd, encoding: 'utf8', env: { PATH: cwd } });
    assert.equal(run.status === 0, retained && hosted, run.stderr);
    assert.equal(run.stdout, retained && hosted ? 'ready\n' : '');
  }
});

test('App evidence step outputs reach Walking skeleton and report runs on every outcome', () => {
  const app = jobBlock('app-tests');
  assert.match(stepIn('app-tests', 'Run App tests'), /^        id: app-run$/m);
  assert.match(app, /app_test_step: \$\{\{ steps\.app-run\.outcome \}\}/);
  assert.match(app, /app_retried: \$\{\{ steps\.app-report\.outputs\.retried \}\}/);
  const report = stepIn('app-tests', 'Report App test evidence');
  assert.match(report, /^        if: always\(\)$/m);
  assert.match(report, /^        id: app-report$/m);
  assert.match(report, /APP_TEST_STEP: \$\{\{ steps\.app-run\.outcome \}\}/);
  assert.match(report, /EVENT_NAME: \$\{\{ github\.event_name \}\}/);
  assert.match(report, /APP_TESTS: \$\{\{ inputs\.app_tests \}\}/);
  for (const [field, expression] of [
    ['APP_TEST_STEP', 'needs.app-tests.outputs.app_test_step'],
    ['APP_RETRIED', 'needs.app-tests.outputs.app_retried'],
    ['EVENT_NAME', 'github.event_name'], ['APP_TESTS', 'inputs.app_tests'],
  ]) assert.ok(jobBlock('walking-skeleton').includes(field + ': $' + '{{ ' + expression + ' }}'), field);
  const upload = stepIn('app-group', 'Upload first App attempt');
  assert.match(upload, /^        if: always\(\)$/m);
  assert.match(upload, /^        continue-on-error: true$/m);
});

test('actual App run and report shells preserve exit status, logs, quarantine and retry evidence', t => {
  const runScript = shellBlock(stepIn('app-group', 'Run App tests'));
  const reportScript = shellBlock(stepIn('app-tests', 'Report App test evidence')).replace('scripts/ci/app-evidence.mjs', JSON.stringify(fileURLToPath(new URL('./app-evidence.mjs',import.meta.url))));
  const directory = mkdtempSync(join(tmpdir(), 'app-evidence-shell-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const quarantine = 'app-lane quarantine skip=MadoAppTests.fixture() issue=#597\napp-lane quarantine owner=fixture expires=2026-11-22 id=MadoAppTests.fixture()\n';
  const retry = 'app-lane: known flaky fixture (#425); retrying once\n';
  for (const [status, retried] of [[0, false], [0, true], [1, false], [70, false], [1, true]]) {
    const output = quarantine + (retried ? retry : '') + 'Tests run: 1, Failures: ' + (status ? '1' : '0') + ', Errors: 0, Skipped: 0\n';
    const env = { PATH: process.env.PATH, HOME: process.env.HOME, REPEAT_ENABLED: 'false', APP_JOB_STARTED_MS: '0', APP_GROUP_MODE: 'single',
      FIXTURE_OUTPUT: output, FIXTURE_STATUS: String(status), FIXTURE_ATTEMPTS: retried?'2':'1', APP_RESULT_PATH:join(directory,'.build/app-result.json'), MADO_APP_RESULT_PATH:join(directory,'.build/app-result.json'), APP_RESULT_ID:'workflow-fixture', MADO_APP_RESULT_ID:'workflow-fixture',
      GITHUB_OUTPUT: join(directory, 'outputs'), GITHUB_STEP_SUMMARY: join(directory, 'summary'),
      EVENT_NAME: 'push', APP_TESTS: '', APP_TEST_STEP: status ? 'failure' : 'success' };
    writeFileSync(env.GITHUB_OUTPUT, ''); writeFileSync(env.GITHUB_STEP_SUMMARY, '');
    // A real Node process stands in for the native runner; all shell/filesystem transport is real.
    const standIn = `scripts/heavy-lock.sh() { "$@"; }; node() { command node -e 'require("node:fs").writeFileSync(process.env.MADO_APP_RESULT_PATH,JSON.stringify({version:1,runId:process.env.MADO_APP_RESULT_ID,complete:true,attempts:Number(process.env.FIXTURE_ATTEMPTS),status:Number(process.env.FIXTURE_STATUS),filter:null,retryEnabled:true,defaultQuarantine:true})); process.stdout.write(process.env.FIXTURE_OUTPUT); process.exit(Number(process.env.FIXTURE_STATUS))'; };\n`;
    const run = spawnSync('bash', ['-e', '-c', standIn + runScript], { cwd: directory, env, encoding: 'utf8' });
    assert.equal(run.status, status, run.stdout + run.stderr);
    assert.equal(run.stdout, output);
    assert.equal(readFileSync(join(directory, '.build/app-tests.log'), 'utf8'), output);
    const report = spawnSync('bash', ['-e', '-c', reportScript], { cwd: directory, env, encoding: 'utf8' });
    assert.equal(report.status, 0, report.stdout + report.stderr);
    assert.match(readFileSync(env.GITHUB_OUTPUT, 'utf8'), new RegExp(`^retried=${retried}$`, 'm'));
    const summary = readFileSync(env.GITHUB_STEP_SUMMARY, 'utf8');
    assert.match(summary, status ? /App tests: failed/ : retried ? /passed after the one automatic retry/ : /passed directly/);
    assert.match(summary, new RegExp(`formal App evidence: ${!status}`));
    assert.ok(summary.includes(quarantine.trim()), 'quarantine reports are retained');
    if (retried) assert.ok(summary.includes(retry.trim()), 'retry hit is retained even on failure');
  }
});

test('App report marks build-only dispatch and absent or cancelled test steps as no formal evidence', t => {
  const script = shellBlock(stepIn('app-tests', 'Report App test evidence')).replace('scripts/ci/app-evidence.mjs', JSON.stringify(fileURLToPath(new URL('./app-evidence.mjs',import.meta.url))));
  const directory = mkdtempSync(join(tmpdir(), 'app-evidence-skipped-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  for (const step of ['skipped', 'cancelled', '', 'failure']) {
    const env = { PATH: process.env.PATH, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false', APP_TEST_STEP: step,
      GITHUB_OUTPUT: join(directory, 'outputs'), GITHUB_STEP_SUMMARY: join(directory, 'summary') };
    writeFileSync(env.GITHUB_OUTPUT, ''); writeFileSync(env.GITHUB_STEP_SUMMARY, '');
    const report = spawnSync('bash', ['-e', '-c', script], { cwd: directory, env, encoding: 'utf8' });
    assert.equal(report.status, 0, report.stderr);
    const summary = readFileSync(env.GITHUB_STEP_SUMMARY, 'utf8');
    assert.match(summary, /formal App evidence: false/);
    assert.doesNotMatch(summary, /passed directly|passed after/);
    if (step === 'skipped') assert.match(summary, /tests not run/);
  }
});


// Exact historical collaborator: git show b213bb18:scripts/ci/walking-skeleton.mjs.
// It deliberately accepts App assertion failures, so rollout tests cannot pass by
// accidentally supplying the candidate's already-strict verdict as trusted base.
test('old b213bb18 trusted verdict retains its permissive App failure behavior', () => {
  assert.equal(oldBaseVerdict({ ...allSucceeded, APP_JOB: 'failure' }).ok, true);
  assert.equal(oldBaseVerdict({ ...allSucceeded, APP_TEST_STEP: 'skipped' }).ok, true);
});

test('head workflow App minimum rejects every unsuccessful App job or run step with old b213bb18 base', t => {
  for (const event of ['pull_request', 'push']) {
    const baseline = { ...allSucceeded, EVENT_NAME: event };
    const pass = runVerdict(t, baseline, { baseFixture: true });
    assert.equal(pass.status, 0, `${event}: ${pass.stdout}${pass.stderr}`);
    for (const key of ['APP_JOB', 'APP_TEST_STEP']) {
      for (const value of ['failure', 'cancelled', 'skipped', '', undefined, 'neutral']) {
        const run = runVerdict(t, { ...baseline, [key]: value }, { baseFixture: true });
        assert.equal(run.status, 1, `${event} ${key}=${value}: ${run.stdout}${run.stderr}`);
        assert.match(run.stdout, /walking-skeleton: FAIL \(App minimum/);
      }
    }
    // A PR or push cannot use the build-only diagnostic exemption.
    const bypass = runVerdict(t, { ...baseline, APP_TESTS: 'false', APP_TEST_STEP: 'skipped' }, { baseFixture: true });
    assert.equal(bypass.status, 1, `${event}: diagnostic bypass`);
  }
});

test('independent App minimum preserves trusted-base decisions for other requirements and approved skips', t => {
  for (const key of ['CHANGES', 'LEDGER', 'PACKAGE', 'MACUI', 'UNSIGNED_BUILD']) {
    const run = runVerdict(t, { ...allSucceeded, [key]: 'failure' }, { baseFixture: true });
    assert.equal(run.status, 1, `${key}: ${run.stdout}${run.stderr}`);
    assert.match(run.stdout, /walking-skeleton: FAIL/);
    assert.doesNotMatch(run.stdout, /App minimum/);
  }
  const docs = { CHANGES: 'success', NATIVE: 'false', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'skipped', MACUI: 'skipped',
    APP_JOB: 'skipped', UNSIGNED_BUILD: '', APP_TEST_STEP: '', EVENT_NAME: 'pull_request' };
  const skipped = runVerdict(t, docs, { baseFixture: true });
  assert.equal(skipped.status, 0, skipped.stdout + skipped.stderr);
  assert.match(skipped.stdout, /no native input changed; native jobs skipped/);
  const untrustedSkip = runVerdict(t, { ...docs, LEDGER: 'failure' }, { baseFixture: true });
  assert.equal(untrustedSkip.status, 1);
  const diagnostic = runVerdict(t, { ...allSucceeded, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false',
    APP_TEST_STEP: 'skipped' }, { trustedScript: true });
  assert.equal(diagnostic.status, 0, diagnostic.stdout + diagnostic.stderr);
  assert.match(diagnostic.stdout, /tests not run/);
  assert.match(diagnostic.stdout, /formal App evidence: false/);
});

test('strict fallback facts and pass or fail messages describe the App test step', t => {
  // Dispatch reaches the fallback directly instead of the native PR/main minimum.
  const baseline = { ...allSucceeded, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'true' };
  const pass = runVerdict(t, baseline);
  assert.equal(pass.status, 0, pass.stdout + pass.stderr);
  assert.match(pass.stdout, /app-test-step=success/);
  assert.match(pass.stdout, /walking-skeleton: PASS \(strict fallback: .*App test step succeeded/);
  for (const step of ['failure', 'skipped', '', undefined]) {
    const run = runVerdict(t, { ...baseline, APP_TEST_STEP: step });
    assert.equal(run.status, 1);
    assert.match(run.stdout, new RegExp(`app-test-step=${step || '\\(none\\)'}`));
    assert.match(run.stdout, /walking-skeleton: FAIL \(strict fallback: .*App test step did not succeed/);
  }
});

test('workflow transports structured evidence paths policy and report verdict outputs', () => {
  const run=stepIn('app-group', 'Run App tests'), report=stepIn('app-tests', 'Report App test evidence'), skeleton=jobBlock('walking-skeleton');
  assert.match(run,/MADO_APP_RESULT_PATH: \.build\/app-result\.json/);
  assert.match(report,/run: \|\n +node scripts\/ci\/app-evidence\.mjs/);
  assert.doesNotMatch(report,/grep -q/);
  assert.match(report,/APP_FILTER:/);assert.match(report,/APP_REPEAT:/);assert.match(report,/APP_RESULT_ID:/);
  assert.match(skeleton,/APP_FORMAL: \$\{\{ needs\.app-tests\.outputs\.app_formal \}\}/);
  assert.match(skeleton,/APP_DIAGNOSTIC: \$\{\{ needs\.app-tests\.outputs\.app_diagnostic \}\}/);
});

test('CI Host ownership step retains inherited supervision and top-level admission', () => {
  const host=jobBlock('app-host-comparison');
  const integration=host.split(/^      - name: /m).find(step=>step.startsWith('Host ownership integration\n'));
  assert.ok(integration);
  assert.doesNotMatch(integration,/\benv -u\b|unset MADO_HEAVY/);
  assert.match(integration,/MADO_HEAVY_CI_TOP_LEVEL: '1'/);
  assert.match(integration,/MADO_HEAVY_CI_BOUNDARY_REQUIRED: '1'/);
  assert.match(integration,/run: scripts\/heavy-lock\.sh node scripts\/tdd\/node-lane\.mjs scripts\/ci\/integration\/\*\.test\.mjs/);
  const app=stepIn('app-group', 'Run App tests');
  assert.match(app,/MADO_HOST_OWNERSHIP_REQUIRED: '1'/);
  assert.match(app,/MADO_HOST_EXECUTABLE: \.build\/dd-ci\/Build\/Products\/Debug\/Mado\.app\/Contents\/MacOS\/Mado/);
});

// #1140: one App build, two App groups, one App tests union.
const ROOT = fileURLToPath(new URL('../..', import.meta.url));
const FIXTURE_SHA = 'f3f411bfffe3a48070d887de963766572571eae8';
const INVENTORY = fileURLToPath(new URL('./fixtures/app-groups/inventory-f3f411bf.json', import.meta.url));
const runBlock = step => {
  const folded = step.match(/^        run: >-\n((?:          .*\n)+)/m);
  if (folded) return folded[1].trim().split('\n').map(line => line.trim()).join(' ') + '\n';
  return shellBlock(step);
};
// A checkout-shaped working directory whose scripts/ are this checkout's own, so the YAML runs unmodified.
const workdir = (t, prefix) => {
  const cwd = mkdtempSync(join(tmpdir(), prefix));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  symlinkSync(join(ROOT, 'scripts'), join(cwd, 'scripts'));
  symlinkSync(join(ROOT, 'AppTests'), join(cwd, 'AppTests'));
  return cwd;
};
const bash = (cwd, script, env = {}) => spawnSync('/bin/bash', ['-e', '-c', script], { cwd, encoding: 'utf8',
  env: { PATH: process.env.PATH, HOME: process.env.HOME, ...env } });
// A file a step must have written: a missing one is a failed expectation, not an unreadable test environment.
const written = (file, what) => {
  assert.ok(existsSync(file), `${what} was not written`);
  return readFileSync(file, 'utf8');
};
const planIn = (cwd, mode = 'two-group') => {
  const plan = spawnSync(process.execPath, ['scripts/ci/app-groups.mjs', 'plan', '--out', '.build/app-plan/plan.json',
    '--sha', FIXTURE_SHA, '--mode', mode, '--inventory', INVENTORY], { cwd, encoding: 'utf8' });
  assert.equal(plan.status, 0, plan.stderr);
  return JSON.parse(written(join(cwd, '.build/app-plan/plan.json'), 'the App groups plan'));
};
const outputs = file => Object.fromEntries(readFileSync(file, 'utf8').trim().split('\n').filter(Boolean)
  .map(line => [line.slice(0, line.indexOf('=')), line.slice(line.indexOf('=') + 1)]));
function evaluateExpression(expression, context) {
  assert.match(expression, /^(?:github\.event_name|inputs\.app_(?:tests|filter|repeat)|'[a-z_-]*'|\d+|[ ()]|!=|==|>|&&|\|\|)+$/);
  return runInNewContext(expression, context);
}

test('#1140 AC-1: exactly one build-for-testing per run, in App build; the groups and the union never build', () => {
  assert.equal(workflow.match(/\bxcodebuild\b/g)?.length, 1);
  assert.equal(workflow.match(/'build-for-testing'/g)?.length, 1);
  assert.match(stepIn('app-build', 'Build unsigned app'), /'build-for-testing'/);
  for (const job of ['app-group', 'app-tests']) {
    assert.doesNotMatch(jobBlock(job), /\bxcodebuild\b|swift build|Restore DerivedData|Save DerivedData/, job);
  }
  assert.match(jobBlock('app-group'), /^    needs: app-build$/m);
  assert.match(jobBlock('app-group'), /^    if: needs\.app-build\.outputs\.groups != ''$/m);
  assert.match(jobBlock('app-group'), /^      fail-fast: false$/m);
  assert.match(jobBlock('app-group'), /^        group: \$\{\{ fromJSON\(needs\.app-build\.outputs\.groups \|\| '\[1\]'\) \}\}$/m);
  assert.match(jobBlock('app-group'), /^    runs-on: macos-26$/m);
  const build = jobBlock('app-build');
  for (const output of ['groups: ${{ steps.plan.outputs.groups }}', 'mode: ${{ steps.plan.outputs.mode }}',
    'plan_sha256: ${{ steps.plan.outputs.plan_sha256 }}', 'products_sha256: ${{ steps.seal.outputs.products_sha256 }}',
    'manifest_sha256: ${{ steps.seal.outputs.manifest_sha256 }}']) assert.ok(build.includes(`      ${output}\n`), output);
  const names = jobBlock('app-group').split(/^      - name: /m).slice(1).map(step => step.split('\n')[0]);
  assert.ok(names.indexOf('Unpack App products') < names.indexOf('Run App tests'), names.join(' | '));
  assert.doesNotMatch(stepIn('app-group', 'Unpack App products'), /continue-on-error|^        if:/m, 'the restore is never optional');
});

test('#1140 AC-1: the real seal, tar and restore steps move the products intact and refuse any changed transfer', t => {
  const build = workdir(t, 'mado-app-build-');
  const products = join(build, '.build/dd-ci/Build/Products');
  mkdirSync(join(products, 'Debug/Mado.app/Contents/MacOS'), { recursive: true });
  mkdirSync(join(products, 'Debug/MadoAppTests.xctest/Contents/MacOS'), { recursive: true });
  mkdirSync(join(products, 'Debug/Mado.app/Contents/PlugIns/MadoHostedFocusTests.xctest/Contents/MacOS'), { recursive: true });
  writeFileSync(join(products, 'Debug/Mado.app/Contents/MacOS/Mado'), 'app', { mode: 0o755 });
  writeFileSync(join(products, 'Debug/MadoAppTests.xctest/Contents/MacOS/MadoAppTests'), 'tests', { mode: 0o755 });
  writeFileSync(join(products, 'Debug/Mado.app/Contents/PlugIns/MadoHostedFocusTests.xctest/Contents/MacOS/MadoHostedFocusTests'), 'hosted', { mode: 0o755 });
  symlinkSync('Mado.app/Contents/MacOS/Mado', join(products, 'Debug/mado-link'));
  writeFileSync(join(products, 'Mado_macosx26.5-arm64.xctestrun'), '<plist/>');
  planIn(build);
  writeFileSync(join(build, 'build-outputs'), '');
  const sealed = bash(build, shellBlock(stepIn('app-build', 'Seal App products')), { GITHUB_OUTPUT: join(build, 'build-outputs') });
  assert.equal(sealed.status, 0, sealed.stdout + sealed.stderr);
  const built = outputs(join(build, 'build-outputs'));
  assert.match(built.products_sha256, /^[0-9a-f]{64}$/);
  assert.match(built.manifest_sha256, /^[0-9a-f]{64}$/);
  const planDigest = spawnSync('shasum', ['-a', '256', join(build, '.build/app-plan/plan.json')], { encoding: 'utf8' }).stdout.split(' ')[0];
  const restoreScript = shellBlock(stepIn('app-group', 'Unpack App products'));
  // The product identity checker needs a real app; it is covered on its own (name-checks-ci). Everything else runs as is.
  const standIn = 'node() { case "$1" in scripts/name-checks/built-product.mjs) echo product-ok ;; *) command node "$@" ;; esac; }\n';
  const restore = (change = () => {}, env = {}) => {
    const group = workdir(t, 'mado-app-group-');
    mkdirSync(join(group, '.build/app-products'), { recursive: true });
    mkdirSync(join(group, '.build/app-plan'), { recursive: true });
    copyFileSync(join(build, '.build/app-products/app-products.tar'), join(group, '.build/app-products/app-products.tar'));
    for (const file of ['plan.json', 'products-manifest.json']) copyFileSync(join(build, '.build/app-plan', file), join(group, '.build/app-plan', file));
    change(group);
    return bash(group, standIn + restoreScript, { PRODUCTS_SHA256: built.products_sha256, MANIFEST_SHA256: built.manifest_sha256,
      PLAN_SHA256: planDigest, GITHUB_SHA: FIXTURE_SHA, APP_GROUP: '2', ...env });
  };
  const clean = restore();
  assert.equal(clean.status, 0, clean.stdout + clean.stderr);
  assert.match(clean.stdout, /restored products match the sealed manifest/);
  assert.match(clean.stdout, /plan ok for group 2/);
  // A changed archive, manifest or plan fails its digest; a consistent but altered archive fails the manifest.
  assert.notEqual(restore(group => writeFileSync(join(group, '.build/app-products/app-products.tar'), 'x', { flag: 'a' })).status, 0);
  assert.notEqual(restore(group => writeFileSync(join(group, '.build/app-plan/products-manifest.json'), ' ', { flag: 'a' })).status, 0);
  assert.notEqual(restore(group => writeFileSync(join(group, '.build/app-plan/plan.json'), ' ', { flag: 'a' })).status, 0);
  const lostBit = join(build, 'lost-bit');
  mkdirSync(lostBit);
  assert.equal(spawnSync('tar', ['-xpf', join(build, '.build/app-products/app-products.tar'), '-C', lostBit]).status, 0);
  chmodSync(join(lostBit, 'Build/Products/Debug/MadoAppTests.xctest/Contents/MacOS/MadoAppTests'), 0o644);
  assert.equal(spawnSync('tar', ['-cf', join(build, 'lost-bit.tar'), '-C', lostBit, 'Build/Products'],
    { env: { ...process.env, COPYFILE_DISABLE: '1' } }).status, 0);
  const lostDigest = spawnSync('shasum', ['-a', '256', join(build, 'lost-bit.tar')], { encoding: 'utf8' }).stdout.split(' ')[0];
  const altered = restore(group => copyFileSync(join(build, 'lost-bit.tar'), join(group, '.build/app-products/app-products.tar')),
    { PRODUCTS_SHA256: lostDigest });
  assert.notEqual(altered.status, 0);
  assert.match(altered.stderr, /MadoAppTests: mode 644, sealed 755/);
  // A plan for another commit or a group the plan does not have is refused.
  assert.notEqual(restore(() => {}, { GITHUB_SHA: '0'.repeat(40) }).status, 0);
  assert.notEqual(restore(() => {}, { APP_GROUP: '3' }).status, 0);
  // Without the .xctestrun the build does not seal.
  rmSync(join(products, 'Mado_macosx26.5-arm64.xctestrun'));
  assert.notEqual(bash(build, shellBlock(stepIn('app-build', 'Seal App products')), { GITHUB_OUTPUT: join(build, 'build-outputs') }).status, 0);
});

test('#1140 AC-2/AC-5: the plan step plans two groups for push, PR and a default dispatch, one for a filter or repeat', t => {
  const step = stepIn('app-build', 'Plan App groups');
  const expression = step.match(/^          APP_GROUP_MODE: \$\{\{ (.+) \}\}$/m)?.[1];
  assert.ok(expression);
  for (const [event, inputs, mode] of [['push', {}, 'two-group'], ['pull_request', {}, 'two-group'],
    ['workflow_dispatch', { app_tests: true, app_filter: '', app_repeat: 1 }, 'two-group'],
    ['workflow_dispatch', { app_tests: true, app_filter: '^MadoAppTests\\.x', app_repeat: 1 }, 'single'],
    ['workflow_dispatch', { app_tests: true, app_filter: '', app_repeat: 3 }, 'single']]) {
    assert.equal(evaluateExpression(expression, { github: { event_name: event }, inputs }), mode, `${event} ${JSON.stringify(inputs)}`);
  }
  for (const env of ["MADO_HEAVY_LOCK_HELD: '1'", "MADO_HEAVY_CI_TOP_LEVEL: '1'"]) assert.ok(step.includes(`          ${env}\n`), env);
  // The real step, with the built bundle's discovery replaced by the recorded f3f411bf inventory.
  const cwd = workdir(t, 'mado-app-plan-');
  const script = shellBlock(step).replace('--mode "$APP_GROUP_MODE"', `--mode "$APP_GROUP_MODE" --inventory ${JSON.stringify(INVENTORY)}`);
  assert.match(shellBlock(step), /^scripts\/heavy-lock\.sh node scripts\/ci\/app-groups\.mjs plan --out \.build\/app-plan\/plan\.json --sha "\$GITHUB_SHA" --mode "\$APP_GROUP_MODE"$/m);
  for (const mode of ['two-group', 'single']) {
    writeFileSync(join(cwd, 'outputs'), '');
    const run = bash(cwd, 'scripts/heavy-lock.sh() { "$@"; }\n' + script,
      { GITHUB_SHA: FIXTURE_SHA, APP_GROUP_MODE: mode, GITHUB_OUTPUT: join(cwd, 'outputs') });
    assert.equal(run.status, 0, run.stdout + run.stderr);
    const out = outputs(join(cwd, 'outputs'));
    assert.equal(out.groups, mode === 'two-group' ? '[1,2]' : '[1]');
    assert.equal(out.mode, mode);
    if (mode === 'two-group') assert.match(run.stdout, /group 1: 533 regular, 8 hosted\n.*group 2: 650 regular, 0 hosted/s);
  }
});

test('#1140 AC-5: each group runs its exact planned members; single-group and repeat dispatches run today\'s commands', t => {
  const step = stepIn('app-group', 'Run App tests');
  const cwd = workdir(t, 'mado-app-group-run-');
  const plan = planIn(cwd);
  const script = shellBlock(step);
  const standIn = 'scripts/heavy-lock.sh() { "$@"; }\nnode() { if [ "$1" = scripts/ci/app-groups.mjs ]; then command node "$@"; else printf "%s\\n" "$@"; fi; }\n';
  for (const [mode, repeat, group, expected] of [
    ['two-group', 'false', '1', ['scripts/tdd/app-lane.mjs', plan.groups[0]]],
    ['two-group', 'false', '2', ['scripts/tdd/app-lane.mjs', plan.groups[1]]],
    ['single', 'false', '1', ['scripts/tdd/app-lane.mjs']],
    ['single', 'true', '1', ['scripts/ci/app-repeat.mjs']]]) {
    const run = bash(cwd, standIn + script, { APP_GROUP_MODE: mode, REPEAT_ENABLED: repeat, APP_GROUP: group, APP_JOB_STARTED_MS: '0' });
    assert.equal(run.status, 0, run.stderr);
    const printed = run.stdout.trimEnd().split('\n');
    assert.equal(printed[0], expected[0], `${mode} ${repeat}`);
    if (expected[1]) {
      assert.equal(printed.length, 2);
      const selected = new RegExp(printed[1]);
      const chosen = [...plan.inventory, ...plan.hosted].filter(id => selected.test(id));
      assert.deepEqual(chosen.sort(), [...expected[1].regular, ...expected[1].hosted].sort(), `group ${group}`);
    } else assert.equal(printed.length, 1, `${mode}: the lane gets no filter`);
    assert.equal(written(join(cwd, '.build/app-tests.log'), 'the group log'), run.stdout);
  }
  assert.match(step, /^          MADO_APP_RESULT_ID: \$\{\{ env\.APP_GROUP_KEY \}\}$/m);
  assert.match(step, /^          MADO_HEAVY_STATUS_PATH: \.build\/app-heavy-cleanup-\$\{\{ env\.APP_GROUP_KEY \}\}\.json$/m);
  assert.match(jobBlock('app-group'), /^      APP_GROUP_KEY: \$\{\{ github\.run_id \}\}-\$\{\{ github\.run_attempt \}\}\$\{\{ needs\.app-build\.outputs\.mode == 'two-group' && format\('-group-\{0\}', matrix\.group\) \|\| '' \}\}$/m);
  assert.doesNotMatch(step, /MADO_APP_LANE_NO_RETRY/, 'the formal retry policy is unchanged');
});

test('#1140 AC-3: the group record and result artifact are what the union reads, under the name it expects', t => {
  const cwd = workdir(t, 'mado-app-record-');
  const record = runBlock(stepIn('app-group', 'Record App group result'));
  assert.match(stepIn('app-group', 'Record App group result'), /^        if: always\(\)$/m);
  for (const [restore, run, expected] of [['success', 'success', { restore: 'verified', runStep: 'success' }],
    ['failure', 'skipped', { restore: 'failure', runStep: 'skipped' }], ['success', 'cancelled', { restore: 'verified', runStep: 'cancelled' }],
    ['', '', { restore: 'missing', runStep: 'missing' }]]) {
    const done = bash(cwd, record, { APP_GROUP: '2', GITHUB_SHA: FIXTURE_SHA, APP_RUN_KEY: '77-1', PLAN_SHA256: 'a'.repeat(64),
      RESTORE_STEP: restore, RUN_STEP: run });
    assert.equal(done.status, 0, done.stderr);
    assert.deepEqual(JSON.parse(written(join(cwd, '.build/group.json'), 'group.json')), { version: 1, kind: 'mado-app-group-result',
      group: 2, sha: FIXTURE_SHA, runKey: '77-1', planSha256: 'a'.repeat(64), ...expected });
  }
  const upload = stepIn('app-group', 'Upload App group result');
  assert.match(upload, /^        if: always\(\)$/m);
  assert.doesNotMatch(upload, /continue-on-error/);
  assert.match(upload, /^          name: app-group-\$\{\{ matrix\.group \}\}-\$\{\{ github\.run_id \}\}-\$\{\{ github\.run_attempt \}\}$/m);
  const paths = upload.split('\n').filter(line => /^ {12}\S/.test(line)).map(line => line.trim());
  for (const path of ['.build/group.json', '.build/app-tests.log', '.build/app-result.json', '.build/app-heavy-cleanup-*.json',
    '.build/crash-evidence', '.build/hosted-*/process.json', '.build/hosted-*/result.xcresult', '.build/layout-evidence'])
    assert.ok(paths.includes(path), path);
  const download = stepIn('app-tests', 'Download App group results');
  assert.match(download, /^          pattern: app-group-\*-\$\{\{ github\.run_id \}\}-\$\{\{ github\.run_attempt \}\}$/m);
  assert.match(download, /^          path: \.build\/app-groups$/m);
  assert.doesNotMatch(download, /merge-multiple/, 'each group keeps its own directory');
});

test('#1140 AC-3: App tests keeps its name and outputs, needs the build, and fails closed when results are missing', t => {
  const app = jobBlock('app-tests');
  assert.match(app, /^    runs-on: ubuntu-latest$/m);
  assert.match(app, /^    permissions:\n      contents: read\n/m);
  for (const [output, expression] of [['unsigned_build', 'needs.app-build.outputs.unsigned_build'],
    ['app_test_step', 'steps.app-run.outcome'], ['app_retried', 'steps.app-report.outputs.retried'],
    ['app_formal', 'steps.app-report.outputs.formal'], ['app_diagnostic', 'steps.app-report.outputs.diagnostic']])
    assert.ok(app.includes(`      ${output}: \${{ ${expression} }}\n`), output);
  const names = app.split(/^      - name: /m).slice(1).map(step => step.split('\n')[0]);
  assert.deepEqual(names, ['Checkout', 'Set up Node', 'Require App build', 'Download App plan', 'Download App group results',
    'Run App tests', 'Report App test evidence', 'Upload App crash evidence']);
  const cwd = workdir(t, 'mado-app-union-');
  const require = shellBlock(stepIn('app-tests', 'Require App build'));
  assert.equal(bash(cwd, require, { APP_BUILD: 'success' }).status, 0);
  for (const result of ['failure', 'cancelled', 'skipped', '']) assert.notEqual(bash(cwd, require, { APP_BUILD: result }).status, 0, result);
  const run = stepIn('app-tests', 'Run App tests');
  assert.match(run, /^          GROUP_JOB: \$\{\{ needs\.app-group\.result \}\}$/m);
  assert.match(run, /^          PLAN_SHA256: \$\{\{ needs\.app-build\.outputs\.plan_sha256 \}\}$/m);
  planIn(cwd);
  const digest = spawnSync('shasum', ['-a', '256', join(cwd, '.build/app-plan/plan.json')], { encoding: 'utf8' }).stdout.split(' ')[0];
  mkdirSync(join(cwd, '.build/app-groups'), { recursive: true });
  const union = bash(cwd, runBlock(run), { PLAN_SHA256: digest, GROUP_JOB: 'success', APP_RUN_KEY: '77-1' });
  assert.equal(union.status, 1);
  assert.match(union.stdout, /group 1: result artifact app-group-1-77-1 missing/);
  assert.match(union.stdout, /group 2: result artifact app-group-2-77-1 missing/);
  assert.equal(JSON.parse(written(join(cwd, '.build/app-result.json'), 'the union app-result.json')).status, 70);
  const upload = stepIn('app-tests', 'Upload App crash evidence');
  assert.match(upload, /^          name: app-crash-evidence$/m);
  const paths = upload.split('\n').filter(line => /^ {12}\S/.test(line)).map(line => line.trim());
  assert.deepEqual(paths, ['.build/app-tests.log', '.build/app-result.json', '.build/app-union.json', '.build/app-groups']);
});

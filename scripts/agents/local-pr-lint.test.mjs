import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('./local-pr-lint.mjs', import.meta.url));
const realValidator = readFileSync(new URL('./ui-parity-pr-body-lint.mjs', import.meta.url), 'utf8');
const realClassifier = readFileSync(new URL('./pr-kind-lint.mjs', import.meta.url), 'utf8');
const lanes = ['package-tests', 'package-coverage', 'app-tests', 'unsigned-build', 'node-tooling', 'ledger', 'diff-check', 'design-check', 'audit', 'device-smoke'];
const gates = sha => '## Gates\n\n| Lane | Status | SHA | Source |\n| --- | --- | --- | --- |\n' +
  lanes.map(lane => `| ${lane} | PASS | ${sha} | local evidence |`).join('\n');

test('i1016 local mirror runs the trusted Journey-Sync rule on the topic App diff', t => {
  const f = fixture(t, realValidator);
  f.write('App/Logic/Helper.swift', 'let label = Text("Visible")\n');
  f.git('add', 'App/Logic/Helper.swift');
  f.git('commit', '-qm', 'add visible UI token');
  const result = f.run('--expect', f.git('rev-parse', 'HEAD'));
  status(result, 1, /Journey-Sync:.*App\/Logic\/Helper\.swift/);
  assert.match(result.stderr, /Journey-Sync: updated/);
  assert.match(result.stderr, /Journey-Sync: n\/a/);
});

test('i1038 local mirror applies the trusted PR-kind classifier to final diff and all commits', t => {
  const f = fixture(t, realValidator);
  f.write('docs/validation/P-device.md', 'Tested-source-SHA: ' + f.base + '\n');
  f.git('add', 'docs/validation/P-device.md');
  f.git('commit', '-qm', 'validation without trailer');
  writeFileSync(f.body, gates(f.git('rev-parse', 'HEAD')));
  status(f.run('--expect', f.git('rev-parse', 'HEAD')), 1, /mixed PR.*scripts\/tool.mjs|mixed PR.*docs\/validation/);
});

test('fix1 pre-rule trusted base emits migration notice and keeps Gates checks', t => {
  const f=fixture(t,realValidator,null);
  status(f.run('--expect',f.head),0,/pr-kind-lint: trusted base predates the classifier; kind check skipped for this migration PR/);
  writeFileSync(f.body,gates(f.base));
  status(f.run('--expect',f.head),1,/stale head/);
});
test('fix1 trusted module with missing export fails naming the file and export', t => {
  const f=fixture(t,realValidator,'export const wrong = true;\n');
  const result=f.run('--expect',f.head);
  assert.notEqual(result.status,0);
  assert.match(result.stderr,/pr-kind-lint\.mjs.*checkPRKind/);
});
test('fix1 old trusted validator also refuses a present malformed classifier module', t => {
  const f=fixture(t,'export function checkGates() {}\nconsole.log("BASE validator");\n','export const wrong = true;\n');
  status(f.run('--expect',f.head),2,/pr-kind-lint\.mjs.*checkPRKind/);
});
test('fix1 CI trusted-base preflight has the same migration and malformed-module decisions', t => {
  const root=mkdtempSync(join(tmpdir(),'pr-kind-ci-step-'));
  t.after(()=>rmSync(root,{recursive:true,force:true}));
  const trusted=join(root,'trusted','scripts','agents'), prHead=join(root,'pr-head');
  mkdirSync(trusted,{recursive:true});mkdirSync(prHead);
  writeFileSync(join(trusted,'ui-parity-pr-body-lint.mjs'),'export function checkGates() {}\n');
  const workflow=readFileSync(new URL('../../.github/workflows/pr-body-gates.yml',import.meta.url),'utf8');
  const step=workflow.split('      - name: Check PR body gates\n')[1];
  assert.ok(step,'missing CI step');
  const preflight=step.split('        run: |\n')[1].split('          printf ')[0]
    .split('\n').map(line=>line.replace(/^          /,'')).join('\n');
  const run=()=>spawnSync('bash',['-c',preflight],{cwd:prHead,encoding:'utf8'});
  let result=run();status(result,0,/pr-kind-lint: trusted base predates the classifier/);
  writeFileSync(join(trusted,'pr-kind-lint.mjs'),'export const wrong=true;\n');
  result=run();status(result,1,/pr-kind-lint\.mjs.*checkPRKind/);
  writeFileSync(join(trusted,'pr-kind-lint.mjs'),'export function checkPRKind() {}\n');
  result=run();status(result,0);
  assert.doesNotMatch(result.stdout,/kind check skipped/);
});

function fixture(t, validator = 'export function checkGates() {}\nconsole.log("BASE validator");\n', classifier = realClassifier) {
  const root = mkdtempSync(join(tmpdir(), 'picsee-local-lint-test-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const repo = join(root, 'repo'), extract = join(root, 'extract');
  mkdirSync(repo); mkdirSync(extract);
  const git = (...args) => execFileSync('git', args, { cwd: repo, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
  git('init', '-q', '-b', 'topic');
  git('config', 'user.email', 'test@example.invalid'); git('config', 'user.name', 'Test');
  git('config', 'core.hooksPath', '/dev/null');
  const write = (path, content) => {
    mkdirSync(join(repo, path, '..'), { recursive: true }); writeFileSync(join(repo, path), content);
  };
  write('scripts/agents/ui-parity-pr-body-lint.mjs', validator);
  if (classifier !== null) write('scripts/agents/pr-kind-lint.mjs', classifier);
  write('scripts/agents/helper.mjs', 'export const result = 1;\n');
  git('add', '.'); git('commit', '-qm', 'base');
  const base = git('rev-parse', 'HEAD');
  git('update-ref', 'refs/remotes/origin/main', base);
  write('scripts/tool.mjs', '// topic\n'); git('add', '.'); git('commit', '-qm', 'topic');
  const head = git('rev-parse', 'HEAD');
  const body = join(root, 'body.md'); writeFileSync(body, gates(head));
  const run = (...args) => spawnSync(process.execPath, [cli, '--body-file', body, ...args],
    { cwd: repo, env: { ...process.env, TMPDIR: extract }, encoding: 'utf8', timeout: 15000 });
  return { repo, git, write, base, head, body, run, extract };
}

function status(result, expected, pattern) {
  assert.equal(result.status, expected, result.stdout + result.stderr);
  if (pattern) assert.match(result.stdout + result.stderr, pattern);
}

test('explicit expectation refuses stale HEAD, accepts exact current commit, and cleans extraction', t => {
  const f = fixture(t);
  status(f.run('--expect', f.base), 2, /HEAD.*(expect|push)|expect.*HEAD/i);
  status(f.run('--expect', f.head), 0, /BASE validator/);
  assert.deepEqual(readdirSync(f.extract), []);
});

test('upstream fallback resolves the local tracking tip and refuses missing or stale tracking refs', t => {
  const f = fixture(t);
  status(f.run(), 2, /upstream|--expect/i);
  f.git('config', 'remote.origin.url', '.');
  f.git('config', 'remote.origin.fetch', '+refs/heads/*:refs/remotes/origin/*');
  f.git('config', 'branch.topic.remote', 'origin'); f.git('config', 'branch.topic.merge', 'refs/heads/topic');
  f.git('update-ref', 'refs/remotes/origin/topic', f.base);
  status(f.run(), 2, /HEAD.*(expect|push)|expect.*HEAD/i);
  f.git('update-ref', 'refs/remotes/origin/topic', f.head);
  status(f.run(), 0, /BASE validator/);
});

test('base validator and relative imports win over modified HEAD copies, for rejection and success', t => {
  const f = fixture(t, 'import { result } from "./helper.mjs";\nexport function checkGates() {}\nconsole.log("TRUSTED result=" + result);\nprocess.exitCode = result;\n');
  f.write('scripts/agents/ui-parity-pr-body-lint.mjs', 'console.log("UNTRUSTED");\n');
  f.write('scripts/agents/helper.mjs', 'export const result = 0;\n');
  f.git('add', '.'); f.git('commit', '-qm', 'weaken validator');
  const head = f.git('rev-parse', 'HEAD');
  const reject = f.run('--expect', head);
  status(reject, 1, /TRUSTED result=1/);
  assert.doesNotMatch(reject.stdout, /UNTRUSTED/);
  assert.deepEqual(readdirSync(f.extract), []);
  // A different explicitly selected trusted base has a passing helper.
  f.write('scripts/agents/ui-parity-pr-body-lint.mjs', 'import { result } from "./helper.mjs";\nexport function checkGates() {}\nconsole.log("OTHER BASE result=" + result);\nprocess.exitCode = result;\n');
  f.git('add', '.'); f.git('commit', '-qm', 'other base');
  const other = f.git('rev-parse', 'HEAD');
  f.git('branch', 'other-base', other);
  f.write('scripts/agents/helper.mjs', 'export const result = 1;\n');
  f.git('add', '.'); f.git('commit', '-qm', 'HEAD helper rejects');
  status(f.run('--base', 'other-base', '--expect', f.git('rev-parse', 'HEAD')), 0, /OTHER BASE result=0/);
  assert.deepEqual(readdirSync(f.extract), []);
});

test('real trusted validator checks stale gate evidence against worktree HEAD, then accepts corrected evidence', t => {
  const f = fixture(t, realValidator);
  writeFileSync(f.body, gates(f.base));
  status(f.run('--expect', f.head), 1, /stale head/);
  writeFileSync(f.body, gates(f.head));
  status(f.run('--expect', f.head), 0, /PR body: PASS/);
});

test('invalid invocation, unknown refs, missing body and pre-Gates base fail clearly', t => {
  const f = fixture(t, 'console.log("obsolete validator");\n');
  for (const args of [['--expect'], ['--expect', 'bogus'], ['--base', 'bogus', '--expect', f.head], ['--bad'], ['--base', '--expect', f.head]]) {
    status(f.run(...args), 2);
  }
  status(f.run('--expect', f.head), 2, /trusted.*checkGates/i);
  const noBody = spawnSync(process.execPath, [cli, '--expect', f.head], { cwd: f.repo, encoding: 'utf8' });
  status(noBody, 2, /usage|body-file/i);
  rmSync(f.body);
  status(f.run('--expect', f.head), 2, /body|ENOENT/i);
  assert.deepEqual(readdirSync(f.extract), []);
});


test('validator stdin is closed rather than inheriting pending Git ref records', t => {
  const f = fixture(t, 'import { readFileSync } from "node:fs";\nexport function checkGates() {}\nconst input = readFileSync(0, "utf8"); console.log("stdin bytes=" + input.length); process.exitCode = input.length ? 1 : 0;\n');
  const result = spawnSync(process.execPath, [cli, '--body-file', f.body, '--expect', f.head], {
    cwd: f.repo, encoding: 'utf8', input: 'refs/heads/other deadbeef refs/heads/other deadbeef\n',
  });
  status(result, 0, /stdin bytes=0/);
});

for (const signal of ['SIGINT', 'SIGTERM']) {
  test(`lint cleans snapshot and stops validator on ${signal}`, { timeout: 10000 }, async t => {
    const f = fixture(t, 'export function checkGates() {}\nconsole.log("READY " + process.pid); setInterval(() => {}, 1000);\n');
    const runner = spawn(process.execPath, [cli, '--body-file', f.body, '--expect', f.head], {
      cwd: f.repo, env: { ...process.env, TMPDIR: f.extract }, stdio: ['ignore', 'pipe', 'pipe'],
    });
    let child;
    t.after(() => { runner.kill('SIGKILL'); if (child) { try { process.kill(child, 'SIGKILL'); } catch {} } });
    const exited = new Promise(resolve => runner.once('exit', (code, sig) => resolve({ code, sig })));
    let output = '';
    await new Promise((resolve, reject) => {
      runner.stdout.on('data', chunk => {
        output += chunk;
        const match = output.match(/READY (\d+)/);
        if (match) { child = Number(match[1]); resolve(); }
      });
      runner.once('error', reject);
      runner.once('exit', () => { if (!child) reject(Error('runner exited before READY')); });
    });
    runner.kill(signal);
    const result = await exited;
    assert.notEqual(result.code, 0);
    assert.deepEqual(readdirSync(f.extract), [], 'terminated lint must remove its snapshot');
    assert.throws(() => process.kill(child, 0), { code: 'ESRCH' });
  });
}

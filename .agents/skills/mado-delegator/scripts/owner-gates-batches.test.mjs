import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const source = path.dirname(fileURLToPath(import.meta.url));
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-node-exp-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const wt = path.join(root, 'wt'), out = path.join(root, 'evidence'), bin = path.join(root, 'bin');
  fs.mkdirSync(wt); fs.mkdirSync(out); fs.mkdirSync(bin);
  for (const name of ['owner-gates.sh', 'worktree-preconditions.sh']) {
    const dest = path.join(wt, '.agents/skills/mado-delegator/scripts', name);
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    fs.copyFileSync(path.join(source, name), dest);
  }
  if (process.env.MADO_OWNER_MUTANT_SOURCE) fs.copyFileSync(process.env.MADO_OWNER_MUTANT_SOURCE,
    path.join(wt, '.agents/skills/mado-delegator/scripts/owner-gates.sh'));
  const runner = path.join(wt, 'scripts/perf/node-batches.mjs');
  fs.mkdirSync(path.dirname(runner), { recursive: true });
  fs.writeFileSync(runner, '// fixture runner is intercepted by the fake node executable\n');
  const tool = path.join(bin, 'node');
  fs.writeFileSync(tool, `#!/bin/sh
case "$1" in
  */owner-gates-tools.mjs)
    case "$2" in preflight) echo 'preflight: ok';; load-preflight) echo 'load: fixture';; *) exit 70;; esac ;;
  scripts/perf/node-batches.mjs)
    printf '%s\\n' "$@" > "$EXPERIMENT_ARGS"
    echo 'candidate-success attempt=fixture batches=1 reason=none' ;;
  *) exec '${process.execPath}' "$@" ;;
esac
`);
  fs.chmodSync(tool, 0o755);
  const git = (...args) => {
    const r = spawnSync('git', ['-C', wt, ...args], { encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr); return r.stdout.trim();
  };
  git('init', '-q', '-b', 'main'); git('config', 'user.name', 'Fixture'); git('config', 'user.email', 'fixture@example.test');
  git('add', '.'); git('commit', '-qm', 'fixture');
  const head = git('rev-parse', 'HEAD'); git('update-ref', 'refs/remotes/origin/main', head);
  const env = { ...process.env, MADO_GATES_OUT: out, OWNER_GATES_TOOL_PATH: bin, MADO_GATES_PREFLIGHT: 'off',
    EXPERIMENT_ARGS: path.join(root, 'args.txt') };
  const run = (mode, prefix = 'sample', more = []) => spawnSync('/bin/zsh', [path.join(wt, '.agents/skills/mado-delegator/scripts/owner-gates.sh'),
    '--node-experiment', mode, wt, head, prefix, ...more], { env, encoding: 'utf8', timeout: 10000 });
  return { wt, out, head, env, run };
}

test('explicit Node experiments use an exclusive supplementary directory and full input identity', t => {
  const f = fixture(t);
  const first = f.run('batches');
  assert.equal(first.status, 0, first.stderr);
  assert.match(first.stdout, /candidate-success/);
  const args = fs.readFileSync(f.env.EXPERIMENT_ARGS, 'utf8').trim().split('\n');
  assert.deepEqual(args.slice(0, 7), ['scripts/perf/node-batches.mjs', '--worktree', f.wt, '--head', f.head,
    '--base', f.head]);
  assert.equal(args[args.indexOf('--batch-size') + 1], '8');
  assert.equal(args[args.indexOf('--budget-ms') + 1], '2400000');
  assert.equal(fs.existsSync(path.join(f.out, 'sample-summary.txt')), false);
  assert.equal(fs.existsSync(path.join(f.out, 'sample-attempt', 'runner.log')), true);
  const before = fs.readFileSync(path.join(f.out, 'sample-attempt', 'runner.log'), 'utf8');
  assert.equal(f.run('serial').status, 2);
  assert.equal(fs.readFileSync(path.join(f.out, 'sample-attempt', 'runner.log'), 'utf8'), before);
});

test('invalid options and stale formal or symlink evidence refuse without running', t => {
  const f = fixture(t);
  for (const more of [['other-base'], ['origin/main', 'extra']]) {
    assert.equal(f.run('serial', `bad-${more.length}-${more[0]}`, more).status, 2);
  }
  assert.equal(f.run('unknown').status, 2);
  fs.writeFileSync(path.join(f.out, 'formal-summary.txt'), 'old\n');
  assert.equal(f.run('batches', 'formal').status, 2);
  assert.equal(fs.readFileSync(path.join(f.out, 'formal-summary.txt'), 'utf8'), 'old\n');
  fs.symlinkSync(path.join(f.out, 'formal-summary.txt'), path.join(f.out, 'alias-attempt'));
  assert.equal(f.run('serial', 'alias').status, 2);
  assert.equal(fs.existsSync(f.env.EXPERIMENT_ARGS), false);
});

test('WI-1b both entry directions refuse evidence created between first check and claim', t => {
  const f = fixture(t);
  const owner = path.join(f.wt, '.agents/skills/mado-delegator/scripts/owner-gates.sh');
  for (const [entry, injected] of [['experiment', 'summary'], ['formal', 'attempt']]) {
    const prefix = `race-${entry}`;
    const conflict = path.join(f.out, `${prefix}-${injected === 'summary' ? 'summary.txt' : 'attempt'}`);
    const script = `mkdir() {
      if [[ "$1" == "$MADO_GATES_OUT/.${prefix}-claim" ]]; then
        if [[ "$RACE_KIND" == summary ]]; then print -r -- old > "$RACE_CONFLICT";
        else command mkdir "$RACE_CONFLICT"; fi
      fi
      command mkdir "$@"
    }
    source "$OWNER_PATH" "$@"`;
    const args = entry === 'experiment' ? ['--node-experiment', 'serial', f.wt, f.head, prefix] : [f.wt, f.head, prefix];
    const result = spawnSync('/bin/zsh', ['-c', script, 'race', ...args], { encoding: 'utf8', timeout: 10000,
      env: { ...f.env, OWNER_PATH: owner, RACE_KIND: injected, RACE_CONFLICT: conflict } });
    assert.equal(result.status, 2, `${entry}: ${result.stdout}${result.stderr}`);
    assert.equal(fs.existsSync(path.join(f.out, `${prefix}-summary.txt`)), injected === 'summary');
    assert.equal(fs.existsSync(path.join(f.out, `${prefix}-attempt`)), injected === 'attempt');
    if (injected === 'summary') assert.equal(fs.readFileSync(conflict, 'utf8'), 'old\n');
  }
});
test('relative worktree and output resolve before entering the worktree; branch and empty rebase are checked', t => {
  const f = fixture(t);
  const script = path.join(f.wt, '.agents/skills/mado-delegator/scripts/owner-gates.sh');
  const env = { ...f.env, MADO_GATES_OUT: '../evidence' };
  const good = spawnSync('/bin/zsh', [script, '--node-experiment', 'serial', '--branch', 'main', '.', f.head, 'relative'],
    { cwd: f.wt, env, encoding: 'utf8', timeout: 10000 });
  assert.equal(good.status, 0, good.stdout + good.stderr);
  const args = fs.readFileSync(f.env.EXPERIMENT_ARGS, 'utf8').trim().split('\n');
  assert.equal(fs.realpathSync(args[args.indexOf('--evidence-root') + 1]),
    fs.realpathSync(path.join(f.out, 'relative-attempt')));
  const wrongBranch = spawnSync('/bin/zsh', [script, '--node-experiment', 'batches', '--branch', 'other', '.', f.head, 'wrong-branch'],
    { cwd: f.wt, env, encoding: 'utf8', timeout: 10000 });
  assert.equal(wrongBranch.status, 2);
  const emptyRebase = spawnSync('/bin/zsh', [script, '--node-experiment', 'batches', '--rebased-from', '', '.', f.head, 'empty-rebase'],
    { cwd: f.wt, env, encoding: 'utf8', timeout: 10000 });
  assert.equal(emptyRebase.status, 2);
});

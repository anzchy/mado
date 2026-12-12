import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// #930 item 1: one preconditions check before dispatch and before owner-gates. The worktree is on the expected branch
// at the expected head, with no rebase, merge, cherry-pick or revert in progress (retro 2026-11-27..29: after an
// aborted rebase the task worktree stayed on main).
const here = path.dirname(fileURLToPath(import.meta.url));
const checker = path.join(here, 'worktree-preconditions.sh');
const gates = path.join(here, 'owner-gates.sh');
const fresh = path.join(here, 'start-fresh-codex.sh');
const freshDir = path.join(here, 'fixtures/fresh-codex');
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', args, { cwd, env, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};

function repo(t) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-pre-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const home = path.join(root, 'opus-imple-9');
  fs.mkdirSync(home);
  git(home, 'init', '-q', '-b', 'main');
  fs.writeFileSync(path.join(home, 'tracked.txt'), 'base\n');
  git(home, 'add', 'tracked.txt');
  git(home, '-c', 'core.hooksPath=/dev/null', 'commit', '-qm', 'base');
  // The pane home leaves main free, so a task worktree can be switched onto it (the retro's failure).
  git(home, 'switch', '-q', '--detach');
  const wt = path.join(root, '930-demo');
  git(home, 'worktree', 'add', '-q', '-b', 'task/930-demo', wt, 'main');
  fs.writeFileSync(path.join(wt, 'tracked.txt'), 'task\n');
  git(wt, '-c', 'core.hooksPath=/dev/null', 'commit', '-qam', 'task work');
  const gitDir = git(wt, 'rev-parse', '--path-format=absolute', '--git-dir');
  return { root, home, wt, gitDir, head: git(wt, 'rev-parse', 'HEAD') };
}
const check = (...args) => spawnSync('bash', [checker, ...args], { env, encoding: 'utf8', timeout: 20000 });

test('#930 preconditions pass on the expected branch at the expected head and print one ok line', t => {
  const r0 = repo(t);
  const r = check(r0.wt, '--branch', 'task/930-demo', '--head', r0.head);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(r.stdout.trim(), `preconditions: ok ${r0.wt} branch=task/930-demo head=${r0.head}`);
  // A short sha for the head resolves to the same commit.
  assert.equal(check(r0.wt, '--branch', 'task/930-demo', '--head', r0.head.slice(0, 10)).status, 0);
  // Without --branch and --head only the worktree and in-progress checks run.
  assert.equal(check(r0.wt).status, 0);
});

test('#930 a worktree on the wrong branch is refused: main after an aborted rebase, a detached head', t => {
  const r0 = repo(t);
  git(r0.wt, 'switch', '-q', 'main');
  const onMain = check(r0.wt, '--branch', 'task/930-demo');
  assert.equal(onMain.status, 2);
  assert.match(onMain.stderr, /^preconditions: refused: .*930-demo is on branch main, expected task\/930-demo$/m);
  assert.equal(onMain.stdout, '');
  git(r0.wt, 'switch', '-q', '--detach', r0.head);
  const detached = check(r0.wt, '--branch', 'task/930-demo', '--head', r0.head);
  assert.equal(detached.status, 2);
  assert.match(detached.stderr, /detached HEAD, expected branch task\/930-demo/);
});

test('#930 a wrong head is refused with both commits named', t => {
  const r0 = repo(t);
  const base = git(r0.home, 'rev-parse', 'main');
  const r = check(r0.wt, '--branch', 'task/930-demo', '--head', base);
  assert.equal(r.status, 2);
  assert.match(r.stderr, new RegExp(`head mismatch in .*930-demo: HEAD is ${r0.head}, expected ${base}`));
  const unknown = check(r0.wt, '--head', 'no-such-ref');
  assert.equal(unknown.status, 2);
  assert.match(unknown.stderr, /expected head no-such-ref is not a commit/);
});

test('#930 a rebase, merge, cherry-pick or revert in progress is refused before the branch is compared', t => {
  for (const [marker, kind, dir] of [['rebase-merge', 'rebase', true], ['rebase-apply', 'rebase', true],
    ['MERGE_HEAD', 'merge', false], ['CHERRY_PICK_HEAD', 'cherry-pick', false], ['REVERT_HEAD', 'revert', false]]) {
    const r0 = repo(t);
    if (dir) fs.mkdirSync(path.join(r0.gitDir, marker));
    else fs.writeFileSync(path.join(r0.gitDir, marker), `${r0.head}\n`);
    const r = check(r0.wt, '--branch', 'task/930-demo', '--head', r0.head);
    assert.equal(r.status, 2, marker);
    assert.match(r.stderr, new RegExp(`^preconditions: refused: ${kind} in progress in .*930-demo; finish or abort it`, 'm'), marker);
  }
  // A real stopped rebase: HEAD is detached mid-rebase, and the rebase is what the refusal names.
  const r0 = repo(t);
  git(r0.home, 'switch', '-q', 'main');
  fs.writeFileSync(path.join(r0.home, 'tracked.txt'), 'main moved\n');
  git(r0.home, '-c', 'core.hooksPath=/dev/null', 'commit', '-qam', 'main moves');
  const stopped = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', 'rebase', 'main'], { cwd: r0.wt, env, encoding: 'utf8' });
  assert.notEqual(stopped.status, 0, 'the fixture rebase should stop on a conflict');
  const r = check(r0.wt, '--branch', 'task/930-demo');
  assert.equal(r.status, 2);
  assert.match(r.stderr, /rebase in progress/);
});

test('#930 not a worktree root, a missing directory and bad arguments are refused', t => {
  const r0 = repo(t);
  fs.mkdirSync(path.join(r0.wt, 'sub'));
  assert.match(check(path.join(r0.wt, 'sub')).stderr, /is not a worktree root/);
  assert.match(check(path.join(r0.root, 'missing')).stderr, /is not a directory/);
  for (const args of [[], [r0.wt, '--branch'], [r0.wt, '--colour', 'x'], [r0.wt, r0.wt]]) {
    const r = check(...args);
    assert.equal(r.status, 2, args.join(' '));
    assert.match(r.stderr, /usage: worktree-preconditions\.sh/, args.join(' '));
  }
});

test('#930 owner-gates --branch refuses a worktree on another branch before any lane, and accepts the right one', t => {
  const r0 = repo(t);
  const out = path.join(r0.root, 'out');
  const run = (...args) => spawnSync('zsh', [gates, ...args], { env: { ...env, MADO_GATES_OUT: out }, encoding: 'utf8', timeout: 20000 });
  git(r0.wt, 'switch', '-q', 'main');
  const wrong = run('--branch', 'task/930-demo', r0.wt, 'HEAD', 't', 'HEAD');
  assert.equal(wrong.status, 2, wrong.stdout + wrong.stderr);
  const summary = fs.readFileSync(path.join(out, 't-summary.txt'), 'utf8');
  assert.match(summary, /^owner-gates: refused: .*is on branch main, expected task\/930-demo/);
  assert.doesNotMatch(summary, /DONE|swift=|node=/);
  git(r0.wt, 'switch', '-q', 'task/930-demo');
  // The right branch passes the preconditions; this fixture then stops at the later preflight (not the gated copy).
  // #1119 D: one prefix is one run, so each attempt takes its own prefix.
  const right = run('--branch', 'task/930-demo', '--role', 'implementer', r0.wt, 'HEAD', 't-a2', 'HEAD');
  assert.equal(right.status, 2);
  const after = fs.readFileSync(path.join(out, 't-a2-summary.txt'), 'utf8');
  assert.doesNotMatch(after, /expected task\/930-demo|in progress|head mismatch/);
  assert.match(after, /refused: preflight: script is not the gated worktree copy/);
  // Without --branch owner-gates still refuses an operation in progress, now through the same checker.
  fs.mkdirSync(path.join(r0.gitDir, 'rebase-merge'));
  const rebase = run(r0.wt, 'HEAD', 't-a3', 'HEAD');
  assert.equal(rebase.status, 2);
  assert.match(fs.readFileSync(path.join(out, 't-a3-summary.txt'), 'utf8'), /^owner-gates: refused: rebase in progress in /);
  const bad = run('--branch', r0.wt, 'HEAD', 't');
  assert.equal(bad.status, 2);
});

function freshScenario(t, r0) {
  const bin = path.join(r0.root, 'bin');
  fs.mkdirSync(bin, { recursive: true });
  // #891: link the checked-in fake (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(path.join(freshDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  const stateFile = path.join(r0.root, 'state.json');
  const reset = () => fs.writeFileSync(stateFile, JSON.stringify({ phase: 'old', name: 'gpt-imple-9', status: 'idle', cwd: r0.home, reads: 0, prompts: 0, events: [] }));
  reset();
  const freshEnv = { ...env, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_SCENARIO: JSON.stringify({ dialog: true }),
    MADO_FIXTURE_STATE: stateFile, MADO_FIXTURE_DIR: freshDir, MADO_FRESH_START_SECS: '0.8', MADO_FRESH_CONFIRM_SECS: '0.25', MADO_FRESH_POLL_SECS: '0.02' };
  const run = () => spawnSync('/bin/bash', [fresh, 'w1:p5', 'gpt-imple-9', '--cwd', r0.home, '--task-worktree', r0.wt,
    '--prompt', `New task: Worktree: ${r0.wt}. Read the brief.`], { env: freshEnv, encoding: 'utf8', timeout: 10000 });
  const state = () => JSON.parse(fs.readFileSync(stateFile, 'utf8'));
  return { run, state, reset };
}

test('#930 start-fresh-codex refuses a task worktree with a rebase in progress or off its recorded branch, before the pane is touched', t => {
  const r0 = repo(t);
  // The dispatch marker (mark-target.mjs) records the task branch in the worktree's task identity.
  fs.mkdirSync(path.join(r0.wt, '.build/mado-verify'), { recursive: true });
  fs.writeFileSync(path.join(r0.wt, '.build/mado-verify/task-identity.json'), JSON.stringify({ issue: 930, task: 'i930', branch: 'task/930-demo' }));
  fs.mkdirSync(path.join(r0.gitDir, 'rebase-merge'));
  const s = freshScenario(t, r0);
  const rebase = s.run();
  assert.equal(rebase.status, 1);
  assert.match(rebase.stderr, /^FAIL start-fresh-codex: .*rebase in progress/m);
  fs.rmSync(path.join(r0.gitDir, 'rebase-merge'), { recursive: true });
  git(r0.wt, 'switch', '-q', 'main');
  const wrong = s.run();
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /is on branch main, expected task\/930-demo/);
  assert.equal(s.state().prompts, 0);
  assert.ok(!s.state().events.includes('send-new'), 'pane was touched');
  git(r0.wt, 'switch', '-q', 'task/930-demo');
  const ok = s.run();
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
  assert.equal(s.state().prompts, 1);
});

test('#930 fix1 (opus L2) a directory that cannot be entered is refused by name, never checked as the caller\'s tree', t => {
  const r0 = repo(t);
  const locked = path.join(r0.root, 'locked');
  fs.mkdirSync(locked);
  fs.chmodSync(locked, 0o600);
  t.after(() => { if (fs.existsSync(locked)) fs.chmodSync(locked, 0o755); });
  // Run from inside a worktree root: `git -C ''` would read this tree instead.
  const r = spawnSync('bash', [checker, locked, '--branch', 'task/930-demo'], { cwd: r0.wt, env, encoding: 'utf8', timeout: 20000 });
  assert.equal(r.status, 2, r.stdout + r.stderr);
  assert.equal(r.stdout, '');
  assert.match(r.stderr, new RegExp(`^preconditions: refused: cannot enter ${locked.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
});

test('#930 fix1 (opus L4) start-fresh-codex refuses a task worktree with no task identity or one without a branch', t => {
  const r0 = repo(t);
  const s = freshScenario(t, r0);
  const identity = path.join(r0.wt, '.build/mado-verify/task-identity.json');
  const missing = s.run();
  assert.equal(missing.status, 1, missing.stdout);
  assert.match(missing.stderr, /task identity .*task-identity\.json is missing; the branch cannot be checked \(write it with new-task-worktree\.sh or mark-target\.mjs\)/);
  fs.mkdirSync(path.dirname(identity), { recursive: true });
  fs.writeFileSync(identity, JSON.stringify({ issue: 930, task: 'i930' }));
  const noBranch = s.run();
  assert.equal(noBranch.status, 1, noBranch.stdout);
  assert.match(noBranch.stderr, /task identity .*task-identity\.json has no valid branch/);
  assert.equal(s.state().prompts, 0);
  assert.ok(!s.state().events.includes('send-new'), 'pane was touched');
  fs.writeFileSync(identity, JSON.stringify({ issue: 930, task: 'i930', branch: 'task/930-demo' }));
  const ok = s.run();
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
});

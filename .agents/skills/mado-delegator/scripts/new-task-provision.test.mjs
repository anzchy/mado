import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { provisionFakes } from './fixtures/new-task/provision-fakes.mjs';

// #930 (from #942): a fresh task worktree has neither node_modules nor the generated Xcode project, so the first RED
// receipt was classed an environment failure and the first owner-gates run refused at preflight. new-task-worktree.sh
// now runs `npm ci --ignore-scripts` and `xcodegen generate` in the new worktree, each under that worktree's
// scripts/heavy-lock.sh in the foreground, one after the other, before the dispatch marker; when either cannot run it
// writes no marker and prints the exact two commands.
const helper = fileURLToPath(new URL('./new-task-worktree.sh', import.meta.url));
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

function fixture(t, { lock = true } = {}) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-prov-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const home = path.join(root, 'opus-imple-9');
  fs.mkdirSync(home);
  git(home, 'init', '-q', '-b', 'main');
  fs.writeFileSync(path.join(home, '.gitignore'), '.build/\nnode_modules/\n*.xcodeproj/\n');
  fs.writeFileSync(path.join(home, 'tracked.txt'), 'base\n');
  const fakes = provisionFakes(home, path.join(root, 'fakes'));
  if (!lock) fs.rmSync(path.join(home, 'scripts/heavy-lock.sh'));
  git(home, 'add', '.');
  git(home, 'commit', '-qm', 'base');
  git(home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  git(home, 'switch', '-q', '--detach');
  const claims = path.join(root, 'claims');
  fs.mkdirSync(claims);
  fs.writeFileSync(path.join(claims, '651.json'), JSON.stringify({ issue: 651, paths: ['tracked.txt'] }));
  const target = path.join(root, '651-demo');
  const marker = path.join(home, '.build/mado-verify/target-worktree');
  const newTask = (extra = {}) => spawnSync('bash', [helper, '651', 'demo', '--pane-home', home, '--task', 'i651',
    '--handoff', path.join(root, 'h.md'), '--root', root],
  { cwd: root, env: { ...env, MADO_CLAIMS_DIR: claims, ...fakes.env, ...extra }, encoding: 'utf8', timeout: 20000 });
  const calls = () => fs.existsSync(fakes.log) ? fs.readFileSync(fakes.log, 'utf8').split('\n').filter(Boolean) : [];
  return { root, home, target, marker, newTask, calls, bin: fakes.env.NEW_TASK_TOOL_PATH };
}

const twoCommands = f => [
  new RegExp(`^  \\(cd ${esc(f.target)} && scripts/heavy-lock\\.sh npm ci --ignore-scripts\\)$`, 'm'),
  new RegExp(`^  \\(cd ${esc(f.target)} && PATH=${esc(f.bin)}:\\$PATH scripts/heavy-lock\\.sh xcodegen generate\\)$`, 'm'),
];

test('#930 the helper installs node_modules and generates the Xcode project in the new worktree under its heavy lock', t => {
  const f = fixture(t);
  const r = f.newTask();
  assert.equal(r.status, 0, r.stderr + r.stdout);
  // Two lock calls, one per step, in order, each in the new worktree; each tool ran under the lock.
  assert.deepEqual(f.calls(), [
    `heavy-lock npm ci --ignore-scripts cwd=${f.target}`,
    `npm ci --ignore-scripts cwd=${f.target} locked=1`,
    `heavy-lock xcodegen generate cwd=${f.target}`,
    `xcodegen generate cwd=${f.target} locked=1`,
  ]);
  // What the first receipt (an Xcode project) and the first owner-gates preflight (node_modules) need is there.
  assert.ok(fs.statSync(path.join(f.target, 'node_modules')).isDirectory());
  assert.ok(fs.statSync(path.join(f.target, 'Mado.xcodeproj')).isDirectory());
  assert.match(r.stdout, /^provisioned: node_modules, Mado\.xcodeproj \(npm ci --ignore-scripts, xcodegen generate under the heavy lock; log .*\/\.build\/provision\.log\)$/m);
  assert.ok(fs.existsSync(f.marker));
  assert.match(r.stdout, /^dispatch \(Claude\): /m);
});

test('#930 a failed npm ci writes no marker, skips xcodegen and prints the exact two commands', t => {
  const f = fixture(t);
  const r = f.newTask({ MADO_FAKE_NPM_FAIL: '1' });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /provisioning failed in .*651-demo: npm ci --ignore-scripts exited 1/);
  for (const line of twoCommands(f)) assert.match(r.stderr, line);
  assert.equal(f.calls().some(line => line.startsWith('xcodegen')), false);
  assert.equal(fs.existsSync(f.marker), false);
  assert.doesNotMatch(r.stdout, /^dispatch /m);
});

test('#930 xcodegen that leaves no Mado.xcodeproj is a failure, not a pass', t => {
  const f = fixture(t);
  const r = f.newTask({ MADO_FAKE_XCODEGEN_NOPROJECT: '1' });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /provisioning failed in .*651-demo: xcodegen generate left no Mado\.xcodeproj/);
  for (const line of twoCommands(f)) assert.match(r.stderr, line);
  assert.equal(fs.existsSync(f.marker), false);
});

test('#930 a worktree without scripts/heavy-lock.sh is not provisioned outside the lock', t => {
  const f = fixture(t, { lock: false });
  const r = f.newTask();
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /provisioning failed in .*651-demo: no executable scripts\/heavy-lock\.sh/);
  for (const line of twoCommands(f)) assert.match(r.stderr, line);
  assert.deepEqual(f.calls(), []);
  assert.equal(fs.existsSync(path.join(f.target, 'node_modules')), false);
  assert.equal(fs.existsSync(f.marker), false);
});

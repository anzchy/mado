import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { provisionFakes } from './fixtures/new-task/provision-fakes.mjs';

// #930 (from #927): dispatch needs a recorded overlap-check.py claim. `claim --record <issue>` writes the record only when
// the claim is clear (or ledger-only); new-task-worktree.sh refuses an issue without one. hotspots.txt lists the string
// catalog and the Table Recognition adapter and flow, so a second same-feature claim on them is refused (sequenced).
const here = path.dirname(fileURLToPath(import.meta.url));
const overlap = path.join(here, 'overlap-check.py');
const helper = path.join(here, 'new-task-worktree.sh');
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
Object.assign(env, { GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' });
const git = (cwd, ...args) => {
  const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...args], { cwd, env, encoding: 'utf8' });
  assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
  return r.stdout.trim();
};
const HOT = ['App/Resources/Localizable.xcstrings', 'App/TableRecognition/ViewerRecogniseTableAdapter.swift',
  'Packages/MadoKit/Sources/MadoApplication/TableRecognition/RecogniseTableFlow.swift'];

function fixture(t) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i930-claim-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const home = path.join(root, 'opus-imple-9');
  fs.mkdirSync(home);
  git(home, 'init', '-q', '-b', 'main');
  for (const file of [...HOT, 'App/Other.swift', 'tracked.txt']) {
    fs.mkdirSync(path.dirname(path.join(home, file)), { recursive: true });
    fs.writeFileSync(path.join(home, file), `${file}\n`);
  }
  const fakes = provisionFakes(home, path.join(root, 'fakes'));
  fs.writeFileSync(path.join(home, '.gitignore'), '.build/\nnode_modules/\n*.xcodeproj/\n'); // as the repo's .gitignore
  git(home, 'add', '.');
  git(home, 'commit', '-qm', 'base');
  git(home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  git(home, 'switch', '-q', '--detach');
  const claims = path.join(root, 'claims');
  const runEnv = { ...env, MADO_CLAIMS_DIR: claims };
  const claim = (...args) => spawnSync('python3', [overlap, ...args], { cwd: home, env: runEnv, encoding: 'utf8', timeout: 20000 });
  const inFlight = (name, file) => {
    const wt = path.join(root, name);
    git(home, 'worktree', 'add', '-q', '-b', `task/${name}`, wt, 'origin/main');
    fs.writeFileSync(path.join(wt, file), 'changed in flight\n');
    git(wt, 'commit', '-qam', `work on ${name}`);
  };
  const record = issue => path.join(claims, `${issue}.json`);
  const newTask = (...args) => spawnSync('bash', [helper, ...args, '--pane-home', home, '--task', 'i651', '--handoff', path.join(root, 'h.md'), '--root', root],
    { cwd: root, env: { ...runEnv, ...fakes.env }, encoding: 'utf8', timeout: 20000 });
  return { root, home, claims, claim, inFlight, record, newTask };
}

test('#930 hotspots.txt lists the string catalog and the Table Recognition adapter and flow files', () => {
  const lines = fs.readFileSync(path.join(here, 'hotspots.txt'), 'utf8').split('\n').map(line => line.trim());
  for (const file of HOT) assert.ok(lines.includes(file), file);
});

test('#930 a second same-feature claim on each new hotspot is refused, and records nothing', t => {
  for (const [i, file] of HOT.entries()) {
    const f = fixture(t);
    f.inFlight(`87${i}-first`, file);
    const r = f.claim('claim', '--record', '880', '--', file, 'App/Other.swift');
    assert.equal(r.status, 1, file + r.stdout + r.stderr);
    assert.match(r.stdout, new RegExp(`^HOTSPOT  task/87${i}-first  ${file.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}; sequence the items$`, 'm'));
    assert.equal(fs.existsSync(f.record(880)), false, file);
  }
});

test('#930 claim --record writes the record for a clear claim, with the paths and the upstream commit', t => {
  const f = fixture(t);
  f.inFlight('870-other', 'tracked.txt');
  const r = f.claim('claim', '--record', '880', '--', 'App/Other.swift', 'App/TableRecognition/');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /^NONE SHARED$/m);
  assert.match(r.stdout, new RegExp(`^claim recorded: ${f.record(880).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`, 'm'));
  const rec = JSON.parse(fs.readFileSync(f.record(880), 'utf8'));
  assert.equal(rec.issue, 880);
  assert.deepEqual(rec.paths, ['App/Other.swift', 'App/TableRecognition/']);
  assert.equal(rec.upstream, 'origin/main');
  assert.equal(rec.upstream_sha, git(f.home, 'rev-parse', 'origin/main'));
  assert.deepEqual(rec.branches, ['task/870-other']);
  assert.match(rec.recorded_at, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
  // --json keeps its machine-readable stdout: the record line goes to stderr there.
  const json = f.claim('--json', 'claim', '--record', '881', '--', 'App/Other.swift');
  assert.equal(json.status, 0, json.stderr);
  assert.deepEqual(JSON.parse(json.stdout), []);
  assert.match(json.stderr, /claim recorded: .*881\.json/);
});

test('#930 a refused claim removes an older record for the same issue; a bad issue is a usage error', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '880', '--', 'App/Other.swift').status, 0);
  assert.ok(fs.existsSync(f.record(880)));
  f.inFlight('870-first', 'App/Other.swift');
  const refused = f.claim('claim', '--record', '880', '--', 'App/Other.swift');
  assert.equal(refused.status, 1);
  assert.match(refused.stdout, /^SHARED   task\/870-first  App\/Other\.swift$/m);
  assert.equal(fs.existsSync(f.record(880)), false);
  for (const issue of ['0', 'x', '../880', '-1']) {
    const bad = f.claim('claim', '--record', issue, '--', 'App/Other.swift');
    assert.equal(bad.status, 3, issue);
  }
  assert.deepEqual(fs.readdirSync(f.claims), []);
});

test('#930 new-task-worktree.sh refuses an issue without a recorded claim and creates nothing', t => {
  const f = fixture(t);
  const r = f.newTask('651', 'demo');
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /no recorded overlap claim for #651 .*overlap-check\.py claim --record 651 -- <path>/);
  assert.equal(fs.existsSync(path.join(f.root, '651-demo')), false);
  assert.equal(fs.existsSync(path.join(f.home, '.build/mado-verify/target-worktree')), false);
  // A record for another issue, or a malformed record, is no claim for this one.
  fs.mkdirSync(f.claims, { recursive: true });
  fs.writeFileSync(f.record(651), JSON.stringify({ issue: 652, paths: ['App/Other.swift'] }));
  assert.match(f.newTask('651', 'demo').stderr, /no recorded overlap claim for #651/);
  fs.writeFileSync(f.record(651), '{not json');
  assert.match(f.newTask('651', 'demo').stderr, /no recorded overlap claim for #651/);
  fs.writeFileSync(f.record(651), JSON.stringify({ issue: 651, paths: [] }));
  assert.match(f.newTask('651', 'demo').stderr, /no recorded overlap claim for #651/);
  assert.equal(fs.existsSync(path.join(f.root, '651-demo')), false);
});

test('#930 new-task-worktree.sh accepts an issue with a recorded claim and prints it', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '651', '--', 'App/Other.swift').status, 0);
  const r = f.newTask('651', 'demo');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^claim: ${f.record(651).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')} paths=App/Other\\.swift$`, 'm'));
  assert.ok(fs.existsSync(path.join(f.root, '651-demo')));
});

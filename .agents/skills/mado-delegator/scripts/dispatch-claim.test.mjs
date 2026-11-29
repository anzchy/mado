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
  const json = f.claim('--json', 'claim', '--record', '881', '--', 'App/New.swift');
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

// #930 fix1 F3 (gpt H3, opus M1/L6): a recorded claim must prove "no parallel same-hotspot work".
const esc = s => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

test('#930 fix1 two issues claimed in one wave: the second is refused on a shared hotspot or path, before any worktree exists', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '881', '--', HOT[0], 'tracked.txt').status, 0);
  const hot = f.claim('claim', '--record', '882', '--', HOT[0], 'App/Other.swift');
  assert.equal(hot.status, 1, hot.stdout + hot.stderr);
  assert.match(hot.stdout, new RegExp(`^HOTSPOT  claim #881  ${esc(HOT[0])}; sequence the items$`, 'm'));
  assert.equal(fs.existsSync(f.record(882)), false);
  const shared = f.claim('claim', '--record', '883', '--', 'tracked.txt');
  assert.equal(shared.status, 1);
  assert.match(shared.stdout, /^SHARED   claim #881  tracked\.txt$/m);
  // A directory claim meets a recorded hotspot file inside it.
  assert.equal(f.claim('claim', '--record', '884', '--', HOT[1]).status, 0);
  const dir = f.claim('claim', '--record', '885', '--', 'App/TableRecognition/');
  assert.equal(dir.status, 1);
  assert.match(dir.stdout, new RegExp(`^HOTSPOT  claim #884  ${esc(HOT[1])}; sequence the items$`, 'm'));
  // An issue's own record is no conflict for its re-check; an unrelated path stays clear.
  assert.equal(f.claim('claim', '--record', '881', '--', HOT[0], 'tracked.txt').status, 0);
  assert.equal(f.claim('claim', '--record', '886', '--', 'App/Other.swift').status, 0);
  assert.deepEqual(fs.readdirSync(f.claims).sort(), ['881.json', '884.json', '886.json']);
});

test('#930 fix1 a dispatched claim counts while its branch is in flight, even with no commit yet; not once the branch is gone', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '651', '--', 'App/Other.swift').status, 0);
  const r = f.newTask('651', 'demo');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.equal(JSON.parse(fs.readFileSync(f.record(651), 'utf8')).branch, 'task/651-demo');
  const second = f.claim('claim', '--record', '652', '--', 'App/Other.swift');
  assert.equal(second.status, 1, second.stdout);
  assert.match(second.stdout, /^SHARED   claim #651  App\/Other\.swift$/m);
  git(f.home, 'worktree', 'remove', '--force', path.join(f.root, '651-demo'));
  git(f.home, 'branch', '-D', 'task/651-demo');
  assert.equal(f.claim('claim', '--record', '652', '--', 'App/Other.swift').status, 0);
});

test('#930 fix1 new-task-worktree.sh re-checks a recorded claim against current branches: a later overlapping branch refuses', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '651', '--', 'App/Other.swift').status, 0);
  const before = JSON.parse(fs.readFileSync(f.record(651), 'utf8'));
  // After the record: another task starts on the same file and main moves on.
  f.inFlight('870-late', 'App/Other.swift');
  fs.writeFileSync(path.join(f.home, 'tracked.txt'), 'main moved\n');
  git(f.home, 'commit', '-qam', 'main moves');
  git(f.home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  assert.notEqual(before.upstream_sha, git(f.home, 'rev-parse', 'origin/main'));
  const r = f.newTask('651', 'demo');
  assert.notEqual(r.status, 0, r.stdout);
  assert.match(r.stderr, /claim for #651 no longer clear against current branches/);
  assert.match(r.stderr, /SHARED   task\/870-late  App\/Other\.swift/);
  assert.equal(fs.existsSync(path.join(f.root, '651-demo')), false);
  assert.equal(fs.existsSync(f.record(651)), false, 'the stale record is removed');
});

test('#930 fix1 a stale but still clear record is re-recorded at the base new-task-worktree.sh branches from', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '651', '--', 'App/Other.swift').status, 0);
  const old = JSON.parse(fs.readFileSync(f.record(651), 'utf8'));
  fs.writeFileSync(f.record(651), JSON.stringify({ ...old, recorded_at: '2026-01-01T00:00:00Z' }));
  fs.writeFileSync(path.join(f.home, 'tracked.txt'), 'main moved\n');
  git(f.home, 'commit', '-qam', 'main moves');
  git(f.home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  const r = f.newTask('651', 'demo');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, /^claim: .*651\.json paths=App\/Other\.swift$/m);
  assert.match(r.stdout, /^claim re-checked: clear against current branches at origin\/main /m);
  const rec = JSON.parse(fs.readFileSync(f.record(651), 'utf8'));
  assert.equal(rec.upstream_sha, git(f.home, 'rev-parse', 'origin/main'));
  assert.notEqual(rec.recorded_at, '2026-01-01T00:00:00Z');
  assert.equal(rec.branch, 'task/651-demo');
});

test('#930 fix1 a claim that errors (exit 3) removes the older record for that issue', t => {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '880', '--', 'App/Other.swift').status, 0);
  const r = f.claim('--upstream', 'no-such-ref', 'claim', '--record', '880', '--', 'App/Other.swift');
  assert.equal(r.status, 3);
  assert.match(r.stderr, /unknown branch or commit: no-such-ref/);
  assert.match(r.stderr, /claim not recorded for #880; removed the older record .*880\.json/);
  assert.equal(fs.existsSync(f.record(880)), false);
  // A usage error in the issue itself touches no record.
  assert.equal(f.claim('claim', '--record', '881', '--', 'App/Other.swift').status, 0);
  assert.equal(f.claim('claim', '--record', '0881', '--', 'App/Other.swift').status, 3);
  assert.ok(fs.existsSync(f.record(881)));
});

// #930 fix2 F1 (gpt confirm1 F1): the re-check runs against the base the worktree is created from, never against an
// upstream the record names; a hand-written record cannot make another in-flight branch count as its own upstream.
test('#930 fix2 a record naming another upstream is re-checked against the worktree base and refused before any worktree', t => {
  const f = fixture(t);
  f.inFlight('870-other', HOT[0]);
  fs.mkdirSync(f.claims, { recursive: true });
  fs.writeFileSync(f.record(651), JSON.stringify({ issue: 651, paths: [HOT[0]], upstream: 'task/870-other',
    upstream_sha: git(f.home, 'rev-parse', 'task/870-other'), branches: [], recorded_at: '2026-11-28T00:00:00Z' }));
  // The same claim against the record's upstream is clear: that branch counts as merged into itself.
  const self = spawnSync('python3', [overlap, '--upstream', 'task/870-other', 'claim', '--', HOT[0]],
    { cwd: f.home, env: { ...env, MADO_CLAIMS_DIR: path.join(f.root, 'no-claims') }, encoding: 'utf8' });
  assert.match(self.stdout, /^NONE SHARED$/m, self.stderr);
  const r = f.newTask('651', 'demo');
  assert.notEqual(r.status, 0, r.stdout);
  assert.match(r.stderr, /claim for #651 no longer clear against current branches/);
  assert.match(r.stderr, new RegExp(`^HOTSPOT  task/870-other  ${esc(HOT[0])}; sequence the items$`, 'm'));
  assert.equal(fs.existsSync(path.join(f.root, '651-demo')), false);
  assert.equal(fs.existsSync(path.join(f.home, '.build/mado-verify/target-worktree')), false);
  assert.equal(git(f.home, 'branch', '--list', 'task/651-demo'), '');
  assert.equal(fs.existsSync(f.record(651)), false, 'the record is removed');
});

test('#930 fix2 a clear record naming another upstream is re-recorded at the worktree base', t => {
  const f = fixture(t);
  f.inFlight('870-other', 'tracked.txt');
  fs.mkdirSync(f.claims, { recursive: true });
  fs.writeFileSync(f.record(651), JSON.stringify({ issue: 651, paths: ['App/Other.swift'], upstream: 'task/870-other' }));
  const r = f.newTask('651', 'demo');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.match(r.stdout, /^claim re-checked: clear against current branches at origin\/main /m);
  const rec = JSON.parse(fs.readFileSync(f.record(651), 'utf8'));
  assert.equal(rec.upstream, 'origin/main');
  assert.equal(rec.upstream_sha, git(f.home, 'rev-parse', 'origin/main'));
});

// #930 fix2 N1 (opus confirm1 N1): a bound record ends when its branch has landed on upstream, by squash merge (this
// repo's method: `git cherry` matches no squashed multi-commit branch) or by a merge commit (the branch is 0 ahead), even
// while the branch itself is kept; a branch with unlanded commits, or none yet, still counts.
function dispatchedWithTwoCommits(t) {
  const f = fixture(t);
  assert.equal(f.claim('claim', '--record', '651', '--', 'App/Other.swift').status, 0);
  const r = f.newTask('651', 'demo');
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const wt = path.join(f.root, '651-demo');
  fs.writeFileSync(path.join(wt, 'App/Other.swift'), 'one\n');
  git(wt, 'commit', '-qam', 'first');
  fs.writeFileSync(path.join(wt, 'App/Other.swift'), 'one\ntwo\n');
  git(wt, 'commit', '-qam', 'second');
  git(f.home, 'worktree', 'remove', '--force', wt); // worktree-cleanup removes the worktree, not the branch
  const land = (...mergeArgs) => {
    git(f.home, 'switch', '-q', '--detach', 'origin/main');
    git(f.home, 'merge', '-q', ...mergeArgs, 'task/651-demo');
    if (mergeArgs.includes('--squash')) git(f.home, 'commit', '-qm', 'demo (#651)');
    git(f.home, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  };
  return { ...f, land };
}

test('#930 fix2 a record whose kept branch is not yet landed still refuses a second claim', t => {
  const f = dispatchedWithTwoCommits(t);
  const r = f.claim('claim', '--record', '652', '--', 'App/Other.swift');
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stdout, /^SHARED   claim #651  App\/Other\.swift$/m);
});

test('#930 fix2 a record ends once its multi-commit branch lands by squash merge, branch kept', t => {
  const f = dispatchedWithTwoCommits(t);
  f.land('--squash');
  assert.equal(git(f.home, 'branch', '--list', 'task/651-demo'), 'task/651-demo');
  const r = f.claim('claim', '--record', '652', '--', 'App/Other.swift');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /^NONE SHARED$/m);
});

test('#930 fix2 a record ends once its branch lands by a merge commit, branch kept', t => {
  const f = dispatchedWithTwoCommits(t);
  f.land('--no-ff', '-m', 'Merge demo (#651)');
  assert.equal(git(f.home, 'rev-list', '--count', 'origin/main..task/651-demo'), '0');
  const r = f.claim('claim', '--record', '652', '--', 'App/Other.swift');
  assert.equal(r.status, 0, r.stdout + r.stderr);
  assert.match(r.stdout, /^NONE SHARED$/m);
});

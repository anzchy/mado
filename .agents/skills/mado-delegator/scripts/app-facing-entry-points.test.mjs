// #1206 (#1205 D01): local full gates (owner-gates-tools.mjs select, read by owner-gates.sh) and the Hosted pre-audit
// (hosted-preaudit.mjs app-facing) use one App path decision, appFacingAtCommits on the pinned merge-base and head with the
// NUL-separated path list. Every case runs the real CLIs on real temporary repositories (Linux CI safe: git and node only).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DIFF_NAME_ARGS } from '../../mado-verify/scripts/gate-policy.mjs';
import { RULES_PATH } from '../../mado-verify/scripts/app-facing-rules.mjs';
import { root, fixture } from './owner-gates.helpers.mjs';

const tools = fileURLToPath(new URL('./owner-gates-tools.mjs', import.meta.url));
const gitEnv = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_')));
const realRules = fs.readFileSync(path.join(root, RULES_PATH), 'utf8');
const LEGACY_SCRIPT = '.agents/skills/mado-delegator/scripts/owner-gates.sh';
const LEGACY_LINE = "app_facing='^(App/|AppTests/|project\\.yml$|Packages/MadoKit/Sources/MadoMacUI/)'";
// The receipt plugin reads "No such file or directory" in a failure as an environment failure, so CLI output in messages
// is masked (a missing diff file is an expected refusal here).
const mask = text => String(text ?? '').replace(/no such file or directory/gi, 'missing file').replace(/ENOENT/g, 'E_NOENT');
const SHAPE = /^native=[01]\nagents=[01]\ntdd=[01]\nnode=[01]\napp-facing=([01])\n$/;

/** A repository with a base commit (`base` files; the real rules file unless `rules` is given or null) and a head
 *  commit made by `change(ops)`. origin/main is the base, so the pinned range is base..head. */
function pair(t, { base = {}, rules = realRules, change = () => {}, renames } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-entry-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => {
    const r = spawnSync('git', ['-C', dir, '--literal-pathspecs', ...args], { encoding: 'utf8', env: gitEnv });
    assert.equal(r.status, 0, `git ${args.join(' ')}: ${r.stderr}`);
    return r.stdout.trim();
  };
  const write = (rel, body = 'x\n') => {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
    fs.writeFileSync(path.join(dir, rel), body);
    git('add', '--', rel);
  };
  git('init', '-q', '-b', 'main');
  for (const [key, value] of [['user.email', 'fixture@example.invalid'], ['user.name', 'Fixture'], ['commit.gpgsign', 'false'],
    ['core.hooksPath', '/dev/null']]) git('config', key, value);
  if (renames !== undefined) git('config', 'diff.renames', String(renames));
  if (rules !== null) write(RULES_PATH, rules);
  for (const [rel, body] of Object.entries(base)) write(rel, body);
  git('commit', '-q', '--allow-empty', '-m', 'base');
  const mergeBase = git('rev-parse', 'HEAD');
  git('update-ref', 'refs/remotes/origin/main', mergeBase);
  change({ write, remove: rel => git('rm', '-q', '--', rel), move: (from, to) => {
    fs.mkdirSync(path.dirname(path.join(dir, to)), { recursive: true });
    git('mv', '--', from, to);
  } });
  git('commit', '-q', '--allow-empty', '-m', 'head');
  return { dir, mergeBase, head: git('rev-parse', 'HEAD') };
}

/** The selector exactly as owner-gates.sh calls it: diff.nul from `git diff --name-only -z --no-renames`, then
 *  `select <diff.nul> <worktree> <mergeBase> <head>`. `diff` replaces the file's bytes; null leaves no file. */
function select(t, { dir, mergeBase, head }, { diff, args } = {}) {
  const out = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-select-'));
  t.after(() => fs.rmSync(out, { recursive: true, force: true }));
  const file = path.join(out, 'diff.nul');
  if (diff === undefined) {
    const listed = spawnSync('git', ['-C', dir, ...DIFF_NAME_ARGS, mergeBase, head], { env: gitEnv });
    assert.equal(listed.status, 0);
    fs.writeFileSync(file, listed.stdout);
  } else if (diff !== null) fs.writeFileSync(file, diff);
  const r = spawnSync(process.execPath, [tools, 'select', ...(args ?? [file, dir, mergeBase, head])], { encoding: 'utf8', env: gitEnv });
  const shaped = SHAPE.exec(r.stdout);
  r.stdout = mask(r.stdout); r.stderr = mask(r.stderr);
  return { ...r, appFacing: r.status === 0 && shaped ? shaped[1] : null };
}

test('i1206 WI-1 select prints the shared decision: App, AppTests, root project.yml and MadoMacUI hit; look-alikes do not', t => {
  for (const [file, expected] of [
    ['App/MadoApp.swift', '1'], ['AppTests/FooTests.swift', '1'], ['project.yml', '1'],
    ['Packages/MadoKit/Sources/MadoMacUI/View.swift', '1'],
    ['docs/guide.md', '0'], ['Packages/MadoKit/Sources/MadoCore/A.swift', '0'], ['sub/project.yml', '0'], ['Apple/x.swift', '0'],
    ['AppTestsX/x.swift', '0'], ['project.yml.bak', '0'], ['Packages/MadoKit/Sources/MadoMacUIX/V.swift', '0'],
  ]) {
    const r = select(t, pair(t, { change: ({ write }) => write(file) }));
    assert.equal(r.status, 0, `${file}: ${r.stderr}`);
    assert.match(r.stdout, SHAPE, file);
    assert.equal(r.appFacing, expected, file);
  }
});

test('i1206 WI-1 select: add, delete, rename in and rename out decide the same with diff.renames true and false', t => {
  const base = { 'App/Old.swift': 'old app\n', 'docs/In.md': 'moving in\n', 'docs/Keep.md': 'docs only\n' };
  const cases = [
    ['add', ({ write }) => write('App/New.swift'), '1'],
    ['delete', ({ remove }) => remove('App/Old.swift'), '1'],
    ['rename out', ({ move }) => move('App/Old.swift', 'docs/Old.swift'), '1'],
    ['rename in', ({ move }) => move('docs/In.md', 'App/In.swift'), '1'],
    ['docs rename', ({ move }) => move('docs/Keep.md', 'docs/Moved.md'), '0'],
  ];
  for (const renames of [true, false]) for (const [kind, change, expected] of cases) {
    const r = select(t, pair(t, { base, change, renames }));
    assert.equal(r.status, 0, `${kind} renames=${renames}: ${r.stderr}`);
    assert.equal(r.appFacing, expected, `${kind} renames=${renames}`);
  }
});

test('i1206 WI-1 select: a Chinese App name hits; a docs name with a newline before App/ does not; an empty range runs', t => {
  assert.equal(select(t, pair(t, { change: ({ write }) => write('App/视图.swift') })).appFacing, '1');
  assert.equal(select(t, pair(t, { change: ({ write }) => write('docs/中文.md') })).appFacing, '0');
  const newline = select(t, pair(t, { change: ({ write }) => write('docs/a\nApp/b.md') }));
  assert.equal(newline.status, 0, newline.stderr);
  assert.equal(newline.appFacing, '0');
  const empty = select(t, pair(t));
  assert.equal(empty.status, 0, empty.stderr);
  assert.equal(empty.appFacing, '1', 'a valid range with no changed paths never allows a skip');
  assert.match(empty.stderr, /^app-facing-reason=Uncertain /m);
});

test('i1206 WI-1 select refuses without the pinned range, with a wrong commit or a missing, broken or different diff file', t => {
  const p = pair(t, { change: ({ write }) => write('docs/x.md') });
  const listed = `docs/x.md\0`;
  for (const [label, options] of [
    ['diff file only', { args: [] }], ['no head', { args: null }], ['extra argument', { args: 'extra' }],
    ['missing diff file', { diff: null }], ['no trailing NUL', { diff: 'docs/x.md' }], ['empty entry', { diff: `\0${listed}` }],
    ['different list', { diff: 'docs/y.md\0' }], ['empty file for a changed range', { diff: '' }],
  ]) {
    const file = path.join(os.tmpdir(), 'unused.nul');
    const args = options.args === undefined ? undefined
      : options.args === null ? [file, p.dir, p.mergeBase]
        : options.args === 'extra' ? [file, p.dir, p.mergeBase, p.head, 'x'] : [file];
    const r = select(t, p, { ...options, args });
    assert.equal(r.status, 2, `${label}: ${r.stdout}${r.stderr}`);
    assert.doesNotMatch(r.stdout, /^app-facing=/m, label);
  }
  const missing = '0'.repeat(40);
  for (const [label, range] of [['unknown merge-base', { ...p, mergeBase: missing }], ['unknown head', { ...p, head: missing }]]) {
    const r = select(t, range, { diff: listed });
    assert.equal(r.status, 2, `${label}: ${r.stdout}${r.stderr}`);
    assert.doesNotMatch(r.stdout, /^app-facing=/m, label);
  }
});

test('i1206 WI-1 select: an unreadable rules blob at both ends is Uncertain: app-facing=1 with the reason on stderr', t => {
  const r = select(t, pair(t, { rules: '{"version":1,"rules":[', change: ({ write }) => write('docs/x.md') }));
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.appFacing, '1');
  assert.match(r.stderr, /^app-facing-reason=Uncertain App-facing policy: /m);
});

test('i1206 WI-1 select reads the committed rules (D06) and forces a rules-file change (D07)', t => {
  const widened = JSON.stringify({ version: 1, rules: [{ type: 'prefix', path: 'docs/' }] });
  const narrowed = JSON.stringify({ version: 1, rules: [{ type: 'exact', path: 'project.yml' }] });
  assert.equal(select(t, pair(t, { rules: widened, change: ({ write }) => write('docs/x.md') })).appFacing, '1', 'widened');
  assert.equal(select(t, pair(t, { rules: narrowed, change: ({ write }) => write('App/x.swift') })).appFacing, '0', 'narrowed');
  for (const [kind, change] of [
    ['emptied', ({ write }) => write(RULES_PATH, '{"version":1,"rules":[]}\n')],
    ['deleted', ({ remove }) => remove(RULES_PATH)],
    ['renamed out', ({ move }) => move(RULES_PATH, `${RULES_PATH}.old`)],
  ]) {
    const r = select(t, pair(t, { change }));
    assert.equal(r.status, 0, `${kind}: ${r.stderr}`);
    assert.equal(r.appFacing, '1', kind);
  }
});

test('i1206 WI-1 select: a merge-base with only the old owner-gates.sh line still decides (legacy rules, no Uncertain)', t => {
  const legacy = { [LEGACY_SCRIPT]: `#!/bin/zsh\n${LEGACY_LINE}\n` };
  for (const [file, expected] of [['docs/x.md', '0'], ['App/x.swift', '1']]) {
    const r = select(t, pair(t, { rules: null, base: legacy, change: ({ write }) => write(file) }));
    assert.equal(r.status, 0, `${file}: ${r.stderr}`);
    assert.equal(r.appFacing, expected, file);
    assert.doesNotMatch(r.stderr, /Uncertain/, file);
  }
  const introduced = select(t, pair(t, { rules: null, base: legacy, change: ({ write }) => write(RULES_PATH, realRules) }));
  assert.equal(introduced.appFacing, '1', 'introducing the rules file over the legacy line forces the run');
  assert.doesNotMatch(introduced.stderr, /Uncertain/);
});

// owner-gates.sh itself: the fixture commits a real base and head (owner-gates.helpers.mjs) and the selector decides.
const appTestsRan = f => fs.existsSync(f.xcodeMarker) && /^build-for-testing$/m.test(fs.readFileSync(f.xcodeMarker, 'utf8'));
test('i1206 WI-1 owner-gates: a newline docs name skips, an empty diff runs, and the reason is kept after the run', t => {
  const newline = fixture(t, 'pass', 2, true, { diff: 'docs/a\nApp/b.md' });
  assert.equal(newline.result.status, 0, mask(newline.result.stderr + newline.summary));
  assert.match(newline.summary, /^apptests=skip \(no App-facing change\)$/m);
  assert.equal(appTestsRan(newline), false);
  assert.match(newline.summary, /^app-facing-reason=No App-facing path matched$/m);
  const empty = fixture(t, 'pass', 2, true, { diff: '' });
  assert.equal(empty.result.status, 0, mask(empty.result.stderr + empty.summary));
  assert.equal(appTestsRan(empty), true);
  assert.match(empty.summary, /^apptests-retained=0 2\/0$/m);
  assert.match(empty.summary, /^app-facing-reason=Uncertain App-facing policy: /m);
  assert.match(fs.readFileSync(path.join(empty.out, 'run-select.log'), 'utf8'), /^app-facing-reason=Uncertain /m);
  assert.ok(fs.existsSync(path.join(empty.out, 'run-diff.nul')), 'diff.nul is still written for failure facts and reruns');
});

test('i1206 WI-1 owner-gates: committed rules decide the local App tests (D06 widened and narrowed)', t => {
  const widened = fixture(t, 'pass', 2, true, { diff: 'docs/x.md', rules: JSON.stringify({ version: 1, rules: [{ type: 'prefix', path: 'docs/' }] }) });
  assert.equal(widened.result.status, 0, mask(widened.result.stderr + widened.summary));
  assert.equal(appTestsRan(widened), true, widened.summary);
  const narrowed = fixture(t, 'pass', 2, true, { diff: 'App/MadoApp.swift', rules: JSON.stringify({ version: 1, rules: [{ type: 'exact', path: 'project.yml' }] }) });
  assert.equal(narrowed.result.status, 0, mask(narrowed.result.stderr + narrowed.summary));
  assert.equal(appTestsRan(narrowed), false);
  assert.match(narrowed.summary, /^apptests=skip \(no App-facing change\)$/m);
});

test('i1206 WI-1 owner-gates parses the fifth selection line strictly and acts on it', t => {
  const good = 'native=0\nagents=1\ntdd=1\nnode=1\n';
  for (const selectOutput of [`${good}rules=1`, `${good}rules=0`, `${good}app-facing=2`, `${good}app-facing=`, `${good}app-facing=yes`,
    good.trim(), `${good}app-facing=1\napp-facing=1`, `${good}app-facing=0\nextra=1`, `app-facing=1\n${good.trim()}`,
    'native=0\nagents=1\ntdd=1\napp-facing=1\nnode=1']) {
    const f = fixture(t, 'pass', 2, true, { selectOutput });
    assert.equal(f.result.status, 2, `${JSON.stringify(selectOutput)}: ${mask(f.result.stderr)}`);
    assert.match(f.summary, /^owner-gates: refused: invalid suite selection/m, JSON.stringify(selectOutput));
    assert.doesNotMatch(f.summary, /^DONE$/m);
  }
  const hit = fixture(t, 'pass', 2, true, { selectOutput: `${good}app-facing=1` });
  assert.equal(hit.result.status, 0, mask(hit.result.stderr + hit.summary));
  assert.equal(appTestsRan(hit), true);
  const miss = fixture(t, 'pass', 2, true, { diff: 'App/MadoApp.swift', selectOutput: `${good}app-facing=0` });
  assert.equal(miss.result.status, 0, mask(miss.result.stderr + miss.summary));
  assert.equal(appTestsRan(miss), false, 'the shell no longer decides App-facing paths itself');
  assert.match(miss.summary, /^apptests=skip \(no App-facing change\)$/m);
});

test('i1206 WI-1 owner-gates --precheck stays Package only on an App-facing diff', t => {
  const f = fixture(t, 'pass', 2, false, { diff: 'App/MadoApp.swift', args: ['--precheck'] });
  const summaryPath = path.join(f.out, 'run-precheck-summary.txt');
  const summary = fs.existsSync(summaryPath) ? fs.readFileSync(summaryPath, 'utf8') : '';
  assert.equal(f.result.status, 0, mask(f.result.stderr) + summary);
  assert.match(summary, /^PRECHECK_DONE$/m);
  assert.equal(fs.existsSync(f.xcodeMarker), false);
  assert.doesNotMatch(summary, /^apptests/m);
});

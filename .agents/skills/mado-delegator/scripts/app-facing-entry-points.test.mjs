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

test('i1207 delegator guide describes App evidence refusal at every entry', () => {
  const guide = fs.readFileSync(fileURLToPath(new URL('../references/guide.md', import.meta.url)), 'utf8');
  assert.match(guide, /#1207 D02:.*render, post, record and check/);
  assert.match(guide, /apptests=0.*process exit/);
});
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
  }, git, mergeBase, gitlink: (rel, id) => git('update-index', '--add', '--cacheinfo', `160000,${id},${rel}`) });
  git('commit', '-q', '--allow-empty', '-m', 'head');
  return { dir, mergeBase, head: git('rev-parse', 'HEAD') };
}

/** The selector exactly as owner-gates.sh calls it: diff.nul from `git diff --name-only -z --no-renames`, then
 *  `select <diff.nul> <worktree> <mergeBase> <head>`. `diff` replaces the file's bytes; null leaves no file. */
function select(t, { dir, mergeBase, head }, { diff, args, env = gitEnv, cwd = dir, tool = tools } = {}) {
  const out = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-select-'));
  t.after(() => fs.rmSync(out, { recursive: true, force: true }));
  const file = path.join(out, 'diff.nul');
  if (diff === undefined) {
    // #1206 fix1: listed like owner-gates.sh lists it: from the worktree it was given, with the caller's environment.
    const listed = spawnSync('git', ['-C', cwd, ...DIFF_NAME_ARGS, mergeBase, head], { env });
    assert.equal(listed.status, 0);
    fs.writeFileSync(file, listed.stdout);
  } else if (diff !== null) fs.writeFileSync(file, diff);
  const r = spawnSync(process.execPath, [tool, 'select', ...(args ?? [file, cwd, mergeBase, head])], { encoding: 'utf8', env });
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

// WI-2: hosted-preaudit.mjs app-facing calls the same decision. Both CLIs run on the same commit pairs.
const preauditScript = fileURLToPath(new URL('./hosted-preaudit.mjs', import.meta.url));
function preaudit({ dir, mergeBase, head }, script = preauditScript, { env = gitEnv, cwd = dir } = {}) {
  const r = spawnSync(process.execPath, [script, 'app-facing', '--worktree', cwd, '--base', mergeBase, '--main-tip', mergeBase, '--head', head],
    { encoding: 'utf8', env });
  const line = /^app-facing=(yes|no)\n$/.exec(r.stdout);
  return { status: r.status, stdout: mask(r.stdout), stderr: mask(r.stderr), appFacing: r.status === 0 && line ? line[1] : null };
}
const widenedRules = JSON.stringify({ version: 1, rules: [{ type: 'prefix', path: 'docs/' }] });
const narrowedRules = JSON.stringify({ version: 1, rules: [{ type: 'exact', path: 'project.yml' }] });
const legacyBase = { [LEGACY_SCRIPT]: `#!/bin/zsh\n${LEGACY_LINE}\n` };
const write = file => ({ write: w }) => w(file);
const PAIRS = [
  ...['App/MadoApp.swift', 'AppTests/FooTests.swift', 'project.yml', 'Packages/MadoKit/Sources/MadoMacUI/View.swift', 'App/视图.swift']
    .map(file => [file, { change: write(file) }, true]),
  ...['docs/guide.md', 'Packages/MadoKit/Sources/MadoCore/A.swift', 'sub/project.yml', 'Apple/x.swift', 'AppTestsX/x.swift',
    'project.yml.bak', 'Packages/MadoKit/Sources/MadoMacUIX/V.swift', 'docs/中文.md', 'docs/a\nApp/b.md']
    .map(file => [JSON.stringify(file), { change: write(file) }, false]),
  ...[true, false].flatMap(renames => [
    [`rename out renames=${renames}`, { renames, base: { 'App/Old.swift': 'a\n' }, change: ({ move }) => move('App/Old.swift', 'docs/Old.swift') }, true],
    [`rename in renames=${renames}`, { renames, base: { 'docs/In.md': 'a\n' }, change: ({ move }) => move('docs/In.md', 'App/In.swift') }, true],
    [`delete renames=${renames}`, { renames, base: { 'App/Old.swift': 'a\n' }, change: ({ remove }) => remove('App/Old.swift') }, true],
    [`docs rename renames=${renames}`, { renames, base: { 'docs/K.md': 'a\n' }, change: ({ move }) => move('docs/K.md', 'docs/M.md') }, false],
  ]),
  ['empty range', {}, true],
  ['D06 widened', { rules: widenedRules, change: write('docs/x.md') }, true],
  ['D06 narrowed', { rules: narrowedRules, change: write('App/x.swift') }, false],
  ['D07 emptied rules', { change: ({ write: w }) => w(RULES_PATH, '{"version":1,"rules":[]}\n') }, true],
  ['D07 deleted rules', { change: ({ remove }) => remove(RULES_PATH) }, true],
  ['legacy docs', { rules: null, base: legacyBase, change: write('docs/x.md') }, false],
  ['legacy App', { rules: null, base: legacyBase, change: write('App/x.swift') }, true],
  ['legacy base, rules introduced', { rules: null, base: legacyBase, change: ({ write: w }) => w(RULES_PATH, realRules) }, true],
  ['unreadable rules blob', { rules: '{"version":1,"rules":[', change: write('docs/x.md') }, true],
];

test('i1206 WI-2 the selector and the Hosted pre-audit CLI give the same decision on the same commit pairs', t => {
  const rows = [];
  for (const [label, spec, expected] of PAIRS) {
    const p = pair(t, spec);
    const local = select(t, p), hosted = preaudit(p);
    assert.equal(local.status, 0, `${label} select: ${local.stderr}`);
    assert.equal(hosted.status, 0, `${label} pre-audit: ${hosted.stderr}`);
    rows.push([label, local.appFacing, hosted.appFacing]);
    assert.equal(local.appFacing, expected ? '1' : '0', `${label} select`);
    assert.equal(hosted.appFacing, expected ? 'yes' : 'no', `${label} pre-audit`);
  }
  if (process.env.I1206_PAIRS === '1') console.log(rows.map(row => row.join(' | ')).join('\n'));
});

test('i1206 WI-2 pre-audit: Uncertain policy prints yes with its reason; a wrong commit prints no app-facing line', t => {
  const uncertain = preaudit(pair(t, { rules: '{"version":1,"rules":[', change: write('docs/x.md') }));
  assert.equal(uncertain.appFacing, 'yes');
  assert.match(uncertain.stderr, /Uncertain App-facing policy: /);
  const empty = preaudit(pair(t));
  assert.equal(empty.appFacing, 'yes', 'a valid range with no changed paths never allows a skip');
  const p = pair(t, { change: write('docs/x.md') });
  for (const [label, range] of [['unknown head', { ...p, head: '0'.repeat(40) }], ['unknown base', { ...p, mergeBase: '0'.repeat(40) }]]) {
    const r = preaudit(range);
    assert.notEqual(r.status, 0, label);
    assert.doesNotMatch(r.stdout, /app-facing=/, label);
  }
});

test('i1206 WI-2 pre-audit decides without owner-gates.sh beside it (no shell-source pattern)', t => {
  const tree = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-copy-'));
  t.after(() => fs.rmSync(tree, { recursive: true, force: true }));
  for (const rel of ['.agents/skills/mado-delegator/scripts/hosted-preaudit.mjs', '.agents/skills/mado-verify/scripts/app-facing-rules.mjs',
    '.agents/skills/mado-verify/scripts/verification-range.mjs', '.agents/skills/mado-verify/scripts/gate-policy.mjs']) {
    fs.mkdirSync(path.dirname(path.join(tree, rel)), { recursive: true });
    fs.copyFileSync(path.join(root, rel), path.join(tree, rel));
  }
  const script = path.join(tree, '.agents/skills/mado-delegator/scripts/hosted-preaudit.mjs');
  for (const [file, expected] of [['docs/x.md', 'no'], ['App/x.swift', 'yes']]) {
    const r = preaudit(pair(t, { change: write(file) }), script);
    assert.equal(r.status, 0, `${file}: ${r.stderr}`);
    assert.equal(r.appFacing, expected, file);
  }
});

// #1206 fix1 F1: a Git setting the caller, the repository or a committed .gitmodules brings along must not hide a path.
// These cases pass the variables through to the child processes (not stripped), as a real caller's shell would.
const PLUGIN = '1'.repeat(40), PLUGIN2 = '2'.repeat(40);
const ignoreAllEnv = { ...gitEnv, GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'diff.ignoreSubmodules', GIT_CONFIG_VALUE_0: 'all' };
const gitmodules = '[submodule "plugin"]\n\tpath = App/Plugin\n\turl = ./plugin\n\tignore = all\n';
const SETTINGS = [
  ['GIT_CONFIG_* diff.ignoreSubmodules=all', ignoreAllEnv, () => {}],
  ['repository config diff.ignoreSubmodules=all', gitEnv, ({ git }) => git('config', 'diff.ignoreSubmodules', 'all')],
  ['committed .gitmodules ignore=all', gitEnv, ({ write: w }) => w('.gitmodules', gitmodules)],
];
const both = (t, p, opts = {}) => [select(t, p, opts), preaudit(p, preauditScript, opts)];

test('i1206 fix1 WI-1 a gitlink under App/ with a docs change: no Git ignore setting hides it at either entry point', t => {
  for (const [label, env, setting] of SETTINGS) {
    const p = pair(t, { change: ops => { setting(ops); ops.gitlink('App/Plugin', PLUGIN); ops.write('docs/x.md'); } });
    const [local, hosted] = both(t, p, { env });
    assert.equal(local.status, 0, `${label} select: ${local.stderr}`);
    assert.equal(local.appFacing, '1', `${label}: the selector must run the App tests`);
    assert.equal(hosted.appFacing, 'yes', `${label}: the pre-audit must say yes (${hosted.stderr})`);
  }
});

test('i1206 fix1 WI-1 a gitlink-only change (added or moved) is an App path, not an empty or uncertain range', t => {
  for (const [label, env, setting] of [['no setting', gitEnv, () => {}], ...SETTINGS]) {
    for (const [kind, base, id] of [['added', null, PLUGIN], ['updated', PLUGIN, PLUGIN2]]) {
      const p = pair(t, { change: ops => {
        if (base) { ops.gitlink('App/Plugin', base); ops.git('commit', '-q', '-m', 'gitlink base'); ops.git('update-ref', 'refs/remotes/origin/main', 'HEAD'); }
        setting(ops); ops.gitlink('App/Plugin', id);
      } });
      if (base) p.mergeBase = spawnSync('git', ['-C', p.dir, 'rev-parse', 'refs/remotes/origin/main'], { encoding: 'utf8', env: gitEnv }).stdout.trim();
      const [local, hosted] = both(t, p, { env });
      assert.equal(local.appFacing, '1', `${label} ${kind}: ${local.stderr}`);
      assert.match(local.stderr, /^app-facing-reason=App-facing path matched/m, `${label} ${kind}: decided on the gitlink path`);
      assert.equal(hosted.appFacing, 'yes', `${label} ${kind}`);
      assert.doesNotMatch(hosted.stderr, /Uncertain/, `${label} ${kind}: decided on the gitlink path`);
    }
  }
});

test('i1206 fix1 WI-1 replace refs cannot swap the head tree or the committed rules', t => {
  // A replacement for the head commit whose tree has only the docs change.
  const head = pair(t, { change: ({ write: w }) => { w('App/x.swift'); w('docs/x.md'); } });
  const g = (...args) => spawnSync('git', ['-C', head.dir, ...args], { encoding: 'utf8', env: gitEnv }).stdout.trim();
  g('read-tree', head.mergeBase); g('update-index', '--add', '--cacheinfo', `100644,${g('rev-parse', `${head.head}:docs/x.md`)},docs/x.md`);
  const docsOnly = g('commit-tree', g('write-tree'), '-p', head.mergeBase, '-m', 'docs only');
  g('read-tree', head.head);
  g('replace', head.head, docsOnly);
  const [local, hosted] = both(t, head);
  assert.equal(local.appFacing, '1', `replaced head: ${local.stderr}`);
  assert.equal(hosted.appFacing, 'yes', `replaced head: ${hosted.stderr}`);
  // A replacement for the rules blob that narrows the rules to project.yml.
  const rules = pair(t, { change: ({ write: w }) => w('App/x.swift') });
  const r = (...args) => spawnSync('git', ['-C', rules.dir, ...args], { encoding: 'utf8', env: gitEnv, input: narrowedRules }).stdout.trim();
  r('replace', r('rev-parse', `${rules.mergeBase}:${RULES_PATH}`), r('hash-object', '-w', '--stdin'));
  const [l2, h2] = both(t, rules);
  assert.equal(l2.appFacing, '1', `replaced rules: ${l2.stderr}`);
  assert.equal(h2.appFacing, 'yes', `replaced rules: ${h2.stderr}`);
});

// diff.relative only shortens the list from a subdirectory. owner-gates refuses a path that is not a worktree root
// (worktree-preconditions.sh); called directly from a subdirectory, the committed rules are not found there either, so the
// decision is Uncertain and the App tests run. This passed before fix1 too: it guards the "harmless" row of the sweep.
test('i1206 fix1 WI-1 diff.relative from a subdirectory worktree path does not drop App paths', t => {
  const p = pair(t, { change: ({ git, write: w }) => { git('config', 'diff.relative', 'true'); w('App/x.swift'); w('docs/x.md'); } });
  const cwd = path.join(p.dir, 'docs');
  const [local, hosted] = both(t, p, { cwd });
  assert.equal(local.appFacing, '1', `select: ${local.stderr}`);
  assert.match(local.stderr, /^app-facing-reason=Uncertain App-facing policy: /m);
  assert.equal(hosted.appFacing, 'yes', `pre-audit: ${hosted.stderr}`);
});

test('i1206 fix1 WI-1 a caller GIT_DIR does not change which repository the selector and the decision read', t => {
  const p = pair(t, { change: write('docs/x.md') });
  const listed = spawnSync('git', ['-C', p.dir, ...DIFF_NAME_ARGS, p.mergeBase, p.head], { env: gitEnv }).stdout;
  const env = { ...gitEnv, GIT_DIR: path.join(p.dir, 'no-such-git-dir') };
  const local = select(t, p, { diff: listed, env });
  assert.equal(local.status, 0, local.stderr);
  assert.equal(local.appFacing, '0');
  assert.match(local.stderr, /^app-facing-reason=No App-facing path matched$/m);
});

test('i1206 fix1 WI-1 owner-gates: a hidden gitlink under App/ never takes the skip branch', t => {
  const head = ({ git }) => git('update-index', '--add', '--cacheinfo', `160000,${PLUGIN},App/Plugin`);
  for (const [label, options] of [
    ['GIT_CONFIG_* ignore all', { env: { GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'diff.ignoreSubmodules', GIT_CONFIG_VALUE_0: 'all' } }],
    ['repository config', { head: ops => { ops.git('config', 'diff.ignoreSubmodules', 'all'); head(ops); } }],
    ['committed .gitmodules', { head: ops => { ops.place('.gitmodules', gitmodules); ops.git('add', '--', '.gitmodules'); head(ops); } }],
  ]) for (const diff of ['docs/x.md', '']) {
    const f = fixture(t, 'pass', 2, true, { realDiff: true, diff, head, ...options });
    const name = `${label} diff=${JSON.stringify(diff)}`;
    assert.equal(f.result.status, 0, `${name}: ${mask(f.result.stderr + f.summary)}`);
    assert.equal(appTestsRan(f), true, `${name}: ${mask(f.summary)}`);
    assert.doesNotMatch(f.summary, /^apptests=skip/m, name);
    assert.match(f.summary, /^app-facing-reason=App-facing path matched/m, name);
  }
});

test('i1206 fix1 WI-1 owner-gates: a caller Git variable that changes the shell list is a refusal, not a skip', t => {
  const order = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-order-')), 'order');
  fs.writeFileSync(order, 'docs/*\n');
  t.after(() => fs.rmSync(path.dirname(order), { recursive: true, force: true }));
  const f = fixture(t, 'pass', 2, true, { realDiff: true, diff: 'docs/x.md',
    head: ({ place, git }) => { place('App/x.swift', 'x\n'); git('add', '--', 'App/x.swift'); },
    env: { GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'diff.orderFile', GIT_CONFIG_VALUE_0: order } });
  assert.equal(f.result.status, 2, mask(f.result.stderr + f.summary));
  assert.match(f.summary, /^owner-gates: refused: cannot classify gated diff: .*the diff list is not the pinned range/m);
  assert.doesNotMatch(f.summary, /^apptests=skip/m);
  assert.doesNotMatch(f.summary, /^DONE$/m);
});

// #1206 fix1 M1: a CLI started through a symlinked path must run, not exit 0 with no output. The linked tree keeps the
// relative imports (../../mado-verify/…) valid when Node keeps the link as the main path (--preserve-symlinks-main).
test('i1206 fix1 WI-2 both CLIs run through a symlinked directory, with and without --preserve-symlinks-main', t => {
  const tree = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-link-'));
  t.after(() => fs.rmSync(tree, { recursive: true, force: true }));
  fs.mkdirSync(path.join(tree, '.agents/skills/mado-delegator'), { recursive: true });
  fs.symlinkSync(path.join(root, '.agents/skills/mado-delegator/scripts'), path.join(tree, '.agents/skills/mado-delegator/scripts'));
  fs.symlinkSync(path.join(root, '.agents/skills/mado-verify'), path.join(tree, '.agents/skills/mado-verify'));
  fs.symlinkSync(path.join(root, 'scripts'), path.join(tree, 'scripts'));
  const linked = name => path.join(tree, '.agents/skills/mado-delegator/scripts', name);
  for (const [file, bit, word] of [['docs/x.md', '0', 'no'], ['App/x.swift', '1', 'yes']]) {
    const p = pair(t, { change: write(file) });
    for (const nodeOptions of ['', '--preserve-symlinks-main']) {
      const env = { ...gitEnv, NODE_OPTIONS: nodeOptions };
      const label = `${file} NODE_OPTIONS=${JSON.stringify(nodeOptions)}`;
      const local = select(t, p, { env, tool: linked('owner-gates-tools.mjs') });
      assert.equal(local.status, 0, `${label} select: ${local.stderr}`);
      assert.match(local.stdout, SHAPE, `${label}: select printed its selection`);
      assert.equal(local.appFacing, bit, label);
      const hosted = preaudit(p, linked('hosted-preaudit.mjs'), { env });
      assert.equal(hosted.status, 0, `${label} pre-audit: ${hosted.stderr}`);
      assert.equal(hosted.appFacing, word, `${label}: the pre-audit printed its line (${JSON.stringify(hosted.stdout)})`);
    }
  }
});

// #1206 fix2 F1: the range itself. A is origin/main, B adds App/x.swift, C adds docs/x.md. A replace ref (A → a synthetic
// commit whose parent is B) or a graft (A's parent is B) moves merge-base(A, C) to B, past the App commit.
const rangeCli = path.join(root, '.agents/skills/mado-verify/scripts/verification-range.mjs');
const RANGE_MOVES = {
  'replace ref': ({ git, a, b }) => git('replace', a, git('commit-tree', git('rev-parse', `${a}^{tree}`), '-p', b, '-m', 'synthetic A')),
  'graft': ({ graft, a, b }) => graft(`${a} ${b}\n`),
};
function movedRange(t, kind) {
  let b;
  const p = pair(t, { change: ({ git, write: w }) => { w('App/x.swift'); git('commit', '-q', '-m', 'B: App'); b = git('rev-parse', 'HEAD'); w('docs/x.md'); } });
  const git = (...args) => spawnSync('git', ['-C', p.dir, ...args], { encoding: 'utf8', env: gitEnv }).stdout.trim();
  const graft = text => { fs.mkdirSync(path.join(p.dir, '.git/info'), { recursive: true }); fs.writeFileSync(path.join(p.dir, '.git/info/grafts'), text); };
  RANGE_MOVES[kind]({ git, graft, a: p.mergeBase, b });
  return { ...p, b };
}
const range = (args, env = gitEnv, cli = rangeCli) => {
  const r = spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', env });
  return { status: r.status, stdout: r.stdout, stderr: mask(r.stderr) };
};

test('i1206 fix2 WI-1 verification-range resolves and validates the real merge-base under a replace ref or a graft', t => {
  for (const kind of Object.keys(RANGE_MOVES)) {
    const p = movedRange(t, kind);
    const resolved = range(['resolve', '--worktree', p.dir, '--head', p.head]);
    assert.equal(resolved.status, 0, `${kind}: ${resolved.stderr}`);
    assert.equal(JSON.parse(resolved.stdout).mergeBase, p.mergeBase, `${kind}: merge-base is A, not B`);
    const moved = range(['validate', '--worktree', p.dir, '--head', p.head, '--main-tip', p.mergeBase, '--merge-base', p.b]);
    assert.notEqual(moved.status, 0, `${kind}: B is not merge-base(A, C)`);
  }
});

test('i1206 fix2 WI-1 pre-audit never prints app-facing=no when A..C has an App commit, whatever base it is given', t => {
  for (const kind of Object.keys(RANGE_MOVES)) {
    const p = movedRange(t, kind);
    for (const base of [p.mergeBase, p.b]) for (const mainTip of [null, p.mergeBase]) {
      const label = `${kind} base=${base === p.b ? 'B' : 'A'} main-tip=${mainTip ? 'A' : 'none'}`;
      const r = spawnSync(process.execPath, [preauditScript, 'app-facing', '--worktree', p.dir, '--base', base, '--head', p.head,
        ...(mainTip ? ['--main-tip', mainTip] : [])], { encoding: 'utf8', env: gitEnv });
      assert.doesNotMatch(r.stdout, /app-facing=no/, label);
      if (base === p.mergeBase) assert.equal(r.stdout, 'app-facing=yes\n', `${label}: ${mask(r.stderr)}`);
    }
  }
});

test('i1206 fix2 WI-1 owner-gates: a replace ref or a graft on the main snapshot never takes the skip branch', t => {
  for (const kind of Object.keys(RANGE_MOVES)) {
    const f = fixture(t, 'pass', 2, true, { realRange: true, realDiff: true, diff: '', head: ({ git, place }) => {
      place('App/x.swift', 'x\n'); git('add', '--', 'App/x.swift'); git('commit', '-q', '-m', 'B: App');
      const a = git('rev-parse', 'refs/remotes/origin/main'), b = git('rev-parse', 'HEAD');
      RANGE_MOVES[kind]({ git, graft: text => place('.git/info/grafts', text), a, b });
      place('docs/x.md', 'x\n'); git('add', '--', 'docs/x.md');
    } });
    assert.equal(f.result.status, 0, `${kind}: ${mask(f.result.stderr + f.summary)}`);
    assert.equal(appTestsRan(f), true, `${kind}: ${mask(f.summary)}`);
    assert.doesNotMatch(f.summary, /^apptests=skip/m, kind);
    assert.match(f.summary, /^app-facing-reason=App-facing path matched/m, kind);
  }
});

test('i1206 fix2 WI-1 an inherited GIT_DIR for another repository does not change the resolved range', t => {
  const p = pair(t, { change: write('App/x.swift') });
  const other = pair(t, { change: write('docs/y.md') });
  const clean = range(['resolve', '--worktree', p.dir, '--head', p.head]);
  assert.equal(clean.status, 0, clean.stderr);
  const env = { ...gitEnv, GIT_DIR: path.join(other.dir, '.git') };
  const inherited = range(['resolve', '--worktree', p.dir, '--head', p.head], env);
  assert.equal(inherited.status, 0, inherited.stderr);
  assert.equal(inherited.stdout, clean.stdout);
  assert.equal(preaudit(p, preauditScript, { env }).appFacing, 'yes');
});

// #1206 fix2 item 4: verification-range.mjs has the same entry check as the other two CLIs.
test('i1206 fix2 WI-2 verification-range prints its range through a symlinked directory, with and without --preserve-symlinks-main', t => {
  const tree = fs.mkdtempSync(path.join(os.tmpdir(), 'app-facing-range-link-'));
  t.after(() => fs.rmSync(tree, { recursive: true, force: true }));
  fs.mkdirSync(path.join(tree, '.agents/skills'), { recursive: true });
  fs.symlinkSync(path.join(root, '.agents/skills/mado-verify'), path.join(tree, '.agents/skills/mado-verify'));
  const linked = path.join(tree, '.agents/skills/mado-verify/scripts/verification-range.mjs');
  const p = pair(t, { change: write('docs/x.md') });
  for (const nodeOptions of ['', '--preserve-symlinks-main']) {
    const r = range(['resolve', '--worktree', p.dir, '--head', p.head], { ...gitEnv, NODE_OPTIONS: nodeOptions }, linked);
    assert.equal(r.status, 0, `NODE_OPTIONS=${JSON.stringify(nodeOptions)}: ${r.stderr}`);
    assert.deepEqual(JSON.parse(r.stdout || 'null'), { mainTip: p.mergeBase, mergeBase: p.mergeBase, head: p.head, base: p.mergeBase },
      `NODE_OPTIONS=${JSON.stringify(nodeOptions)}: the range is printed`);
  }
});

import test, { before } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { resolveFixtureRoot } from './fixture-root.mjs';

// #1159: one fixture root per file, outside /tmp and the checkout, checked once here; fixtures go under it.
let fixtureRoot;
before(() => { fixtureRoot = resolveFixtureRoot().root; });

// #1005 WI-1, fix round 1: agy-auditor is a persistent interactive pane (owner, 2026-12-03), started once with a
// session `--settings` file filled from this template by start-agy-auditor.sh. A persistent session cannot carry per-round
// file rules, so the list names two folders of the agy dir: every round's inputs live under ROUNDS_DIR (read only) and
// every final report under REPORTS_DIR (write). Interactive agy PROMPTS on any action without a rule and waits there (the
// highlighted answer is "Yes"), so everything the auditor must never do is denied outright: deny > ask > allow, and a deny
// blocks at once without a prompt (agy docs, probed 2026-12-03). Writes to the round inputs and to the pane's own workspace
// are denied too. agentMode "" and toolPermission request-review keep agy out of its default auto mode, where an allow
// list restricts nothing. agy matches rules against real paths, so the helper fills them with real paths.
const here = path.dirname(fileURLToPath(import.meta.url));
const skill = path.resolve(here, '..');
const repo = path.resolve(skill, '../../..');
const templatePath = path.join(skill, 'references', 'agy-auditor-permissions.json');
const load = () => JSON.parse(fs.readFileSync(templatePath, 'utf8'));
// The flag is built from two parts so this file never carries it.
const SKIP_FLAG = '--dangerously-' + 'skip-permissions';

const EXPECTED_ALLOW = ['read_file({{ROUNDS_DIR}})', 'write_file({{REPORTS_DIR}})'];
// fix2 (opus M1): writes are also denied to the roots that never hold a report: the worktrees parent (every task
// worktree), the main checkout, the delegator's dispatch records and the settings file itself.
const DENY_ROOTS = ['WORKTREES_DIR', 'MAIN_CHECKOUT', 'DELEGATOR_DIR', 'SETTINGS'];
const EXPECTED_DENY = ['command(*)', 'read_url(*)', 'execute_url(*)', 'download_url(*)', 'mcp(*)',
  'write_file({{ROUNDS_DIR}})', 'write_file({{WORKSPACE}})', ...DENY_ROOTS.map(r => `write_file({{${r}}})`)];
const PLACEHOLDERS = ['ROUNDS_DIR', 'REPORTS_DIR', 'WORKSPACE', ...DENY_ROOTS];
const DENY_ALL = ['command', 'read_url', 'execute_url', 'download_url', 'mcp'];

// The one scanner the cases below use: returns every reason the settings object is not the narrow session list.
function scan(settings) {
  const findings = [];
  if (!Object.hasOwn(settings, 'agentMode') || settings.agentMode !== '') findings.push(`agentMode is ${JSON.stringify(settings.agentMode)}, not ""`);
  if (settings.toolPermission !== 'request-review') findings.push(`toolPermission is ${JSON.stringify(settings.toolPermission)}`);
  for (const key of Object.keys(settings)) {
    if (!['$comment', 'agentMode', 'toolPermission', 'permissions'].includes(key)) findings.push(`extra top-level key ${key}`);
  }
  const perms = settings.permissions ?? {};
  for (const key of Object.keys(perms)) if (!['allow', 'ask', 'deny'].includes(key)) findings.push(`extra permissions key ${key}`);
  if ((perms.ask ?? []).length) findings.push('ask is not empty');
  for (const entry of perms.allow ?? []) {
    const m = /^(read_file|write_file)\((.*)\)$/.exec(entry);
    if (!m) { findings.push(`allow: not a file rule ${entry}`); continue; }
    if (!/^\{\{[A-Z_]+\}\}$/.test(m[2])) findings.push(`allow: concrete path or wildcard ${entry}`);
    if (m[1] === 'write_file' && m[2] !== '{{REPORTS_DIR}}') findings.push(`allow: write rule other than the reports folder ${entry}`);
    if (m[1] === 'read_file' && m[2] !== '{{ROUNDS_DIR}}') findings.push(`allow: read rule other than the rounds folder ${entry}`);
  }
  for (const action of DENY_ALL) {
    if (!(perms.deny ?? []).includes(`${action}(*)`)) findings.push(`deny lacks ${action}(*)`);
  }
  for (const target of ['{{ROUNDS_DIR}}', '{{WORKSPACE}}', ...DENY_ROOTS.map(r => `{{${r}}}`)]) {
    if (!(perms.deny ?? []).includes(`write_file(${target})`)) findings.push(`deny lacks write_file(${target})`);
  }
  for (const entry of perms.deny ?? []) {
    if (/^read_file\(/.test(entry)) findings.push(`deny: a read deny also denies writes and reads of ${entry}`);
    if (entry === 'write_file({{REPORTS_DIR}})') findings.push('deny: the reports folder write is denied');
  }
  const allow = perms.allow ?? [];
  if (allow.filter(e => e.startsWith('write_file(')).length !== 1) findings.push('allow must hold exactly one write_file rule');
  for (const [key, value] of Object.entries(settings)) {
    if (key !== '$comment' && ['auto', 'always-proceed', 'turbo'].includes(value)) findings.push(`${key} is ${value}`);
  }
  return findings;
}

test('#1005 fix1 the allow list is exactly the rounds folder read and the reports folder write', () => {
  const allow = load().permissions.allow;
  assert.deepEqual(allow, EXPECTED_ALLOW);
});

test('#1005 fix1 deny blocks every command, URL, download and MCP call, and writes to the inputs and the workspace', () => {
  const perms = load().permissions;
  assert.deepEqual(perms.deny, EXPECTED_DENY);
  assert.deepEqual(perms.ask ?? [], [], 'ask must be absent or []');
  const writes = ['allow', 'ask'].flatMap(l => perms[l] ?? []).filter(e => e.startsWith('write_file('));
  assert.deepEqual(writes, ['write_file({{REPORTS_DIR}})']);
});

test('#1005 fix2 only the named placeholders, never a concrete path, /tmp or ~', () => {
  const settings = load();
  assert.deepEqual(scan(settings), []);
  const used = new Set(JSON.stringify(settings.permissions).match(/\{\{[A-Z_]+\}\}/g).map(p => p.slice(2, -2)));
  assert.deepEqual([...used].sort(), [...PLACEHOLDERS].sort());
  assert.doesNotMatch(JSON.stringify(settings.permissions), /\/tmp|~|\/Users\//);
});

test('#1005 WI-1 agentMode is present and "", toolPermission is request-review, nothing else at the top level', () => {
  const settings = load();
  assert.ok(Object.hasOwn(settings, 'agentMode'), 'an absent agentMode falls back to auto');
  assert.equal(settings.agentMode, '');
  assert.equal(settings.toolPermission, 'request-review');
  for (const key of Object.keys(settings)) assert.ok(['$comment', 'agentMode', 'toolPermission', 'permissions'].includes(key), key);
  for (const key of Object.keys(settings.permissions)) assert.ok(['allow', 'ask', 'deny'].includes(key), key);
  const values = JSON.stringify({ ...settings, $comment: undefined });
  assert.doesNotMatch(values, /"(auto|always-proceed|turbo)"/);
});

test('#1005 fix1 the $comment says real paths, deny before prompt, and who fills it', () => {
  const comment = load().$comment;
  assert.equal(typeof comment, 'string');
  assert.match(comment, /start-agy-auditor\.sh/);
  assert.match(comment, /real path/i);
  assert.match(comment, /prompt/i);
  for (const p of PLACEHOLDERS) assert.match(comment, new RegExp(p));
});

test('#1005 WI-1 the scanner flags every single forbidden mutation of the template', () => {
  const clean = load();
  assert.deepEqual(scan(clean), []);
  const mutations = {
    commandAllow: s => s.permissions.allow.push('command(git log)'),
    noCommandDeny: s => { s.permissions.deny = s.permissions.deny.filter(e => e !== 'command(*)'); },
    noMcpDeny: s => { s.permissions.deny = s.permissions.deny.filter(e => e !== 'mcp(*)'); },
    noDownloadDeny: s => { s.permissions.deny = s.permissions.deny.filter(e => e !== 'download_url(*)'); },
    noWorkspaceWriteDeny: s => { s.permissions.deny = s.permissions.deny.filter(e => e !== 'write_file({{WORKSPACE}})'); },
    noRoundsWriteDeny: s => { s.permissions.deny = s.permissions.deny.filter(e => e !== 'write_file({{ROUNDS_DIR}})'); },
    ...Object.fromEntries(DENY_ROOTS.map(r => [`no${r}WriteDeny`, s => { s.permissions.deny = s.permissions.deny.filter(e => e !== `write_file({{${r}}})`); }])),
    writeRounds: s => s.permissions.allow.push('write_file({{ROUNDS_DIR}})'),
    readEverything: s => s.permissions.allow.push('read_file(*)'),
    concretePath: s => s.permissions.allow.push('read_file(/Users/x/picsee-wt)'),
    noReportWrite: s => { s.permissions.allow = s.permissions.allow.filter(e => !e.startsWith('write_file(')); },
    denyReports: s => s.permissions.deny.push('write_file({{REPORTS_DIR}})'),
    readDeny: s => s.permissions.deny.push('read_file({{WORKSPACE}})'),
    noAgentMode: s => { delete s.agentMode; },
    alwaysProceed: s => { s.toolPermission = 'always-proceed'; },
    askTmp: s => { s.permissions.ask = ['read_file(/tmp/x)']; },
    readUrlAllow: s => s.permissions.allow.push('read_url(github.com)'),
    autoMode: s => { s.agentMode = 'auto'; },
  };
  for (const [name, mutate] of Object.entries(mutations)) {
    const copy = structuredClone(clean);
    mutate(copy);
    assert.ok(scan(copy).length > 0, `${name} was not flagged`);
  }
});

// The flag is absent from every file #1005 adds (any path under the skill with `agy` in its name) and from every code
// or template file it changes. Two docs already name it for Claude panes (claude-driven-ai-providers.md, guide.md):
// they may not gain one. No tracked line that mentions agy carries it.
function walk(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap(d => {
    const p = path.join(dir, d.name);
    return d.isDirectory() ? (d.name === 'node_modules' || d.name === '__pycache__' ? [] : walk(p)) : [p];
  });
}
const count = (text, needle) => text.split(needle).length - 1;
function flagHits(files, flag = SKIP_FLAG) {
  const hits = [];
  for (const file of files) {
    fs.readFileSync(file, 'utf8').split('\n').forEach((line, i) => { if (line.includes(flag)) hits.push(`${path.relative(repo, file)}:${i + 1}`); });
  }
  return hits;
}
function agyLineHits(lines, flag = SKIP_FLAG) {
  return lines.filter(l => /\bagy\b|agy-/.test(l) && l.includes(flag));
}

test('#1005 WI-1 the skip-permissions flag appears in no file #1005 owns and on no line that mentions agy', () => {
  const owned = walk(skill).filter(f => /agy/.test(path.relative(skill, f)));
  assert.ok(owned.includes(templatePath), 'the permission template is among the owned files');
  const changed = ['scripts/poll-report.py', 'scripts/listen-notify.py', 'SKILL.md', 'references/templates/confirm-and-fix-templates.md',
    'references/templates/audit-request-template.md', 'references/templates/audit-brief.md'].map(f => path.join(skill, f));
  changed.push(path.join(repo, '.claude/tdd-guardian/config.json'));
  for (const f of changed) assert.ok(fs.existsSync(f), `listed file ${f} exists`);
  assert.deepEqual(flagHits([...owned, ...changed]), []);
  const baseline = { 'docs/agents/claude-driven-ai-providers.md': 3, '.agents/skills/mado-delegator/references/guide.md': 1 };
  for (const [file, max] of Object.entries(baseline)) {
    const n = count(fs.readFileSync(path.join(repo, file), 'utf8'), SKIP_FLAG);
    assert.ok(n <= max, `${file} names the flag ${n} times (baseline ${max})`);
  }
  const grep = spawnSync('git', ['grep', '-n', '-I', '-e', 'agy', '--', '.'], { cwd: repo, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  assert.ok(grep.status === 0 || grep.status === 1, grep.stderr);
  assert.deepEqual(agyLineHits(grep.stdout.split('\n')), []);
});

test('#1005 WI-1 the flag scanner finds an injected flag in an owned file and on an agy line', t => {
  const dir = fs.mkdtempSync(path.join(fixtureRoot, 'mado-i1005-flag-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const copy = path.join(dir, 'agy-audit-run.sh');
  fs.writeFileSync(copy, `#!/bin/bash\nagy -p x ${SKIP_FLAG}\n`);
  assert.equal(flagHits([copy]).length, 1);
  assert.equal(agyLineHits([`docs/x.md:3:run agy with ${SKIP_FLAG}`, `docs/x.md:4:claude ${SKIP_FLAG}`]).length, 1);
});

// ---------------------------------------------------------------------------------------------------------------
// #1005 fix1: start-agy-auditor.sh fills the template once and starts the persistent agy-auditor pane with it.
const starter = path.join(here, 'start-agy-auditor.sh');
const fakeHerdr = path.join(here, 'fixtures', 'dispatch-agy-audit', 'fake-herdr-pane.cjs');
const START_PANE = 'w1:pF';
const env0 = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('MADO_')));

function startScenario(t, { agent = null, scenario = {}, linkMado = false } = {}) {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(fixtureRoot, 'mado-i1005-start-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.symlinkSync(fakeHerdr, path.join(bin, 'herdr'));
  const home = path.join(dir, 'home');
  fs.mkdirSync(home);
  const realMado = path.join(dir, 'real-state');
  fs.mkdirSync(path.join(realMado, 'herdr', 'agy-auditor'), { recursive: true });
  if (linkMado) fs.symlinkSync(realMado, path.join(home, '.mado'));
  const agyDir = path.join(realMado, 'herdr', 'agy-auditor');
  const ws = path.join(dir, 'picsee-wt', 'agy-auditor');
  fs.mkdirSync(ws, { recursive: true });
  const statePath = path.join(dir, 'herdr-state.json');
  const seed = { calls: [], scenario, panes: { [START_PANE]: { cwd: ws, agent, argv: agent ? ['agy'] : ['-zsh'], mode: '', input: '', conversation: [] },
    'w1:p6': { cwd: dir, agent: { agent: 'claude', name: 'opus-auditor', status: 'idle' }, argv: ['claude'] } } };
  fs.writeFileSync(statePath, JSON.stringify(seed));
  const env = { ...env0, HOME: home, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_AGY_STATE: statePath };
  const run = (argv, extra = {}) => spawnSync('/bin/bash', [starter, ...argv], { env: { ...env, ...extra }, encoding: 'utf8', timeout: 30000 });
  const state = () => JSON.parse(fs.readFileSync(statePath, 'utf8'));
  const changing = () => state().calls.filter(c => !['agent list', 'agent get', 'pane get', 'pane read', 'pane process-info'].includes(c.argv.slice(0, 2).join(' ')));
  return { dir, home, agyDir, ws, run, state, changing, settingsPath: path.join(agyDir, 'agy-auditor-settings.json') };
}
const startOut = r => `exit ${r.status}\n--- stdout\n${r.stdout}--- stderr\n${r.stderr}`;
function expectedSettings(agyDir, ws, main = ws) {
  const fill = s => s.replaceAll('{{ROUNDS_DIR}}', path.join(agyDir, 'rounds')).replaceAll('{{REPORTS_DIR}}', path.join(agyDir, 'reports'))
    .replaceAll('{{WORKSPACE}}', ws).replaceAll('{{WORKTREES_DIR}}', path.dirname(ws)).replaceAll('{{MAIN_CHECKOUT}}', main)
    .replaceAll('{{DELEGATOR_DIR}}', path.join(path.dirname(agyDir), 'delegator'))
    .replaceAll('{{SETTINGS}}', path.join(agyDir, 'agy-auditor-settings.json'));
  const t = load();
  return { agentMode: t.agentMode, toolPermission: t.toolPermission,
    permissions: Object.fromEntries(Object.entries(t.permissions).map(([k, v]) => [k, v.map(fill)])) };
}

test('#1005 fix1 S1 start-agy-auditor.sh writes the filled session settings and starts agy-auditor with them', t => {
  const s = startScenario(t);
  const r = s.run([START_PANE, '--agy-dir', s.agyDir]);
  assert.equal(r.status, 0, startOut(r));
  const settings = JSON.parse(fs.readFileSync(s.settingsPath, 'utf8'));
  assert.deepEqual(settings, expectedSettings(s.agyDir, s.ws));
  assert.deepEqual(scan({ ...load(), $comment: undefined, permissions: load().permissions }), []);
  for (const sub of ['rounds', 'reports']) assert.ok(fs.statSync(path.join(s.agyDir, sub)).isDirectory(), `${sub}/ created`);
  const starts = s.changing().filter(c => c.argv[0] === 'agent' && c.argv[1] === 'start');
  assert.equal(starts.length, 1, startOut(r));
  assert.deepEqual(starts[0].argv, ['agent', 'start', 'agy-auditor', '--kind', 'agy', '--pane', START_PANE, '--timeout', '120000', '--',
    '--model', 'gemini-4-neon-medium', '--effort', 'medium', '--settings', s.settingsPath]);
  assert.deepEqual(r.stdout.trim().split('\n'), [`started agy-auditor on ${START_PANE}: settings ${s.settingsPath}`,
    `argv: agy --model gemini-4-neon-medium --effort medium --settings ${s.settingsPath}`]);
  assert.ok(!JSON.stringify(s.state()).includes(SKIP_FLAG));
});

test('#1005 fix1 S2 the default agy dir is realpath(HOME/.mado)/herdr/agy-auditor and every rule path is real', t => {
  const s = startScenario(t, { linkMado: true });
  const r = s.run([START_PANE]);
  assert.equal(r.status, 0, startOut(r));
  const settings = JSON.parse(fs.readFileSync(s.settingsPath, 'utf8'));
  assert.deepEqual(settings, expectedSettings(s.agyDir, s.ws));
  assert.ok(!JSON.stringify(settings).includes(path.join(s.home, '.mado')), 'a symlinked path would never match: agy compares real paths');
});

test('#1005 fix1 S3 model and effort overrides; the skip-permissions flag never reaches agy', t => {
  const s = startScenario(t);
  const r = s.run([START_PANE, '--agy-dir', s.agyDir], { MADO_AGY_MODEL: 'gemini-4-carbon', MADO_AGY_EFFORT: 'high' });
  assert.equal(r.status, 0, startOut(r));
  const argv = s.state().panes[START_PANE].argv;
  assert.deepEqual(argv, ['agy', '--model', 'gemini-4-carbon', '--effort', 'high', '--settings', s.settingsPath]);
  assert.ok(!argv.includes(SKIP_FLAG));
  const bad = s.run([START_PANE, '--agy-dir', s.agyDir], { MADO_AGY_MODEL: `x ${SKIP_FLAG}` });
  assert.equal(bad.status, 2, startOut(bad));
});

const START_REFUSALS = [
  { name: 'an agent already runs on the pane', prep: () => ({ agent: { agent: 'agy', name: 'agy-auditor', status: 'idle' } }), reason: /already runs agy.*shell prompt/ },
  { name: 'pane id without wN:pX', argv: s => ['p7', '--agy-dir', s.agyDir], reason: /usage/ },
  { name: 'agy dir under /tmp', argv: () => [START_PANE, '--agy-dir', '/tmp'], reason: /under \/tmp/ },
  { name: 'agy dir relative', argv: () => [START_PANE, '--agy-dir', 'agy'], reason: /absolute/ },
  { name: 'agy dir inside the pane workspace', argv: s => { const d = path.join(s.ws, 'agy'); fs.mkdirSync(d); return [START_PANE, '--agy-dir', d]; }, reason: /workspace/ },
  { name: 'fix2 agy dir inside the worktrees parent (its write deny would cover the reports)',
    argv: s => { const d = path.join(path.dirname(s.ws), 'agy-state'); fs.mkdirSync(d); return [START_PANE, '--agy-dir', d]; }, reason: /worktrees|deny/ },
  { name: 'herdr agent list fails', prep: () => ({ scenario: { listFails: true } }), reason: /agent list/ },
];
for (const row of START_REFUSALS) {
  test(`#1005 fix1 S4 refused, nothing written or started: ${row.name}`, t => {
    const s = startScenario(t, row.prep ? row.prep() : {});
    const argv = row.argv ? row.argv(s) : [START_PANE, '--agy-dir', s.agyDir];
    const before = fs.readdirSync(s.agyDir);
    const r = s.run(argv);
    assert.equal(r.status, 2, startOut(r));
    assert.match(r.stderr, row.reason, startOut(r));
    assert.deepEqual(s.changing(), [], 'no state-changing herdr call');
    assert.deepEqual(fs.readdirSync(s.agyDir), before, 'nothing written');
  });
}

test('#1005 fix1 S5 agent start failing is NOT STARTED (exit 1), the settings stay for the retry', t => {
  const s = startScenario(t, { scenario: { startFails: true } });
  const r = s.run([START_PANE, '--agy-dir', s.agyDir]);
  assert.equal(r.status, 1, startOut(r));
  assert.match(r.stderr, /^NOT STARTED agy-auditor on w1:pF: herdr agent start failed/m);
  assert.ok(fs.existsSync(s.settingsPath));
});

// fix2 (opus M1): the $comment no longer claims that everything forbidden is denied; it names the ask with Yes highlighted.
test('#1005 fix2 the $comment is honest about what is denied and what still asks', () => {
  const comment = load().$comment;
  assert.doesNotMatch(comment, /everything[^.]*(is )?in deny/i);
  assert.match(comment, /Yes/);
  assert.match(comment, /ask/i);
  for (const r of DENY_ROOTS) assert.match(comment, new RegExp(r));
});

// fix2 (opus M1): a pane workspace that is a linked git worktree gets its main checkout's real path as MAIN_CHECKOUT.
test('#1005 fix2 S6 MAIN_CHECKOUT is the main checkout of a linked-worktree workspace (real path)', t => {
  const s = startScenario(t);
  const main = path.join(s.dir, 'main-checkout');
  const g = (cwd, ...a) => {
    const r = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', ...a], { cwd, encoding: 'utf8',
      env: { ...Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_'))), GIT_AUTHOR_NAME: 't',
        GIT_AUTHOR_EMAIL: 't@example.invalid', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@example.invalid' } });
    assert.equal(r.status, 0, r.stderr);
  };
  fs.mkdirSync(main);
  g(main, 'init', '-q', '-b', 'main');
  fs.writeFileSync(path.join(main, 'x'), 'x\n');
  g(main, 'add', 'x');
  g(main, 'commit', '-q', '-m', 'x');
  fs.rmdirSync(s.ws);
  g(main, 'worktree', 'add', '-q', '--detach', s.ws);
  const r = s.run([START_PANE, '--agy-dir', s.agyDir]);
  assert.equal(r.status, 0, startOut(r));
  const settings = JSON.parse(fs.readFileSync(s.settingsPath, 'utf8'));
  assert.deepEqual(settings, expectedSettings(s.agyDir, s.ws, fs.realpathSync(main)));
});

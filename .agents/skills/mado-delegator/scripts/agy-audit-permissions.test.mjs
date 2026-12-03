import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// #1005 WI-1: the agy-auditor runs headless with a per-session `--settings` file filled from this template. agy 1.5.23
// starts in `auto` mode, where an allow list restricts nothing (i1005 investigation); with `agentMode: ""` and
// `toolPermission: "request-review"` every action without an allow rule is auto-denied in headless mode. `deny` rules
// do not hold for arguments (`git diff --output=<file>` slipped past them), so the agy-auditor gets no shell command at
// all: read_file on the round's inputs and write_file on its one report. The owner is told exactly this list.
const here = path.dirname(fileURLToPath(import.meta.url));
const skill = path.resolve(here, '..');
const repo = path.resolve(skill, '../../..');
const templatePath = path.join(skill, 'references', 'agy-auditor-permissions.json');
const load = () => JSON.parse(fs.readFileSync(templatePath, 'utf8'));
// The flag is built from two parts so this file never carries it.
const SKIP_FLAG = '--dangerously-' + 'skip-permissions';

const EXPECTED_ALLOW = ['read_file({{REQUEST}})', 'read_file({{AUDIT_REQUEST}})', 'read_file({{OPUS_AUDIT_REQUEST}})',
  'read_file({{GPT_REPORT}})', 'read_file({{OPUS_REPORT}})', 'read_file({{DIFF}})', 'write_file({{REPORT}})'];
const FORBIDDEN_ACTIONS = ['command(', 'read_url(', 'execute_url(', 'mcp(', 'unsandboxed'];

// The one scanner the cases below use: returns every reason the settings object is not the narrow read-only list.
function scan(settings) {
  const findings = [];
  if (!Object.hasOwn(settings, 'agentMode') || settings.agentMode !== '') findings.push(`agentMode is ${JSON.stringify(settings.agentMode)}, not ""`);
  if (settings.toolPermission !== 'request-review') findings.push(`toolPermission is ${JSON.stringify(settings.toolPermission)}`);
  for (const key of Object.keys(settings)) {
    if (!['$comment', 'agentMode', 'toolPermission', 'permissions'].includes(key)) findings.push(`extra top-level key ${key}`);
  }
  const perms = settings.permissions ?? {};
  for (const list of ['ask', 'deny']) if ((perms[list] ?? []).length) findings.push(`${list} is not empty`);
  for (const key of Object.keys(perms)) if (!['allow', 'ask', 'deny'].includes(key)) findings.push(`extra permissions key ${key}`);
  for (const list of ['allow', 'ask', 'deny']) {
    for (const entry of perms[list] ?? []) {
      if (FORBIDDEN_ACTIONS.some(a => entry.startsWith(a))) findings.push(`${list}: forbidden action ${entry}`);
      const m = /^(read_file|write_file)\((.*)\)$/.exec(entry);
      if (!m) { findings.push(`${list}: not a file rule ${entry}`); continue; }
      if (!/^\{\{[A-Z_]+\}\}$/.test(m[2]) || /[*~/]/.test(m[2])) findings.push(`${list}: concrete path or wildcard ${entry}`);
      if (m[1] === 'write_file' && m[2] !== '{{REPORT}}') findings.push(`${list}: write rule other than the report ${entry}`);
    }
  }
  const allow = perms.allow ?? [];
  if (allow.filter(e => e === 'write_file({{REPORT}})').length !== 1) findings.push('allow must hold exactly one write_file({{REPORT}})');
  for (const [key, value] of Object.entries(settings)) {
    if (key !== '$comment' && (value === 'auto' || value === 'always-proceed')) findings.push(`${key} is ${value}`);
  }
  return findings;
}

test('#1005 WI-1 the allow list is exactly the six input reads and the one report write', () => {
  const allow = load().permissions.allow;
  assert.deepEqual([...allow].sort(), [...EXPECTED_ALLOW].sort());
  assert.equal(allow.length, EXPECTED_ALLOW.length, 'no duplicate entries');
  assert.equal(allow.filter(e => e.startsWith('write_file(')).length, 1);
});

test('#1005 WI-1 ask and deny are empty: nothing outside allow grants a read or a write', () => {
  const perms = load().permissions;
  for (const list of ['ask', 'deny']) assert.deepEqual(perms[list] ?? [], [], `${list} must be absent or []`);
  const writes = ['allow', 'ask', 'deny'].flatMap(l => perms[l] ?? []).filter(e => e.startsWith('write_file('));
  assert.deepEqual(writes, ['write_file({{REPORT}})']);
});

test('#1005 WI-1 no command, URL, MCP or unsandboxed rule, no concrete path or wildcard, in any list', () => {
  const settings = load();
  assert.deepEqual(scan(settings), []);
  const offenders = [];
  for (const list of ['allow', 'ask', 'deny']) {
    for (const entry of settings.permissions[list] ?? []) {
      if (FORBIDDEN_ACTIONS.some(a => entry.startsWith(a)) || /\/tmp|[*~]/.test(entry)) offenders.push(`${list}: ${entry}`);
    }
  }
  assert.deepEqual(offenders, []);
});

test('#1005 WI-1 agentMode is present and "", toolPermission is request-review, nothing else at the top level', () => {
  const settings = load();
  assert.ok(Object.hasOwn(settings, 'agentMode'), 'an absent agentMode falls back to auto');
  assert.equal(settings.agentMode, '');
  assert.equal(settings.toolPermission, 'request-review');
  for (const key of Object.keys(settings)) assert.ok(['$comment', 'agentMode', 'toolPermission', 'permissions'].includes(key), key);
  for (const key of Object.keys(settings.permissions)) assert.ok(['allow', 'ask', 'deny'].includes(key), key);
  const values = JSON.stringify({ ...settings, $comment: undefined });
  assert.doesNotMatch(values, /"(auto|always-proceed)"/);
});

test('#1005 WI-1 the $comment documents when the opus audit request entry is dropped', () => {
  const comment = load().$comment;
  assert.equal(typeof comment, 'string');
  assert.match(comment, /OPUS_AUDIT_REQUEST/);
  assert.match(comment, /\bAUDIT_REQUEST\b/);
  assert.match(comment, /(drop|omit)/i);
});

test('#1005 WI-1 the scanner flags every single forbidden mutation of the template', () => {
  const clean = load();
  assert.deepEqual(scan(clean), []);
  const mutations = {
    command: s => s.permissions.allow.push('command(git log)'),
    writeDiff: s => s.permissions.allow.push('write_file({{DIFF}})'),
    noReportWrite: s => { s.permissions.allow = s.permissions.allow.filter(e => !e.startsWith('write_file(')); },
    noAgentMode: s => { delete s.agentMode; },
    alwaysProceed: s => { s.toolPermission = 'always-proceed'; },
    askTmp: s => { s.permissions.ask = ['read_file(/tmp/x)']; },
    readUrl: s => s.permissions.allow.push('read_url(github.com)'),
    autoMode: s => { s.agentMode = 'auto'; },
    askWorktreeWrite: s => { s.permissions.ask = ['write_file({{WORKTREE}})']; },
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
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1005-flag-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const copy = path.join(dir, 'agy-audit-run.sh');
  fs.writeFileSync(copy, `#!/bin/bash\nagy -p x ${SKIP_FLAG}\n`);
  assert.equal(flagHits([copy]).length, 1);
  assert.equal(agyLineHits([`docs/x.md:3:run agy with ${SKIP_FLAG}`, `docs/x.md:4:claude ${SKIP_FLAG}`]).length, 1);
});

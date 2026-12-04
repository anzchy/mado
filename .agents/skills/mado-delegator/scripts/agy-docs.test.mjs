// #1005 WI-6: the skill, templates and agent docs describe the three-stage audit (gpt + opus blind, agy-auditor
// synthesis, the delegator applies the final report) and no longer tell the delegator to merge two verdicts.
// fix1 (owner, 2026-12-03): agy-auditor is a persistent interactive pane (w1:pF), started with start-agy-auditor.sh;
// the round goes to it with /clear and a prompt, and its listener is the status poll `--poll report`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SK = join(HERE, '..');
const ROOT = join(SK, '..', '..', '..');
const SKIP_FLAG = '--dangerously-' + 'skip-permissions';

const FILES = {
  skill: join(SK, 'SKILL.md'),
  guide: join(SK, 'references', 'guide.md'),
  confirmFix: join(SK, 'references', 'templates', 'confirm-and-fix-templates.md'),
  auditRequest: join(SK, 'references', 'templates', 'audit-request-template.md'),
  auditBrief: join(SK, 'references', 'templates', 'audit-brief.md'),
  providers: join(ROOT, 'docs', 'agents', 'claude-driven-ai-providers.md'),
  dimensions: join(ROOT, 'docs', 'agents', 'audit-dimensions.md'),
};

const normalize = (text) => text.replace(/\s+/g, ' ');
const read = (key) => readFileSync(FILES[key], 'utf8');
const norm = (key) => normalize(read(key));

const PINNED = 'The delegator receives the final report and does not re-judge, merge or re-rank it';
const KEPT = "Both verdicts must be rebase-verify's exact `CODE` line";
const FORBIDDEN = [
  /merge both verdicts/i,
  /merged verdict/i,
  /merged audit/i,
  /dual audit, at most 2 rounds/i,
  /merges? (the two|both) verdicts/i,
];

function forbiddenHits(text) {
  const flat = normalize(text);
  return FORBIDDEN.filter((pattern) => pattern.test(flat)).map(String);
}

function occurrences(text, needle) {
  const flat = normalize(text);
  const target = normalize(needle);
  let count = 0;
  for (let at = flat.indexOf(target); at !== -1; at = flat.indexOf(target, at + 1)) count += 1;
  return count;
}

const REQUIRED = {
  skill: [PINNED, 'three stages', 'dispatch-audit.sh', 'dispatch-agy-audit.sh', '--check', 'retry once',
    'ask the owner', '`--poll report`', 'start-agy-auditor.sh', 'persistent', '/clear'],
  guide: [PINNED, 'three stages', 'dispatch-audit.sh', 'dispatch-agy-audit.sh', '--check', 'retry once',
    'ask the owner', '`--poll report`', 'start-agy-auditor.sh', 'persistent', '/clear', 'permission prompt'],
  confirmFix: ['findings come from the final agy report', 'a confirm round runs the same three stages',
    'dispatch-agy-audit.sh'],
  auditRequest: ['agy-auditor', 'dispatch-agy-audit.sh'],
  auditBrief: ['agy-auditor', 'dispatch-agy-audit.sh'],
  providers: ['agy-auditor', 'dispatch-agy-audit.sh', '三个阶段', '不再合并、不重新评级', 'start-agy-auditor.sh', 'w1:pF'],
  dimensions: ['agy-auditor', 'dispatch-agy-audit.sh', 'CONFIRMED', 'REFUTED', 'UNVERIFIABLE'],
};

test('W1: every owned doc carries its required sentences', () => {
  for (const [key, needles] of Object.entries(REQUIRED)) {
    const text = norm(key).toLowerCase();
    for (const needle of needles) {
      assert.ok(text.includes(normalize(needle).toLowerCase()), `${FILES[key]}: ${needle}`);
    }
  }
});

test('W2: forbidden merge wording is gone from every owned doc; the rebase-verify sentence stays', () => {
  for (const key of Object.keys(FILES)) {
    const text = read(key);
    assert.ok(text.trim().length > 0, `${FILES[key]} is empty`);
    assert.deepEqual(forbiddenHits(text), [], FILES[key]);
  }
  assert.equal(occurrences(read('guide'), KEPT), 1, 'guide.md keeps the rebase-verify sentence once');
});

test('W3: SKILL.md has one agy-auditor roster row with the pane, start command, model and session list', () => {
  const rows = read('skill').split('\n').filter((line) => line.startsWith('|') && line.includes('agy-auditor'));
  const tokens = ['w1:pF', 'start-agy-auditor.sh', 'gemini-4-neon-medium', '--effort medium', '--settings',
    'agy-auditor-settings.json', 'request-review', 'read_file', 'write_file', 'deny'];
  const matching = rows.filter((row) => tokens.every((token) => row.includes(token))
    && (row.includes('agentMode ""') || row.includes('"agentMode": ""')));
  assert.equal(matching.length, 1, 'exactly one complete agy-auditor roster row:\n' + rows.join('\n'));
  assert.ok(!matching[0].includes(SKIP_FLAG), 'the roster row must not carry the skip flag');
});

test('W4: the docs agree with the scripts (poll choices and usage lines)', () => {
  const help = spawnSync('python3', [join(HERE, 'listen-notify.py'), 'start', '--help'], { encoding: 'utf8' });
  assert.equal(help.status, 0, help.stderr);
  const choices = normalize(help.stdout).match(/--poll \{([^}]+)\}/);
  assert.ok(choices, 'listen-notify start --help lists --poll choices');
  const allowed = choices[1].split(',');
  assert.ok(allowed.includes('report'), allowed.join(','));
  const skill = norm('skill');
  const mentioned = [...skill.matchAll(/--poll ([a-z-]+)/g)].map((m) => m[1]);
  assert.ok(mentioned.includes('report'));
  for (const mode of mentioned) assert.ok(allowed.includes(mode), `SKILL.md names --poll ${mode}`);

  const usage = spawnSync('bash', [join(HERE, 'dispatch-agy-audit.sh')], { encoding: 'utf8' });
  assert.equal(usage.status, 2, usage.stderr);
  const lines = usage.stderr.split('\n').filter((line) => line.startsWith('usage: '));
  assert.ok(lines.length >= 1, usage.stderr);
  for (const line of lines) {
    const form = normalize(line.slice('usage: '.length)).trim();
    assert.ok(skill.includes(form), 'SKILL.md carries the usage form: ' + form);
  }
});

test('W5: the scanners see case changes and line wraps', () => {
  assert.deepEqual(forbiddenHits('Merged\n  Verdict'), [String(/merged verdict/i)]);
  assert.deepEqual(forbiddenHits('the delegator merges\nthe two verdicts'), [String(/merges? (the two|both) verdicts/i)]);
  assert.deepEqual(forbiddenHits('rebase-verify keeps both verdicts as CODE lines'), []);
  assert.equal(occurrences("Both verdicts must be\n    rebase-verify's exact `CODE` line", KEPT), 1);
});

test('W6: the existing delegator doc tests stay green', () => {
  const run = spawnSync(process.execPath, ['--test', join(HERE, 'gates-background-docs.test.mjs'),
    join(HERE, 'owner-gates-skill.test.mjs')], { encoding: 'utf8', timeout: 300000 });
  assert.equal(run.status, 0, (run.stdout + run.stderr).slice(-3000));
});

// The agy-auditor paragraphs of a doc: blank-line separated blocks that name agy, with each table row on its own (a
// table that lists agy-auditor next to other agents must not drag their rows in).
function agyBlocks(key) {
  const blocks = [];
  for (const block of read(key).split(/\n\s*\n/)) {
    const lines = block.split('\n');
    const parts = lines.every((line) => line.trim().startsWith('|')) ? lines : [block];
    for (const part of parts) if (/\bagy\b|agy-auditor|dispatch-agy-audit/.test(part)) blocks.push(normalize(part));
  }
  return blocks;
}

test('W7: no owned doc keeps the removed per-round runner, and no agy paragraph keeps the old pane or listener words', () => {
  for (const key of Object.keys(FILES)) {
    const text = norm(key);
    for (const gone of ['agy-audit-run.sh', '--print-timeout']) assert.ok(!text.includes(gone), `${FILES[key]} still names ${gone}`);
    for (const block of agyBlocks(key)) {
      for (const gone of ['herdr pane run', 'is busy', '--poll report-file', 'agy -p', SKIP_FLAG]) {
        assert.ok(!block.includes(gone), `${FILES[key]}: an agy-auditor paragraph still names ${gone}: ${block.slice(0, 160)}`);
      }
    }
  }
  assert.ok(agyBlocks('skill').length > 0 && agyBlocks('guide').length > 0, 'the agy-auditor paragraphs were found');
});

test('W8: the start command in the docs is the one start-agy-auditor.sh runs', () => {
  const helper = readFileSync(join(HERE, 'start-agy-auditor.sh'), 'utf8');
  assert.match(helper, /"--kind", "agy", "--pane", pane/);
  for (const key of ['skill', 'guide']) {
    const text = norm(key);
    assert.ok(text.includes('start-agy-auditor.sh w1:pF'), `${FILES[key]}: start-agy-auditor.sh w1:pF`);
    assert.ok(text.includes('herdr agent start agy-auditor --kind agy --pane w1:pF'), `${FILES[key]}: the herdr agent start line`);
  }
});

// fix2 (audit i1005-audit1 gpt F2, opus M1, M6, M3): the dispatcher types with `pane send-text` and guards each
// keystroke (herdr shows the file read and write cards as done, and `herdr agent prompt` presses Enter whatever the
// screen shows); the session list also denies writes to the roots that never hold reports; the pane argv is compared
// exactly; a write failure after /clear is a recorded attempt.
test('W9: the agy docs describe the guarded keystrokes, the extra deny roots, the exact argv and recorded write failures', () => {
  const NEED = {
    skill: ['never `herdr agent prompt`', 'nothing more is sent', 'the main checkout', 'exactly the start helper\'s argv'],
    guide: ['`herdr pane send-text`', 'never `herdr agent prompt`', 'shows the file read and write cards as `done`',
      'nothing more is sent', 'the main checkout', '`<mado>/herdr/delegator`', 'the settings file',
      'exactly the start helper\'s argv', 'a write failure after `/clear`'],
    providers: ['不用 `herdr agent prompt`', '主仓库', '不再发送任何按键'],
  };
  for (const [key, needles] of Object.entries(NEED)) {
    const text = norm(key);
    for (const needle of needles) assert.ok(text.includes(normalize(needle)), `${FILES[key]}: ${needle}`);
  }
  for (const key of ['skill', 'guide', 'providers']) {
    for (const block of agyBlocks(key)) {
      for (const gone of ['herdr agent prompt agy-auditor', 'herdr submits it', 'settle time', '会直接提交提示', '稍等之后']) {
        assert.ok(!block.includes(gone), `${FILES[key]}: an agy-auditor paragraph still says ${gone}: ${block.slice(0, 160)}`);
      }
    }
  }
});

// fix3 (owner 2026-12-03 accepted the residual card-race window; opus confirm1 L3, L7, L9): the docs state the
// operating rule for w1:pF and the window honestly, the stage-1 gate names the VERDICT head field, and no code span
// ends in a space.
test('W10: the operating rule, the honest window, the stage-1 VERDICT rule, and no `--poll report ` span', () => {
  const RULE = 'nobody types or presses keys in the agy-auditor pane (w1:pF) while a round runs';
  const WINDOW = ['at least one herdr call plus agy\'s render lag', 'unbounded under load', 'agy mid-turn or a human typing'];
  for (const key of ['skill', 'guide']) {
    const text = norm(key);
    for (const needle of [RULE, ...WINDOW]) assert.ok(text.includes(normalize(needle)), `${FILES[key]}: ${needle}`);
    assert.ok(!read(key).includes('`--poll report `'), `${FILES[key]} still has a \`--poll report \` span`);
    for (const block of agyBlocks(key)) assert.ok(!block.includes('few milliseconds'), `${FILES[key]}: an agy paragraph still says few milliseconds`);
  }
  assert.match(norm('skill'), /exactly one VERDICT line whose head field/);
  assert.ok(!norm('providers').includes('几毫秒'), 'providers §5.5 still says a few milliseconds');
  assert.ok(norm('providers').includes('无上限'), 'providers §5.5 does not say the window is unbounded under load');
  const script = normalize(readFileSync(join(HERE, 'dispatch-agy-audit.sh'), 'utf8'));
  assert.ok(!script.includes('takes to start remains'), 'the dispatcher comments still understate the window');
  assert.equal((script.match(/render lag/g) || []).length >= 2, true, 'the dispatcher comments name agy\'s render lag (header and guarded())');
});

#!/usr/bin/env node
// #930 offline herdr for dispatch-audit.sh: the Claude opus-auditor pane w1:p6 is simulated here; everything else
// (the Codex gpt-auditor pane w1:p5) goes to the #804 fake in ../fresh-codex. `agent list` joins both panes.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const codexFake = path.join(__dirname, '../fresh-codex/fake-herdr.cjs');
const scenario = JSON.parse(process.env.MADO_FIXTURE_OPUS || '{}');
const statePath = process.env.MADO_FIXTURE_OPUS_STATE;
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
const args = process.argv.slice(2);
const action = args.slice(0, 2).join(' ');
const save = () => fs.writeFileSync(statePath, JSON.stringify(state));
const codex = () => {
  const r = spawnSync(process.execPath, [codexFake, ...args], { encoding: 'utf8', env: process.env });
  return r;
};
const opusPane = args[2] === 'w1:p6' || (action === 'agent prompt' && args[2] === state.name && state.name !== process.env.MADO_FIXTURE_CODEX_NAME);
// #1019: a Claude Code screen the listen-notify.py classifier reads: the input box between two rules of 20+ `─` at
// column 0, its first row starting with `❯`, then the HUD. ANSI (dim suggestion, grey rules) only with --format ansi,
// as herdr does. Opus scenario keys (applied once the /clear Enter has been taken, phase `fresh`):
//   hudNoContext      the HUD has no `Context N%` line (live 2026-12-05: `[Sonnet 5.5] │ opus-auditor git:(HEAD*)`)
//   afterClearPercent the HUD shows this Context % instead of 0
//   clearStuck        the Enter is not taken: the box keeps `/clear`
//   boxText           text left in the box
//   noBox             no rules are drawn (the classifier says unknown)
//   dimSuggestion     an empty box holding Claude's dim (SGR 2) prompt suggestion
//   dialog            an AskUserQuestion dialog replaces the box
//   statusAfterClear  the agent status once /clear is taken (`null` = herdr reports none)
const ansi = args.includes('--format') && args[args.indexOf('--format') + 1] === 'ansi';
const sgr = code => (ansi ? `\x1b[${code}m` : '');
const RULE = `${sgr('38;2;136;136;136')}${'─'.repeat(60)}${sgr('0')}`;
const hud = percent => {
  const after = state.phase === 'fresh' || state.phase === 'stuck';
  if (after && scenario.hudNoContext) return ['  [Sonnet 5.5] │ opus-auditor git:(HEAD*)'];
  return ['  [Opus 5.5] │ opus-auditor', `  Context ░░░░░░░░░░ ${percent}%`];
};
const screen = percent => {
  const after = state.phase === 'fresh' || state.phase === 'stuck';
  const lines = ['', '  claude code', ''];
  if (after && scenario.dialog) {
    lines.push(RULE, '← ☐ Colour  ✔ Submit  →', '', 'Which colour?', '', '❯ 1. Red', '  2. Blue', RULE, '  3. Chat about this', '',
      'Enter to select · Tab/Arrow keys to navigate · Esc to cancel');
    return lines.join('\n') + '\n';
  }
  let box = '❯ ';
  if (state.phase === 'clearing' || state.phase === 'stuck') box = '❯ /clear';
  else if (after && scenario.boxText) box = `❯ ${scenario.boxText}`;
  else if (after && scenario.dimSuggestion) box = `❯ ${sgr('0')}${sgr('2')}Try "fix typecheck errors"${sgr('0')}`;
  if (!(after && scenario.noBox)) lines.push(RULE, box, RULE);
  else lines.push(box);
  lines.push(...hud(percent), '  ⏵⏵ auto mode on (shift+tab to cycle)');
  return lines.join('\n') + '\n';
};

if (action === 'agent list') {
  const r = codex();
  if (r.status !== 0) { process.stderr.write(r.stderr); process.exit(r.status); }
  const envelope = JSON.parse(r.stdout);
  envelope.result.agents.push({ agent: 'claude', name: state.name, pane_id: 'w1:p6', agent_status: state.status, cwd: state.cwd });
  process.stdout.write(JSON.stringify(envelope) + '\n');
  process.exit(0);
}
if (!opusPane) {
  const r = codex();
  process.stdout.write(r.stdout ?? '');
  process.stderr.write(r.stderr ?? '');
  process.exit(r.status ?? 1);
}
state.events.push(`${action} ${args.slice(3).join(' ')}`.trim());
switch (action) {
  case 'pane send-keys':
    if (args[3] === 'Enter' && state.phase === 'clearing') {
      state.phase = scenario.clearStuck ? 'stuck' : 'fresh';
      if ('statusAfterClear' in scenario) state.status = scenario.statusAfterClear;
    }
    break;
  case 'pane send-text':
    if (args[3] === '/clear' && !scenario.clearIgnored) state.phase = 'clearing';
    break;
  case 'pane read':
    process.stdout.write(screen(state.phase === 'fresh' ? (scenario.afterClearPercent ?? 0) : state.phase === 'submitted' ? 1 : 37));
    break;
  case 'agent rename':
    state.name = args[3];
    break;
  case 'pane rename':
    break;
  case 'agent prompt':
    if (args[2] !== state.name) { process.stdout.write('not_found\n'); save(); process.exit(1); }
    state.prompts++;
    state.lastPrompt = args[3];
    if (scenario.neverStarts) { if (!scenario.swallowAll) state.phase = 'submitted'; }
    else if (scenario.swallowFirst && state.prompts === 1) { /* swallowed: the screen stays fresh */ }
    else { state.status = 'working'; state.phase = 'submitted'; }
    process.stdout.write('agent_prompted\n');
    break;
  default:
    process.stderr.write(`unsupported fake herdr command: ${args.join(' ')}\n`);
    process.exit(90);
}
save();

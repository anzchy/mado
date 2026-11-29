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
const screen = percent => `\n  claude code\n\n❯ \n──────\n  [Opus 5.5] │ opus-auditor\n  Context ░░░░░░░░░░ ${percent}%\n  ⏵⏵ auto mode on (shift+tab to cycle)\n`;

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
    if (args[3] === 'Enter' && state.phase === 'clearing') state.phase = 'fresh';
    break;
  case 'pane send-text':
    if (args[3] === '/clear' && !scenario.clearIgnored) state.phase = 'clearing';
    break;
  case 'pane read':
    process.stdout.write(screen(state.phase === 'fresh' ? 0 : state.phase === 'submitted' ? 1 : 37));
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

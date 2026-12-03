#!/usr/bin/env node
// #1005 offline herdr for dispatch-agy-audit.sh. Never the real herdr: the test puts this file first on PATH as `herdr`.
// MADO_FIXTURE_AGY (JSON scenario) and MADO_FIXTURE_AGY_STATE (state file: {calls, pids}).
// Scenario keys:
//   busy            an agy agent sits on w1:p7 (the agy-auditor pane in the tests)
//   busyOther       an agent sits on w1:p9 only
//   agents          extra agent-list entries, verbatim ({pane_id, agent, ...})
//   listFails       `agent list` exits 1 with an error envelope
//   runFails        `pane run` exits 1 with an error envelope and starts nothing
//   noStart         `pane run` is logged and succeeds but starts nothing
//   startDelaySecs  `pane run` starts the command after this many seconds
//   fakeStarted     `pane run` writes <report>.started with this text (report = the command's last word), runs nothing
// `pane run <pane> <command>` really runs `/bin/sh -c <command>` detached in its own process group; its PID goes into
// state.pids so the test can wait for it (no process outlives a test). Every call is logged in state.calls with its argv;
// for `pane run` the command's words, as the shell splits them, are logged too. Any other command exits 90.
const fs = require('node:fs');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');

const scenario = JSON.parse(process.env.MADO_FIXTURE_AGY || '{}');
const statePath = process.env.MADO_FIXTURE_AGY_STATE;
if (!statePath) { process.stderr.write('fake herdr: MADO_FIXTURE_AGY_STATE is not set\n'); process.exit(91); }
const state = fs.existsSync(statePath) ? JSON.parse(fs.readFileSync(statePath, 'utf8')) : { calls: [], pids: [] };
const args = process.argv.slice(2);
const action = args.slice(0, 2).join(' ');
const call = { argv: args };
state.calls.push(call);
const save = () => {
  const tmp = `${statePath}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(state));
  fs.renameSync(tmp, statePath);
};
const fail = (code, message) => {
  save();
  process.stderr.write(JSON.stringify({ error: { code, message } }) + '\n');
  process.exit(1);
};
// The words of a command string, split by a real shell (the same string the pane would run).
const words = command => {
  const r = spawnSync('/bin/sh', ['-c', `set -- ${command}\nfor a do printf '%s\\0' "$a"; done`], { encoding: 'utf8' });
  return r.status === 0 ? r.stdout.split('\0').slice(0, -1) : null;
};

switch (action) {
  case 'agent list': {
    if (args.length !== 2) fail('usage', 'agent list takes no arguments');
    if (scenario.listFails) fail('server_unavailable', 'herdr server is not running');
    const agents = [
      { agent: 'codex', name: 'gpt-auditor', pane_id: 'w1:p5', agent_status: 'idle', cwd: '/' },
      { agent: 'claude', name: 'opus-auditor', pane_id: 'w1:p6', agent_status: 'idle', cwd: '/' },
      ...(scenario.busy ? [{ agent: 'agy', name: 'agy-auditor', pane_id: 'w1:p7', agent_status: 'idle', cwd: '/' }] : []),
      ...(scenario.busyOther ? [{ agent: 'agy', name: 'other', pane_id: 'w1:p9', agent_status: 'idle', cwd: '/' }] : []),
      ...(scenario.agents || []),
    ];
    process.stdout.write(JSON.stringify({ id: 'cli:agent:list', result: { type: 'agent_list', agents } }) + '\n');
    break;
  }
  case 'pane rename':
    if (args.length !== 4) fail('usage', 'pane rename <pane> <name>');
    process.stdout.write(JSON.stringify({ id: 'cli:pane:rename', result: { type: 'ok' } }) + '\n');
    break;
  case 'pane run': {
    if (args.length !== 4) fail('usage', 'pane run <pane> <command>');
    const command = args[3];
    call.words = words(command);
    if (scenario.runFails) fail('pane_not_found', `pane ${args[2]} not found`);
    if (scenario.fakeStarted !== undefined) {
      const report = (call.words || []).at(-1);
      if (report) fs.writeFileSync(`${report}.started`, scenario.fakeStarted);
    } else if (!scenario.noStart) {
      const delay = Number(scenario.startDelaySecs || 0);
      const out = fs.openSync(path.join(path.dirname(statePath), 'pane-run.out'), 'a');
      const child = spawn('/bin/sh', ['-c', delay > 0 ? `sleep ${delay}\n${command}` : command],
        { detached: true, stdio: ['ignore', out, out], env: process.env });
      state.pids.push(child.pid);
      child.unref();
    }
    process.stdout.write(JSON.stringify({ id: 'cli:pane:run', result: { type: 'ok' } }) + '\n');
    break;
  }
  default:
    save();
    process.stderr.write(`unsupported fake herdr command: ${args.join(' ')}\n`);
    process.exit(90);
}
save();

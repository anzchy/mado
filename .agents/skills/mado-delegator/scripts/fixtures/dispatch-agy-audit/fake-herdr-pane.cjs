#!/usr/bin/env node
// #1005 fix1 offline herdr with one simulated interactive agy pane. Never the real herdr: tests put this file first on
// PATH as `herdr`. MADO_FIXTURE_AGY_STATE names a JSON state file the test seeds and reads back:
//   { calls: [{argv}], panes: { <id>: { cwd, agent: null | {agent, name, status}, argv: [...], mode: '', input: '',
//     conversation: [text], prompt: null | 'command' | 'file' } }, scenario: {...} }
// Scenario keys (state.scenario):
//   onEnter      what a submitted prompt does: 'work' (default: status working), 'ignore' (stays idle),
//                'permission' (a file-access prompt appears, status done, as real agy 1.5.23 + herdr show it)
//   clearFails   `/clear` + Enter leaves the conversation in place
//   listFails    `agent list` exits 1
//   startFails   `agent start` exits 1
//   readFails    `pane read` exits 1
//   promptSubmits `agent prompt` also submits (not what real herdr does with agy)
//   promptDrops  `agent prompt` exits 0 but the text never reaches the input box
//   workLines    lines agy prints under a submitted prompt (default 1), to push it off a short screen
//   renderLag    with promptSubmits: the next N `pane read` calls after `agent prompt` show an empty input box and not
//                yet the prompt in the conversation (the fix1 live run: herdr 0.x `agent prompt` does submit for agy,
//                and agy draws the submitted prompt a moment later)
// A pane's `rows` (default 40) is its viewport: `pane get` reports it as scroll.viewport_rows and `pane read --source
// visible` returns only the last `rows` lines; the default source (recent) returns the whole screen.
// The screen (`pane read`) is rendered from the state the way agy 1.5.23 draws it: shell line, banner, conversation
// (`> <prompt>` lines), an optional permission card, the input box between two rules, and the footer
// (`? for shortcuts` or `esc to cancel`, then `[<mode> · ]Gemini 4 Neon · medium`). Unknown commands exit 90.
const fs = require('node:fs');

const statePath = process.env.MADO_FIXTURE_AGY_STATE;
if (!statePath) { process.stderr.write('fake herdr: MADO_FIXTURE_AGY_STATE is not set\n'); process.exit(91); }
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
state.calls = state.calls || [];
state.panes = state.panes || {};
const scenario = state.scenario || {};
const args = process.argv.slice(2);
state.calls.push({ argv: args });
const save = () => {
  const tmp = `${statePath}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(state, null, 1));
  fs.renameSync(tmp, statePath);
};
const ok = (id, result) => { save(); process.stdout.write(JSON.stringify({ id, result }) + '\n'); process.exit(0); };
const fail = (code, message) => { save(); process.stderr.write(JSON.stringify({ error: { code, message } }) + '\n'); process.exit(1); };
const pane = id => state.panes[id] || fail('pane_not_found', `pane ${id} not found`);
const byName = name => Object.entries(state.panes).find(([, p]) => p.agent && p.agent.name === name);
const target = t => (state.panes[t] ? [t, state.panes[t]] : byName(t)) || fail('agent_not_found', `agent ${t} not found`);
const entry = (id, p) => ({ agent: p.agent.agent, name: p.agent.name, agent_status: p.agent.status, pane_id: id, cwd: p.cwd,
  terminal_id: `term_${id.replace(/\W/g, '')}`, tab_id: 'w1:t2', workspace_id: 'w1' });

function screen(id, p) {
  const lines = [`user@host ws % ${(p.argv || []).join(' ')}`];
  if (p.agent && p.agent.agent === 'agy') {
    lines.push('      ▄▀▀▄        Antigravity CLI 1.5.23', '     ▀▀▀▀▀▀       user@example.invalid',
      '    ▀▀▀▀▀▀▀▀      Gemini 4 Neon (Medium)', `   ▄▀▀    ▀▀▄     ${p.cwd}`, '  ▄▀▀      ▀▀▄');
    for (const text of p.conversation || []) {
      lines.push('────────────────────────────', `> ${text}`);
      for (let i = 0; i < (scenario.workLines ?? 1); i++) lines.push(`  (agy works on it ${i})`);
    }
    if (p.prompt === 'command') lines.push('Requesting permission for:', '   touch /x', 'Run this command?', '> 1. Yes, run command', '  4. No, cancel');
    if (p.prompt === 'file') lines.push('File access', 'Read: /x/b.txt', 'Allow access to this file?', '> 1. Yes, allow access', '  3. No, deny access');
    lines.push('────────────────────────────────────────────', `> ${p.input || ''}`, '────────────────────────────────────────────');
    const busy = p.agent.status === 'working' || p.prompt;
    lines.push(`${busy ? 'esc to cancel' : '? for shortcuts'}                    ${p.mode ? `${p.mode} · ` : ''}Gemini 4 Neon · medium`);
  } else lines.push('user@host ws % ');
  return lines.join('\n') + '\n';
}

function submit(p) {
  const text = p.input || '';
  p.input = '';
  if (!p.agent || p.agent.agent !== 'agy') return;
  if (text === '/clear') { if (!scenario.clearFails) p.conversation = []; p.agent.status = 'idle'; return; }
  if (!text) return;
  p.conversation = [...(p.conversation || []), text];
  const mode = scenario.onEnter || 'work';
  if (mode === 'work') p.agent.status = 'working';
  if (mode === 'permission') { p.prompt = 'file'; p.agent.status = 'done'; }
}

const [a0, a1] = args;
const action = `${a0} ${a1}`;
switch (action) {
  case 'agent list':
    if (scenario.listFails) fail('server_unavailable', 'herdr server is not running');
    ok('cli:agent:list', { type: 'agent_list', agents: Object.entries(state.panes).filter(([, p]) => p.agent).map(([id, p]) => entry(id, p)) });
    break;
  case 'agent get': {
    const [id, p] = target(args[2]);
    if (!p.agent) fail('agent_not_found', `agent ${args[2]} not found`);
    ok('cli:agent:get', { type: 'agent_info', agent: entry(id, p) });
    break;
  }
  case 'pane get': {
    const p = pane(args[2]);
    ok('cli:pane:get', { type: 'pane_info', pane: { pane_id: args[2], cwd: p.cwd, foreground_cwd: p.cwd,
      agent: p.agent ? p.agent.agent : undefined, agent_status: p.agent ? p.agent.status : 'unknown',
      scroll: { viewport_rows: p.rows ?? 40, offset_from_bottom: 0 } } });
    break;
  }
  case 'pane process-info': {
    if (args[2] !== '--pane' || args.length !== 4) fail('usage', 'pane process-info --pane <id>');
    const p = pane(args[3]);
    const argv = p.agent ? p.argv : ['-zsh'];
    ok('cli:pane:process_info', { type: 'pane_process_info', process_info: { pane_id: args[3],
      foreground_processes: [{ argv, argv0: argv[0], cmdline: argv.join(' '), cwd: p.cwd, name: argv[0], pid: 4242 }] } });
    break;
  }
  case 'pane read': {
    if (scenario.readFails) fail('pane_read_failed', 'cannot read');
    const p = pane(args[2]);
    const lagging = p.lag > 0;
    if (lagging) p.lag -= 1;
    save();
    const at = args.indexOf('--source');
    const text = screen(args[2], lagging ? { ...p, input: '', conversation: (p.conversation || []).slice(0, -1) } : p);
    if (at >= 0 && args[at + 1] === 'visible') process.stdout.write(text.split('\n').slice(-(p.rows ?? 40) - 1).join('\n'));
    else process.stdout.write(text);
    process.exit(0);
    break;
  }
  case 'agent start': {
    const sep = args.indexOf('--');
    const head = sep >= 0 ? args.slice(0, sep) : args;
    const rest = sep >= 0 ? args.slice(sep + 1) : [];
    const opt = k => { const i = head.indexOf(k); return i >= 0 ? head[i + 1] : undefined; };
    const name = args[2];
    const id = opt('--pane');
    if (scenario.startFails) fail('agent_start_failed', 'agent did not become ready');
    const p = pane(id);
    if (p.agent) fail('pane_busy', `pane ${id} already runs ${p.agent.agent}`);
    if (byName(name)) fail('name_taken', `agent name ${name} is taken`);
    p.agent = { agent: opt('--kind'), name, status: 'idle' };
    p.argv = [opt('--kind'), ...rest];
    p.conversation = [];
    p.input = '';
    p.mode = '';
    ok('cli:agent:start', { type: 'agent_started', argv: p.argv, agent: entry(id, p) });
    break;
  }
  case 'agent rename': {
    const [id, p] = target(args[2]);
    if (!p.agent) fail('agent_not_found', 'no agent');
    p.agent.name = args[3];
    ok('cli:agent:rename', { type: 'ok', agent: entry(id, p) });
    break;
  }
  case 'pane rename':
    pane(args[2]);
    ok('cli:pane:rename', { type: 'ok' });
    break;
  case 'agent prompt': {
    const [, p] = target(args[2]);
    if (!scenario.promptDrops) p.input = (p.input || '') + args[3];
    if (scenario.promptSubmits) { submit(p); p.lag = scenario.renderLag || 0; }
    ok('cli:agent:prompt', { type: 'ok' });
    break;
  }
  case 'pane send-text': {
    const p = pane(args[2]);
    p.input = (p.input || '') + args[3];
    ok('cli:pane:send_text', { type: 'ok' });
    break;
  }
  case 'pane send-keys': {
    const p = pane(args[2]);
    for (const key of args.slice(3)) {
      if (key === 'Enter') { if (p.prompt) { p.prompt = null; } else submit(p); }
      else if (key === 'Escape') { if (p.prompt) p.prompt = null; }
      else if (key === 'C-u') p.input = '';
    }
    ok('cli:pane:send_keys', { type: 'ok' });
    break;
  }
  default:
    save();
    process.stderr.write(`unsupported fake herdr command: ${args.join(' ')}\n`);
    process.exit(90);
}

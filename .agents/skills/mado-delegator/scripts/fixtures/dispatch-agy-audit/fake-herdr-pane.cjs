#!/usr/bin/env node
// #1005 offline herdr with one simulated interactive agy pane. Never the real herdr: tests put this file first on
// PATH as `herdr`. MADO_FIXTURE_AGY_STATE names a JSON state file the test seeds and reads back:
//   { calls: [{argv}], panes: { <id>: { cwd, agent: null | {agent, name, status}, argv: [...], mode: '', input: '',
//     conversation: [text], prompt: null | 'file' | 'write' | 'command', approved: 0, denied: 0 } }, scenario: {...} }
// `prompt` is a waiting permission card. The cards are drawn from live agy 1.5.23 captures (#1005 fix2 probe): a card
// replaces the input box; its default answer is Yes, so Enter or typed text whose first digit 1-4 is a 1 or 2 approves
// it (approved += 1), a 3/4 or Escape declines it (denied += 1), any other typed text is lost. herdr shows `done` for
// the file read and write cards and `blocked` only for the command card.
// Scenario keys (state.scenario):
//   onEnter      what a submitted prompt does: 'work' (default: status working), 'ignore' (stays idle),
//                'permission' (a file read card appears, status done)
//   cardOn       {after, kind, calls}: draw a `kind` card (default 'file') just before the `calls`-th herdr call (default
//                1) after the event `after`: 'clear-typed' (send-text /clear), 'cleared' (Enter submits /clear) or
//                'prompt-typed' (send-text of other text). It models a card drawn between a check and a keystroke.
//   menuFirst    the slash menu highlights this command instead of the typed one
//   menuStray    a line that is not a menu row, drawn in the slash menu above its navigation line
//   menuNoNav    the slash menu lacks its `↑/↓ Navigate · enter Select · tab Complete` line
//   typedExtra   text agy shows in the box after a typed /clear (the box then holds `/clear<typedExtra>`)
// The slash menu under a typed /clear is the live agy 1.5.23 layout (#1007): live-slash-menu-clear.txt, taken from a
// probe pane and sanitized (an owner skill renamed): the highlighted /clear row, another command row with a CJK
// description cut with `...`, a blank line, then the navigation line.
//   clearFails   `/clear` + Enter leaves the conversation in place
//   listFails    `agent list` exits 1
//   startFails   `agent start` exits 1
//   readFails    `pane read` exits 1
//   promptDrops  `pane send-text` of text other than /clear exits 0 but the text never reaches the input box
//   workLines    lines agy prints under a submitted prompt (default 1), to push it off a short screen
//   wrapStyle    #1019, with a pane `cols`: how a box or conversation prompt longer than the pane wraps (word wrap, long
//                words cut): 'glyph' (default; every row starts with `> `, as a Bubble Tea textarea draws its prompt on
//                each row: a hypothesis), 'indent' (continuation rows indented; the live narrow capture),
//                'border' (a framed-layout hypothesis: box rows `│ … │`; conversation rows as 'indent')
//   emptyRows    #1019: an empty box drawn as this many `>` rows
//   boxMutate    #1019: what the box shows after a typed prompt (and what Enter then submits): 'word' (one word
//                changed, same length), 'extraBefore' / 'extraAfter' (text before or after the prompt), 'truncate'
//                (the last 5 characters lost)
//   #1019 fix1 (lines added): boxMutate also 'boxChar' / 'barChar' (`round` typed shows as `rou─nd` / `rou│nd`),
//                'glyphRow' (a `>`-only row drawn at the end of a box holding text), 'frameBroken' (border style: the
//                second row loses its closing `│`)
//   convMutate   #1019 fix1, how the conversation draws a submitted prompt: 'glyphRow' (a `>`-only row after its
//                first row), 'boxChar' (`round` drawn `rou─nd`), 'extraBefore' (`x ` before it)
//   boxRaw       #1019 fix1: the input box rows drawn verbatim (no prompt card, no wrapping)
//   renderLag    the next N `pane read` calls after Enter submits a prompt show an empty input box and not yet the
//                prompt in the conversation (agy draws a submitted prompt a moment later, fix1 live run)
// `agent prompt` behaves as the live herdr 0.9.5 does with agy: it types the text and presses Enter, whatever is on the
// screen (on a card that Enter approves it; fix2 probe).
// A pane's `rows` (default 40) is its viewport: `pane get` reports it as scroll.viewport_rows and `pane read --source
// visible` returns only the last `rows` lines; the default source (recent) returns the whole screen.
// The screen (`pane read`) is rendered from the state the way agy 1.5.23 draws it: shell line, banner, conversation
// (`> <prompt>` lines), then either a permission card or the input box between two rules with the slash menu under it
// while the box text starts with `/`, and the footer (`? for shortcuts` or `esc to cancel`, then `[<mode> · ]Gemini 4
// Neon · medium`). Unknown commands exit 90.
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

const WIDE = '────────────────────────────────────────────';
const LIVE_MENU = fs.readFileSync(require('node:path').join(__dirname, 'live-slash-menu-clear.txt'), 'utf8').replace(/\n$/, '').split('\n');
// Live agy 1.5.23 cards (fix2 probe captures, paths replaced): each replaces the input box.
const CARDS = {
  file: ['File access', WIDE, 'Read: /x/b.txt', 'Reason: outside workspace', 'Allow access to this file?', '> 1. Yes, allow access',
    '  2. Yes, and always allow non-workspace access', '  3. No, deny access', '  ↑/↓ Navigate'],
  write: ['Create file', WIDE, '/x/c.txt  +1', '  1  +  hi', 'Reason: outside workspace', 'Allow creation of this file?',
    '> 1. Yes, allow creation', '  2. Yes, and always allow non-workspace access', '  3. No, deny creation', '  ↑/↓ Navigate · f full diff'],
  command: ['Command', WIDE, 'Requesting permission for:', '   touch /x', 'Run this command?', '> 1. Yes, run command',
    "  2. Yes, and always allow in this conversation for commands that start with 'touch'",
    "  3. Yes, and always allow for commands that start with 'touch' (Persist to settings.json)", '  4. No, cancel',
    '  ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command'],
};
const drawCard = (p, kind) => { p.prompt = kind; if (p.agent) p.agent.status = kind === 'command' ? 'blocked' : 'done'; };
const answer = (p, yes) => {
  if (yes) { p.approved = (p.approved || 0) + 1; if (p.agent) p.agent.status = 'working'; }
  else p.denied = (p.denied || 0) + 1;
  p.prompt = null;
};
// cardOn: arm the card at the event; it is drawn just before the `calls`-th later herdr call.
const event = (id, name) => {
  const on = scenario.cardOn;
  if (on && on.after === name && !state.cardFired) { state.cardFired = true; state.cardArm = { pane: id, kind: on.kind || 'file', left: on.calls || 1 }; }
};
if (state.cardArm) {
  state.cardArm.left -= 1;
  if (state.cardArm.left <= 0) { drawCard(state.panes[state.cardArm.pane], state.cardArm.kind); delete state.cardArm; }
}

// #1019: rows of `text` at the pane's `cols` (unset: one row, today's layout).
function wrapRows(text, cols, style, inBox) {
  if (!cols) return [`> ${text}`];
  const framed = inBox && style === 'border';
  const width = Math.max(4, cols - (framed ? 6 : 2));
  const rows = [];
  let row = '';
  for (let word of text.split(' ')) {
    while (word.length > width) {
      if (row) { rows.push(row); row = ''; }
      rows.push(word.slice(0, width));
      word = word.slice(width);
    }
    if (!row) row = word;
    else if (row.length + 1 + word.length <= width) row += ` ${word}`;
    else { rows.push(row); row = word; }
  }
  rows.push(row);
  const lead = i => (i === 0 || (style || 'glyph') === 'glyph' ? '> ' : '  ');
  return rows.map((r, i) => (framed ? `│ ${lead(i)}${r.padEnd(width)} │` : `${lead(i)}${r}`));
}

// #1019 fix1: the conversation's and the box's rows after convMutate / boxMutate (render-time mutations).
function convRows(text, cols, style) {
  const mutate = scenario.convMutate;
  const shown = mutate === 'boxChar' ? text.replace(/\bround\b/, 'rou─nd') : mutate === 'extraBefore' ? `x ${text}` : text;
  const rows = wrapRows(shown, cols, style, false);
  if (mutate === 'glyphRow') rows.splice(1, 0, '>');
  if (mutate === 'extraAfter') rows.push('  continuation after the prompt');
  if (mutate === 'prefixRow') rows.unshift('> extra prefix');
  return rows;
}
function boxRows(p) {
  if (scenario.emptyNoMarker && !p.input) return [];
  if (scenario.boxRaw) return scenario.boxRaw;
  if (!p.input && scenario.emptyRows) return Array(scenario.emptyRows).fill('>');
  const rows = wrapRows(p.input || '', p.cols, scenario.wrapStyle, true);
  if (p.input && scenario.boxMutate === 'glyphRow') rows.push('>');
  // The extra row is drawn under a typed prompt only, never under a typed slash command (/clear stays clearable).
  if (scenario.boxMutate === 'glyphRow' && (p.input || '').startsWith('/') && rows.at(-1) === '>') rows.pop();
  if (p.input && scenario.boxMutate === 'frameBroken' && rows.length > 1) rows[1] = rows[1].replace(/ │$/, '');
  return rows;
}

function screen(id, p) {
  const lines = [`user@host ws % ${(p.argv || []).join(' ')}`];
  if (p.agent && p.agent.agent === 'agy') {
    lines.push('      ▄▀▀▄        Antigravity CLI 1.5.23', '     ▀▀▀▀▀▀       user@example.invalid',
      '    ▀▀▀▀▀▀▀▀      Gemini 4 Neon (Medium)', `   ▄▀▀    ▀▀▄     ${p.cwd}`, '  ▄▀▀      ▀▀▄');
    for (const text of p.conversation || []) {
      lines.push('────────────────────────────', ...convRows(text, p.cols, scenario.wrapStyle === 'border' ? 'indent' : scenario.wrapStyle));
      for (let i = 0; i < (scenario.workLines ?? 1); i++) lines.push(`○ agy works on it ${i}`);
    }
    if (p.prompt) lines.push(...CARDS[p.prompt]);
    else {
      const box = boxRows(p);
      lines.push(WIDE, ...box, WIDE);
      if ((p.input || '').startsWith('/')) {
        let menu = LIVE_MENU.slice();
        if (scenario.menuFirst) menu = [`> ${scenario.menuFirst.padEnd(16)}Another command`, `  ${'/clear'.padEnd(16)}Clear conversation and start a new one`, ...menu.slice(1)];
        if (scenario.menuStray) menu.splice(menu.length - 1, 0, scenario.menuStray);
        if (scenario.menuNoNav) menu = menu.slice(0, -1);
        lines.push(...menu);
      }
    }
    const busy = p.agent.status === 'working' || p.prompt || (p.input || '').startsWith('/');
    lines.push(`${busy ? 'esc to cancel' : '? for shortcuts'}                    ${p.mode ? `${p.mode} · ` : ''}Gemini 4 Neon · medium`);
  } else lines.push('user@host ws % ');
  return lines.join('\n') + '\n';
}

function submit(id, p) {
  if (p.prompt) { answer(p, true); return; }
  let text = p.input || '';
  if (text.startsWith('/') && scenario.menuFirst) text = scenario.menuFirst;
  p.input = '';
  if (!p.agent || p.agent.agent !== 'agy') return;
  if (text === '/clear') { if (!scenario.clearFails) p.conversation = []; p.agent.status = 'idle'; event(id, 'cleared'); return; }
  if (text.startsWith('/')) return;
  if (!text) return;
  p.conversation = [...(p.conversation || []), text];
  p.lag = scenario.renderLag || 0;
  const mode = scenario.onEnter || 'work';
  if (mode === 'work') p.agent.status = 'working';
  if (mode === 'permission') drawCard(p, 'file');
}
// Typed text on a card: the card reads it key by key, so the first digit 1-4 in it answers the card (1/2 Yes, 3/4 No;
// a typed 3 declined a live card) and the rest is lost.
function type(id, p, text) {
  if (p.prompt) {
    const d = (text.match(/[1-4]/) || [])[0];
    if (d === '1' || d === '2') answer(p, true);
    else if (d === '3' || d === '4') answer(p, false);
    return;
  }
  if (text !== '/clear' && scenario.promptDrops) return;
  p.input = (p.input || '') + text + (text === '/clear' && scenario.typedExtra ? scenario.typedExtra : '');
  const mutate = text === '/clear' ? null : scenario.boxMutate;
  if (mutate === 'word') p.input = p.input.replace(/\bround\b/, 'roumd');
  else if (mutate === 'extraBefore') p.input = `x ${p.input}`;
  else if (mutate === 'extraAfter') p.input = `${p.input} x`;
  else if (mutate === 'truncate') p.input = p.input.slice(0, -5);
  else if (mutate === 'boxChar') p.input = p.input.replace(/\bround\b/, 'rou─nd');
  else if (mutate === 'barChar') p.input = p.input.replace(/\bround\b/, 'rou│nd');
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
    if (scenario.slowClearGuardGet && p.input === '/clear')
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, scenario.slowClearGuardGet * 1000);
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
    if (scenario.slowSubmittedRead && p.conversation.length && p.agent?.status === 'working')
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, scenario.slowSubmittedRead * 1000);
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
    const [id, p] = target(args[2]);
    if (p.agent && p.agent.status === 'blocked') fail('agent_blocked', 'agent is blocked');
    type(id, p, args[3]);
    submit(id, p);
    ok('cli:agent:prompt', { type: 'ok' });
    break;
  }
  case 'pane send-text': {
    const p = pane(args[2]);
    const typed = !p.prompt;
    type(args[2], p, args[3]);
    if (typed) event(args[2], args[3] === '/clear' ? 'clear-typed' : 'prompt-typed');
    ok('cli:pane:send_text', { type: 'ok' });
    break;
  }
  case 'pane send-keys': {
    const p = pane(args[2]);
    for (const key of args.slice(3)) {
      if (key === 'Enter') submit(args[2], p);
      else if (key === 'esc' || key === 'Escape') { if (p.prompt) answer(p, false); }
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

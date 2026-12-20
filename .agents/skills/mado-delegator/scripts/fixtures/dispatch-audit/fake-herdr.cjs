#!/usr/bin/env node
// #930 offline herdr for dispatch-audit.sh: the Claude opus-auditor pane w1:p6 is simulated here; everything else
// (the Codex gpt-auditor pane w1:p5) goes to the #804 fake in ../fresh-codex. `agent list` joins both panes.
const fs = require('node:fs');
const path = require('node:path');
const codexFake = path.join(__dirname, '../fresh-codex/fake-herdr.cjs');
const scenario = JSON.parse(process.env.MADO_FIXTURE_OPUS || '{}');
const statePath = process.env.MADO_FIXTURE_OPUS_STATE;
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
// #1019 fix1: dispatch-audit.sh kills a herdr call at its deadline (subprocess timeout), so a killed fake must never
// leave a half-written state file: state writes go to a temporary file, then rename over the state.
const writeFileSync0 = fs.writeFileSync;
fs.writeFileSync = (file, data, ...rest) => {
  if (file !== statePath) return writeFileSync0(file, data, ...rest);
  const tmp = `${file}.${process.pid}.tmp`;
  writeFileSync0(tmp, data, ...rest);
  return fs.renameSync(tmp, file);
};
const args = process.argv.slice(2);
const action = args.slice(0, 2).join(' ');
const save = () => fs.writeFileSync(statePath, JSON.stringify(state));
// i1149-fix2: the Codex fake runs inside this process, not as a child. dispatch-audit.sh kills this process at a deadline
// (subprocess timeout, SIGKILL to this pid only); a child would outlive the kill and write gpt-state.json while the
// test reads it or removes the fixture directory. In this process the kill stops both fakes at once. The Codex fake
// sees the same argv and env; its output and its exit status are captured and returned as spawnSync would.
const codex = (extraEnv = {}) => {
  const out = [];
  const err = [];
  const chunk = data => (Buffer.isBuffer(data) ? data : Buffer.from(String(data)));
  const saved = { argv: process.argv, exit: process.exit, out: process.stdout.write, err: process.stderr.write };
  const exited = { code: null };
  Object.assign(process.env, extraEnv);
  process.argv = [process.execPath, codexFake, ...args];
  process.exit = code => { exited.code = code ?? 0; throw exited; };
  process.stdout.write = data => { out.push(chunk(data)); return true; };
  process.stderr.write = data => { err.push(chunk(data)); return true; };
  let status = 0;
  try {
    require(codexFake);
  } catch (error) {
    if (error === exited) status = exited.code;
    else { err.push(chunk(`${error?.stack ?? error}\n`)); status = 1; }
  } finally {
    process.argv = saved.argv;
    process.exit = saved.exit;
    process.stdout.write = saved.out;
    process.stderr.write = saved.err;
  }
  return { status, stdout: Buffer.concat(out).toString('utf8'), stderr: Buffer.concat(err).toString('utf8') };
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
// #1019 fix1: before /clear the screen is Claude's banner, a retained conversation (`❯` user row, `⏺` reply, `⎿` row)
// and the box; once /clear is taken, the banner and the box only (live layout: fixtures/claude-screens/*.ansi).
//   preNoContext      the HUD has no Context before /clear either (the audit's stale-read case)
//   preFresh          the screen before /clear has no conversation (it equals the cleared screen)
//   clearDelayReads   the next N `pane read` calls after the /clear Enter still show the screen from before /clear
//   halfCleared       after /clear: 'tail' (banner and the reply rows kept, the user row gone) or 'blank' (nothing
//                     above the box: no banner)
//                     'user' (banner and the user row, no reply: an interrupted prompt), 'scrolled' (no banner on
//                     top: reply rows, then a plain row that mentions Claude Code, then the box)
//   (fix1 WI-3)       halfCleared also 'prose' (no banner: a reply row that names Claude Code v2.1.310, then indented
//                     reply rows and a table row, no marker)
//   afterFixture      after /clear the screen is this file from ../claude-screens (a live capture) without its Context
//                     line; ANSI only with --format ansi
//   notice            a right-aligned `✘ Auto-update failed` row right above the box (live idle-fresh.ansi); not a
//                     conversation row
//   flicker           after /clear the ANSI reads alternate: 'ab' between two cleared screens that differ by a blank
//                     row, 'typing' between the cleared screen and one with text in the box
//   slowRead          seconds every `pane read` blocks once the /clear Enter has been taken (before any state change)
//                     (`agent list` blocks as long: a slow herdr is slow for every call)
// `agent prompt` records promptOnStale: whether the screen still showed the pre-/clear state when the prompt came.
const ansi = args.includes('--format') && args[args.indexOf('--format') + 1] === 'ansi';
const sgr = code => (ansi ? `\x1b[${code}m` : '');
const RULE = `${sgr('38;2;136;136;136')}${'─'.repeat(60)}${sgr('0')}`;
const isAfter = () => state.phase === 'fresh' || state.phase === 'stuck';
const hud = (percent, after) => {
  if (after ? scenario.hudNoContext : scenario.preNoContext) return ['  [Sonnet 5.5] │ opus-auditor git:(HEAD*)'];
  return ['  [Opus 5.5] │ opus-auditor', `  Context ░░░░░░░░░░ ${percent}%`];
};
const BANNER = [' ▐▛███▛█   Claude Code v2.1.310', '▝▜██████▀  Opus 5.5 · Claude Max', ' ▝▝   ▝▝   ~/picsee-wt/opus-auditor', ''];
const USER = ['❯ Audit round i930-r0 at head 0000000: read and follow the old request.', ''];
const REPLY = ['⏺ Read 3 files', '  ⎿  Done', '', '⏺ Report written.', '', '✻ Worked for 2m 3s', ''];
const above = after => {
  if (!after) return scenario.preFresh ? (scenario.halfCleared === 'short' ? ['', '', '    ▝▝   ▝▝', '', ''] : BANNER) : [...BANNER, ...USER, ...REPLY];
  if (scenario.halfCleared === 'tail') return [...BANNER, ...REPLY];
  if (scenario.halfCleared === 'indented') return [...BANNER, '                        old conversation tail'];
  if (scenario.halfCleared === 'blocks') return [...BANNER, ' ▐▛███▛█ old conversation tail'];
  if (scenario.halfCleared === 'bannerSuffix') return [`${BANNER[0]} old conversation tail`, ...BANNER.slice(1)];
  if (scenario.halfCleared === 'short') return ['', '', '    ▝▝   ▝▝', '', ''];
  if (scenario.halfCleared === 'blank') return ['', '', ''];
  if (scenario.halfCleared === 'user') return [...BANNER, ...USER];
  if (scenario.halfCleared === 'prose') return ['The fix ships in Claude Code v2.1.310 and later, so the HUD', '  drops Context after /clear.', '  │ old │ new │', ''];
  if (scenario.halfCleared === 'scrolled') return [...REPLY, 'The fix is in Claude Code v2.1.310 and later.', ''];
  const flip = scenario.flicker && (state.ansiReads || 0) % 2 === 1;
  if (flip && scenario.flicker === 'ab') return [...BANNER, ''];
  return BANNER;
};
const screen = (percent, after = isAfter()) => {
  if (after && scenario.afterFixture) {
    const live = fs.readFileSync(path.join(__dirname, '../claude-screens', scenario.afterFixture), 'utf8').split('\n')
      .filter(line => !/Context/.test(line)).join('\n');
    return ansi ? live : live.replace(/\x1b\[[0-9;]*[A-Za-z]/g, '');
  }
  const lines = ['', ...above(after)];
  if (after && scenario.dialog) {
    lines.push(RULE, '← ☐ Colour  ✔ Submit  →', '', 'Which colour?', '', '❯ 1. Red', '  2. Blue', RULE, '  3. Chat about this', '',
      'Enter to select · Tab/Arrow keys to navigate · Esc to cancel');
    return lines.join('\n') + '\n';
  }
  let box = '❯ ';
  if (state.phase === 'clearing' || state.phase === 'stuck') box = '❯ /clear';
  else if (after && scenario.boxText) box = `❯ ${scenario.boxText}`;
  else if (after && scenario.flicker === 'typing' && (state.ansiReads || 0) % 2 === 1) box = '❯ x';
  else if (after && scenario.dimSuggestion) box = `❯ ${sgr('0')}${sgr('2')}Try "fix typecheck errors"${sgr('0')}`;
  if (after && scenario.notice) lines.push(`${' '.repeat(40)}✘ Auto-update failed · Try claude doctor`);
  if (after && scenario.noticeTail) lines.push(`${' '.repeat(40)}old conversation tail`);
  if (!(after && scenario.noBox)) lines.push(RULE, box, RULE);
  else lines.push(box);
  lines.push(...hud(percent, after), '  ⏵⏵ auto mode on (shift+tab to cycle)');
  return lines.join('\n') + '\n';
};

if (action === 'agent list' && state.phase !== 'old' && state.phase !== 'clearing' && scenario.slowRead) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, scenario.slowRead * 1000);
}
if (action === 'agent list') {
  // i1149-fix2 test hook: holdListAfterClear parks the Codex fake inside every agent list call once /clear was taken
  // (MADO_FIXTURE_HOLD_DIR names the hold directory; see ../fresh-codex/fake-herdr.cjs).
  const r = codex(isAfter() && scenario.holdListAfterClear ? { MADO_FIXTURE_HOLD_AT: 'agent-list' } : {});
  if (r.status !== 0) { process.stderr.write(r.stderr); process.exit(r.status); }
  const envelope = JSON.parse(r.stdout);
  // #1020: the opus state may set `agent` (default claude) to put another agent kind on w1:p6.
  envelope.result.agents.push({ agent: state.agent ?? 'claude', name: state.name, pane_id: 'w1:p6', agent_status: state.status, cwd: state.cwd });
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
      state.staleReads = scenario.clearDelayReads || 0;
      if ('statusAfterClear' in scenario) state.status = scenario.statusAfterClear;
    }
    break;
  case 'pane send-text':
    if (args[3] === '/clear' && !scenario.clearIgnored) state.phase = 'clearing';
    break;
  case 'pane read': {
    if (state.phase !== 'old' && state.phase !== 'clearing' && scenario.slowRead) {
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, scenario.slowRead * 1000);
    }
    if (ansi && isAfter()) state.ansiReads = (state.ansiReads || 0) + 1;
    if (state.staleReads > 0) {
      state.staleReads--;
      process.stdout.write(screen(37, false));
    } else {
      process.stdout.write(screen(state.phase === 'fresh' ? (scenario.afterClearPercent ?? 0) : state.phase === 'submitted' ? 1 : 37));
    }
    break;
  }
  case 'agent rename':
    state.name = args[3];
    break;
  case 'pane rename':
    break;
  case 'agent prompt':
    if (args[2] !== state.name) { process.stdout.write('not_found\n'); save(); process.exit(1); }
    state.prompts++;
    state.lastPrompt = args[3];
    state.promptOnStale = state.phase !== 'fresh' || state.staleReads > 0;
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

#!/usr/bin/env node
// Offline herdr adapter: emits saved pane snapshots and the documented agent-list envelope.
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const scenario = JSON.parse(process.env.MADO_FIXTURE_SCENARIO);
const statePath = process.env.MADO_FIXTURE_STATE;
const fixtureDir = process.env.MADO_FIXTURE_DIR;
const state = JSON.parse(fs.readFileSync(statePath, 'utf8'));
const args = process.argv.slice(2);
const action = args.slice(0, 2).join(' ');
// Reject malformed invocations before mutating the simulated pane, as the CLI does.
const invalid = () => { process.stderr.write(`herdr: invalid option-like positional ${args.find(a => a.startsWith('-')) ?? 'arguments'}\n`); process.exit(2); };
const positional = (count, options = false) => {
  if (args.length !== count || args.slice(2).some(a => a === '--' || (a.startsWith('-') && !options))) invalid();
};
// i1149-fix2 test hook: with MADO_FIXTURE_HOLD_DIR set and MADO_FIXTURE_HOLD_AT naming a point, this fake parks there:
// it writes `held` (its pid) into the hold directory, then waits up to 10 s for a `release` file. A test uses it to act
// while a writer sits at that point. Points: 'orphan-save' (inside a state save after the signal kill below) and
// 'agent-list' (an agent list call, before its state save).
const holdDir = process.env.MADO_FIXTURE_HOLD_DIR;
const hold = point => {
  if (!holdDir || process.env.MADO_FIXTURE_HOLD_AT !== point) return;
  const tmp = path.join(holdDir, `held.${process.pid}.tmp`);
  fs.writeFileSync(tmp, String(process.pid));
  fs.renameSync(tmp, path.join(holdDir, 'held'));
  const until = Date.now() + 10000;
  while (!fs.existsSync(path.join(holdDir, 'release')) && Date.now() < until) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
};
// orphan: this fake has killed the helper (abortAfterPrompt 'signal'), so it outlives the process the test waits on.
let orphan = false;
// i1149-fix2: a state save writes a temporary file beside the state, then renames it over the state, so a reader (the
// test's state(), another fake call) sees the old or the new state, never a truncated file. The dispatch-audit fake
// does the same (#1019 fix1).
const save = () => {
  const tmp = `${statePath}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, JSON.stringify(state));
  if (orphan) hold('orphan-save');
  fs.renameSync(tmp, statePath);
};
const event = value => state.events.push(value);
const shownCwd = () => (scenario.screenCwd ?? state.cwd).replace(os.homedir(), '~');
// #1046: a narrow pane wraps the footer path over wrapRows rows (default 2), breaking after a '-' or '/' as Codex did
// (2026-12-07: `…/picsee-wt/gpt-` then `auditor`). footerTail replaces the continuation rows (one row per line).
const footerCwd = () => {
  const cwd = shownCwd();
  const breaks = [...cwd.matchAll(/[-/](?=.)/g)].map(m => m.index + 1).slice(1).slice(-((scenario.wrapRows ?? 2) - 1));
  const pieces = [0, ...breaks].map((at, i, all) => cwd.slice(at, all[i + 1]));
  if (scenario.footerTail !== undefined) pieces.splice(1, pieces.length - 1, ...scenario.footerTail.split('\n'));
  return pieces.join('\n  ');
};
const render = name => fs.readFileSync(path.join(fixtureDir, `pane-${name}.txt`), 'utf8')
  .replaceAll('{{footer-cwd}}', footerCwd())
  .replaceAll('~/fixture-worktree', shownCwd())
  .replaceAll('~/Documents/mac-app/picsee-wt/gpt-imple-1', shownCwd());
const show = name => process.stdout.write(render(name));
state.cwd ??= path.join(os.homedir(), 'fixture-worktree');

switch (action) {
  case 'pane send-text':
    positional(4);
    if (args[3] !== '/new') process.exit(91);
    event('send-new');
    // #1046: a session that ignores /new (the screen does not change): start-fresh-codex.sh refuses, the pane stays as it is.
    if (scenario.newIgnored) break;
    // #1031: /new typed over text already in the composer appends to it (seen 2026-12-07: /new then /newnew).
    if (state.phase === 'composer' && state.composer) { state.composer += '/new'; break; }
    state.phase = scenario.popup ? 'popup' : 'starting';
    state.reads = 0;
    state.enters = 0;
    if (scenario.lostName) state.name = 'codex';
    break;
  case 'pane send-keys':
    // herdr pane send-keys <pane> <KEY>...: every key is validated before any is written.
    if (args.length < 4 || args.slice(2).some(a => a === '--' || a.startsWith('-'))) invalid();
    // i1031-fix1 (audit M3): key names herdr 0.9.5 accepts (probed 2026-12-07); C-u, BSpace, delete, home, end are rejected.
    const unknown = args.slice(3).find(k => !/^(?:enter|Enter|esc|escape|tab|backspace|Backspace|ctrl\+[a-z]|[0-9a-z])$/.test(k));
    if (unknown) { process.stdout.write(JSON.stringify({ error: { code: 'invalid_key', message: `unsupported key ${unknown}` }, id: 'cli:request' }) + '\n'); process.exit(1); }
    for (const key of args.slice(3)) {
      // #1046: ctrl+c into an empty composer interrupts or quits Codex; no path may send it. The fake fails hard.
      if (key === 'ctrl+c' && !(state.phase === 'composer' && state.composer) && !['popup', 'starting'].includes(state.phase)) {
        event('ctrl-c-empty-composer'); save();
        process.stderr.write('fake herdr: ctrl+c sent to an empty Codex composer\n'); process.exit(93);
      }
      // #1031: keys typed into a composer that holds text edit that text.
      if (state.phase === 'composer') {
        event(`key-${key}`);
        if (key === 'ctrl+u' && !scenario.residueStuck && !scenario.ctrlUIgnored) state.composer = '';
        if (key.toLowerCase() === 'backspace' && !scenario.residueStuck) state.composer = state.composer.slice(0, -1);
        // i1031-fix1 (audit M3): Enter submits whatever the composer holds, so prompts === 0 proves nothing was submitted.
        if (key.toLowerCase() === 'enter' && state.composer) { state.prompts++; event('submit-draft'); state.composer = ''; }
        if (!state.composer) state.phase = 'old';
        continue;
      }
      const wasStarting = state.phase === 'starting';
      event(`key-${key}`);
      if (key?.toLowerCase() === 'enter' && state.phase === 'starting') {
        state.enters++;
        if ((scenario.delayReads ?? 1) <= 1) state.phase = scenario.dialog ? 'dialog' : 'empty';
      }
      if (key === 'ctrl+u' && state.phase === 'popup' && !scenario.residueStuck) state.phase = 'cleared';
      if (key?.toLowerCase() === 'enter' && state.phase === 'popup') {
        state.enters++;
        if (!scenario.stuckPopup && state.enters >= (scenario.swallowNewEnter ? 2 : 1)) state.phase = scenario.dialog ? 'dialog' : 'empty';
      }
      if (key === '1' && state.phase === 'dialog' && !scenario.ignoreOne) state.selectedOne = true;
      if (key?.toLowerCase() === 'enter' && state.phase === 'dialog' && !wasStarting) {
        // #1031: an Enter the dialog drops (dropDialogEnters times, or always when stuckDialog) leaves it open.
        state.dialogEnters = (state.dialogEnters ?? 0) + 1;
        if (scenario.stuckDialog || state.dialogEnters <= (scenario.dropDialogEnters ?? 0)) continue;
        if (!state.selectedOne) state.cwd = path.join(os.homedir(), 'wrong-worktree');
        if (scenario.dialogLeaves) { state.phase = 'composer'; state.composer = scenario.dialogLeaves; }
        else if (scenario.dialogClosesTo) state.phase = scenario.dialogClosesTo;
        else state.phase = 'empty';
      }
    }
    break;
  case 'pane read':
    // i1046-fix1: after an abortAfterPrompt prompt, every pane read (check-fresh, prompt-and-confirm) is recorded.
    if (scenario.abortAfterPrompt && state.prompts > 0) event('read-after-abort');
    if (state.phase === 'starting') {
      state.reads++;
      if (state.enters && state.reads >= (scenario.delayReads ?? 1)) state.phase = scenario.dialog ? 'dialog' : 'empty';
    }
    if (scenario.invalidUtf8) { process.stdout.write(Buffer.from([0xff])); break; }
    if (state.phase === 'composer') {
      // #1031: an idle session whose composer holds text (residue or a draft).
      // dialogScrollback: the dialog closed back to this session without a new title, so its text stays above the composer.
      const dialog = scenario.dialogScrollback ? fs.readFileSync(path.join(fixtureDir, 'pane-dialog.txt'), 'utf8') : '';
      // A multi-line or wrapped draft: only its first line carries the › prompt mark.
      const [first, ...rest] = state.composer.split('\n');
      const body = [`› ${first}`, ...rest.map(line => line ? `  ${line}` : '')].join('\n');
      // #1046 freshComposer: a fresh session (no prior prompt, Context 0%, footer wrapped) whose composer holds the text.
      if (scenario.freshComposer) process.stdout.write(`>_ OpenAI Codex (v0.167.0)\n~/fixture-worktree\n\n${body}\n\n  GPT-6.1-Sol medium · Context 0% used · {{footer-cwd}}\n  ← for agents · ? for shortcuts\n`.replaceAll('{{footer-cwd}}', footerCwd()).replaceAll('~/fixture-worktree', shownCwd()));
      else process.stdout.write(`>_ OpenAI Codex (v0.166.0)\n~/fixture-worktree\n› Audit #1000\n• Done.\n${dialog}\n${body}\n\n  GPT-6-Sol medium · Context 38% used · ~/fixture-worktree\n`.replaceAll('~/fixture-worktree', shownCwd()));
    } else if (state.phase === 'blank') {
      // i1031-fix1: the dialog closed to a screen that is neither the dialog nor a Codex prompt (no footer).
      process.stdout.write('Loading session…\n');
    } else if (scenario.staleNew && state.phase === 'popup') {
      process.stdout.write('› /new\n\n  GPT-6-Sol medium · Context 38% used · ~/fixture-worktree\n\n› unrelated input\n\n  GPT-6-Sol medium · Context 38% used · ~/fixture-worktree\n');
    } else {
      // #1046 emptyPane: the fixture an empty (fresh) phase shows; dialogAbove: a fixture drawn above the dialog text.
      if (state.phase === 'dialog' && scenario.dialogAbove) process.stdout.write(render(scenario.dialogAbove) + '\n');
      const name = state.phase === 'empty' && scenario.emptyPane ? scenario.emptyPane : state.phase === 'old' ? (scenario.realIdle ? 'real-idle' : 'old') : state.phase === 'starting' ? 'starting' : state.phase === 'cleared' ? 'old' : state.phase === 'empty' && scenario.warningHint ? 'real-warning-idle' : state.phase === 'empty' && scenario.startupTip ? 'tip' : state.phase === 'empty' && scenario.realIdle ? 'real-idle' : state.phase;
      show(name);
    }
    break;
  case 'agent rename':
    positional(4);
    event('agent-rename');
    if (!scenario.renameFails) state.name = args[3];
    break;
  case 'pane rename':
    positional(4);
    event('pane-rename');
    break;
  case 'agent list':
    positional(2);
    event('agent-list');
    if (state.brokenList) { state.brokenList = false; process.stdout.write(JSON.stringify({ result: { type: 'agent_list', agents: ['broken'] } }) + '\n'); break; }
    process.stdout.write(JSON.stringify({ id: 'cli:agent:list', result: { type: 'agent_list', agents: [
      { agent: scenario.nonCodex ? 'claude' : 'codex', name: state.name, pane_id: 'w1:p5', agent_status: state.status, cwd: state.cwd },
      ...(scenario.duplicateName && state.name === 'gpt-auditor' ? [{ agent: 'codex', name: 'gpt-auditor', pane_id: 'w1:p6', agent_status: 'idle', cwd: state.cwd }] : [])
    ] } }) + '\n');
    hold('agent-list');
    break;
  case 'pane process-info':
    if (args.length !== 4 || args[2] !== '--pane' || args[3] !== 'w1:p5') invalid();
    event('process-info');
    if (scenario.processError) { process.stderr.write('process info unavailable\n'); save(); process.exit(1); }
    process.stdout.write(JSON.stringify({ result: { type: 'pane_process_info', process_info: {
      pane_id: scenario.processPaneId ?? 'w1:p5', foreground_processes: scenario.processes ?? [
        { name: 'codex', argv: ['codex', '-m', 'gpt-6-sol', '-s', 'danger-full-access'], pid: 1234 },
      ],
    } } }) + '\n');
    break;
  case 'agent prompt':
    positional(4);
    event('agent-prompt');
    if (args[2] !== state.name) { process.stdout.write('not_found\n'); save(); process.exit(1); }
    state.prompts++;
    state.lastPrompt = args[3];
    if (scenario.lateDialog && state.prompts === 1) state.phase = 'dialog';
    else if (scenario.acceptedSlow) state.phase = 'submitted';
    else if (!scenario.neverStarts && !scenario.abortAfterPrompt && (!scenario.swallowFirst || state.prompts > 1)) state.status = 'working';
    // i1046-fix1 (audit M1): the helper dies abnormally after this prompt was sent and swallowed (the pane stays an idle,
    // empty fresh composer). 'signal': SIGTERM to the nearest python ancestor (start-fresh-codex.sh; under
    // dispatch-audit.sh the dispatch fake sits between). 'exception': the next agent list is malformed once, so the
    // helper ends in an uncaught AttributeError instead of a handled refusal.
    if (scenario.abortAfterPrompt === 'exception') state.brokenList = true;
    if (scenario.abortAfterPrompt === 'signal') {
      save();
      const { execFileSync } = require('node:child_process');
      let pid = process.ppid;
      for (let i = 0; i < 4 && pid > 1; i++) {
        const [ppid, ...command] = execFileSync('ps', ['-o', 'ppid=', '-o', 'command=', '-p', String(pid)], { encoding: 'utf8' }).trim().split(/\s+/);
        if (/python/.test(command.join(' '))) {
          process.kill(pid, 'SIGTERM');
          orphan = true;
          if (holdDir) process.on('exit', () => fs.writeFileSync(path.join(holdDir, 'orphan-exited'), String(process.pid)));
          // i1149-fix2: the state was saved above, before the kill. Nobody reads this call's output any more, and the
          // test may already be reading or removing the fixture directory: exit now, with no further write.
          process.exit(0);
        }
        pid = Number(ppid);
      }
    }
    process.stdout.write('agent_prompted\n');
    break;
  default:
    process.stderr.write(`unsupported fake herdr command: ${args.join(' ')}\n`);
    process.exit(90);
}
save();

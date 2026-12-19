// #1031: shared offline harness for start-fresh-codex.sh tests (fake herdr beside it). Lives under fixtures/ so the
// tdd-separation lane counts it as a test path (i1031-fix1).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
export const freshDir = here;
export const helper = path.join(here, '../../start-fresh-codex.sh');
export const worktree = path.join(os.homedir(), 'fixture-worktree');

// i1031-fix1 (audit L8): START 2 s, so the 0.5 s Enter retry interval leaves margin on a loaded machine.
// scenario: fake-herdr switches; initial: overrides for the starting pane state (for example a composer with text).
// extraEnv: overrides (i1046-fix1: a START so short that the deadline passes before the first poll).
export function fresh(t, scenario = {}, initial = {}, extraEnv = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-i1031-fc-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  // #891: link the checked-in fake (mode 100755); a fresh copy pays the macOS first-exec assessment.
  fs.symlinkSync(path.join(freshDir, 'fake-herdr.cjs'), path.join(bin, 'herdr'));
  const stateFile = path.join(dir, 'state.json');
  fs.writeFileSync(stateFile, JSON.stringify({ phase: 'old', name: 'gpt-auditor', status: 'idle', cwd: worktree,
    reads: 0, prompts: 0, events: [], ...initial }));
  const env = { ...process.env, PATH: `${bin}:${process.env.PATH}`, MADO_FIXTURE_SCENARIO: JSON.stringify(scenario),
    MADO_FIXTURE_STATE: stateFile, MADO_FIXTURE_DIR: freshDir, MADO_FRESH_START_SECS: '2',
    MADO_FRESH_CONFIRM_SECS: '0.25', MADO_FRESH_POLL_SECS: '0.02', ...extraEnv };
  const run = (...args) => spawnSync('/bin/bash', [helper, ...args], { env, encoding: 'utf8', timeout: 10000 });
  const state = () => JSON.parse(fs.readFileSync(stateFile, 'utf8'));
  const start = () => run('w1:p5', 'gpt-auditor', '--cwd', worktree, '--prompt', 'Audit #1031');
  const promptOnly = () => run('prompt-and-confirm', 'w1:p5', 'gpt-auditor', '--cwd', worktree, 'Audit #1031');
  const count = name => state().events.filter(e => e === name).length;
  // The fake on its own, for its fidelity contract (i1031-fix1).
  const herdr = (...args) => spawnSync(path.join(bin, 'herdr'), args, { env, encoding: 'utf8', timeout: 10000 });
  return { run, state, start, promptOnly, count, herdr, dir, stateFile };
}

export const oneLine = r => (r.stderr + r.stdout).trim().split('\n').length === 1;

#!/usr/bin/env node
// One verification round binds a trusted main snapshot, its common ancestor with head, and head itself.
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import fs from 'node:fs';
import path from 'node:path';
import { gitEnv } from './gate-policy.mjs';

const FULL_SHA = /^[0-9a-f]{40}$/;
function git(worktree, ...args) {
  // #1206 fix2: no inherited GIT_* variable, replace ref or graft decides the range (gate-policy.mjs gitEnv).
  const result = spawnSync('git', ['--no-replace-objects', '-C', worktree, ...args], { encoding: 'utf8', env: gitEnv() });
  if (result.status !== 0) throw new Error(`git ${args[0]} failed: ${result.stderr.trim().split('\n')[0] || 'unresolvable commit or relation'}`);
  return result.stdout.trim();
}
function commit(worktree, value, field) {
  if (typeof value !== 'string' || !FULL_SHA.test(value)) throw new Error(`${field} must be a full 40-hex commit ID`);
  const resolved = git(worktree, 'rev-parse', '--verify', `${value}^{commit}`);
  if (resolved !== value) throw new Error(`${field} does not resolve to its named commit`);
  return resolved;
}
export function validateVerificationRange({ worktree, mainTip, mergeBase, head }) {
  const pinned = {
    mainTip: commit(worktree, mainTip, 'mainTip'),
    mergeBase: commit(worktree, mergeBase, 'mergeBase'),
    head: commit(worktree, head, 'head'),
  };
  const trusted = git(worktree, 'rev-parse', '--verify', 'refs/remotes/origin/main^{commit}');
  git(worktree, 'merge-base', '--is-ancestor', pinned.mainTip, trusted);
  const actual = git(worktree, 'merge-base', pinned.mainTip, pinned.head);
  if (actual !== pinned.mergeBase) throw new Error(`merge-base(mainTip, head) is ${actual}, not ${pinned.mergeBase}`);
  return { ...pinned, base: pinned.mergeBase };
}
export function resolveVerificationRange({ worktree, head, mainTip = 'origin/main' }) {
  const main = git(worktree, 'rev-parse', '--verify', `${mainTip}^{commit}`);
  const resolvedHead = git(worktree, 'rev-parse', '--verify', `${head}^{commit}`);
  const base = git(worktree, 'merge-base', main, resolvedHead);
  return validateVerificationRange({ worktree, mainTip: main, mergeBase: base, head: resolvedHead });
}

function cli(argv) {
  const [mode, ...rest] = argv;
  if (!['resolve', 'validate'].includes(mode) || rest.length % 2) throw new Error('usage: verification-range.mjs resolve|validate --worktree <wt> --head <sha> [--main-tip <sha>] [--merge-base <sha>]');
  const options = {};
  for (let i = 0; i < rest.length; i += 2) {
    const key = rest[i];
    if (!['--worktree', '--head', '--main-tip', '--merge-base'].includes(key) || key in options) throw new Error(`unexpected option ${key}`);
    options[key] = rest[i + 1];
  }
  const worktree = options['--worktree'], head = options['--head'];
  if (!worktree || !head || !path.isAbsolute(worktree)) throw new Error('a worktree path and head are required');
  if (mode === 'validate' && (!options['--main-tip'] || !options['--merge-base'])) throw new Error('validation requires mainTip and mergeBase');
  const range = mode === 'validate'
    ? validateVerificationRange({ worktree, head, mainTip: options['--main-tip'], mergeBase: options['--merge-base'] })
    : resolveVerificationRange({ worktree, head, mainTip: options['--main-tip'] });
  process.stdout.write(`${JSON.stringify(range)}\n`);
}
// #1206 fix2: real paths on both sides (as owner-gates-tools.mjs and hosted-preaudit.mjs), so a symlinked path runs the
// CLI with or without --preserve-symlinks-main instead of exiting 0 with no output.
const realPath = file => { try { return fs.realpathSync(file); } catch { return path.resolve(file); } };
if (process.argv[1] && realPath(process.argv[1]) === realPath(fileURLToPath(import.meta.url))) {
  try { cli(process.argv.slice(2)); } catch (error) { console.error(`verification-range: ${error.message}`); process.exitCode = 2; }
}

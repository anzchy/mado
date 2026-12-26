#!/usr/bin/env node
// #1258: the full local unit run is two parts, as CI's two Package jobs: unit-locked.mjs exports the non-UI shard,
// then the MacUI shard, of one run (same commit, run ID and attempt), and then evaluates both with the same DA/FNDA
// policy as CI (package-coverage.mjs, non-formal). `--reuse` evaluates the last green run again.
import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, realpathSync, unlinkSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { exportShard } from './package-coverage-export.mjs';
import { evaluateCoverage } from './package-coverage.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const pointer = path.join(root, 'coverage/local-unit-current.json');
const publicReport = path.join(root, 'coverage/package-report.md');
const guardianLCOV = path.join(root, 'coverage/package-eligible.lcov');
const shards = ['non-ui', 'macui'];
const sha = () => execFileSync('git', ['rev-parse', 'HEAD'], { cwd: root, encoding: 'utf8' }).trim();
const invalidate = () => {
  for (const file of [pointer, publicReport, guardianLCOV]) if (existsSync(file)) unlinkSync(file);
};
const runFile = out => path.join(out, 'coverage/run.json');
const readRun = out => {
  if (!existsSync(runFile(out))) throw new Error(`no run state in ${out}: export the non-ui shard first`);
  const state = JSON.parse(readFileSync(runFile(out), 'utf8'));
  if (state.commit !== sha()) throw new Error('local coverage run commit drift');
  return state;
};

// The non-UI shard starts the run: it invalidates the last report and fixes the run's provenance for the MacUI shard.
export function exportLocalShard({ out, shard, notBefore }) {
  if (!path.isAbsolute(out ?? '') || !Number.isSafeInteger(notBefore) || notBefore <= 0) throw new Error('absolute out and positive notBefore required');
  if (!shards.includes(shard)) throw new Error(`unknown shard: ${shard}`);
  let state;
  if (shard === 'non-ui') {
    invalidate();
    if (existsSync(runFile(out))) throw new Error(`run already started: ${runFile(out)}`);
    state = { input: path.join(out, 'coverage'), commit: sha(), runId: String(Date.now()), attempt: 1 };
    mkdirSync(state.input, { recursive: true });
    writeFileSync(runFile(out), JSON.stringify(state, null, 2) + '\n');
  } else state = readRun(out);
  exportShard({ root, shard, out: path.join(state.input, shard), commit: state.commit,
    runId: state.runId, runAttempt: state.attempt, notBefore });
  return 0;
}

export function runLocal({ out, reuse = false }) {
  let state;
  try {
    if (reuse) {
      state = JSON.parse(readFileSync(pointer, 'utf8'));
      if (state.commit !== sha()) throw new Error('local coverage pointer commit drift');
    } else {
      if (!path.isAbsolute(out ?? '')) throw new Error('absolute out required');
      state = readRun(out);
    }
  } catch (error) {
    invalidate();
    throw error;
  }
  const report = path.join(state.input, 'report.md');
  mkdirSync(path.dirname(publicReport), { recursive: true });
  if (existsSync(guardianLCOV)) unlinkSync(guardianLCOV);
  try {
    const result = evaluateCoverage({ root, input: state.input, out: report, sha: state.commit,
      runId: state.runId, attempt: state.attempt, formal: false, shards, eligibleOut: guardianLCOV });
    copyFileSync(report, publicReport);
    if (!reuse && result.pass) writeFileSync(pointer, JSON.stringify(state, null, 2) + '\n');
    process.stdout.write(result.report);
    return result.pass ? 0 : 1;
  } catch (error) {
    invalidate();
    throw error;
  }
}

// Realpath: a checkout or fixture under a symlinked directory still runs as a script.
if (process.argv[1] && realpathSync(path.resolve(process.argv[1])) === realpathSync(fileURLToPath(import.meta.url))) {
  try {
    const args = process.argv.slice(2);
    if (args.length === 1 && args[0] === '--reuse') process.exitCode = runLocal({ reuse: true });
    else if (args.length === 6 && args[0] === '--out' && args[2] === '--shard' && args[4] === '--not-before') {
      process.exitCode = exportLocalShard({ out: path.resolve(args[1]), shard: args[3], notBefore: Number(args[5]) });
    } else if (args.length === 3 && args[0] === '--out' && args[2] === '--evaluate') {
      process.exitCode = runLocal({ out: path.resolve(args[1]) });
    } else throw new Error('usage: package-coverage-local.mjs --out <dir> --shard non-ui|macui --not-before <unix seconds> | --out <dir> --evaluate | --reuse');
  } catch (error) {
    process.stderr.write(`package-coverage-local: ${error.message}\n`);
    process.exitCode = 1;
  }
}

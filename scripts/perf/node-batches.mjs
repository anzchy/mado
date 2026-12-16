#!/usr/bin/env node
// #1130 P0-1: optional, stand-alone candidate runner. owner-gates does not call this.
import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { performance } from 'node:perf_hooks';
import { isDeepStrictEqual } from 'node:util';
import { nodeLaneFiles, readExceptions, NODE_LANE_EXCEPTIONS } from '../../.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs';

const SHA = /^[a-f0-9]{40}$/;
const SAFE = /^(?:[A-Za-z0-9._-]+\/)*[A-Za-z0-9._-]+$/;
const UNSET = ['MADO_HEAVY_LOCK_HELD', 'MADO_HEAVY_CONTROL_FD', 'MADO_HEAVY_FLOCK_EXPECTED', 'MDPRO_HEAVY_LOCK_HELD'];
function git(root, ...args) {
  const result = spawnSync('git', ['-C', root, ...args], { encoding: 'utf8', timeout: 10000 });
  if (result.status !== 0 || result.error) throw new Error(`git ${args[0]} failed: ${result.error?.message ?? result.stderr.trim()}`);
  return result.stdout.trim();
}
async function inspect(root) {
  return {
    head: git(root, 'rev-parse', 'HEAD'),
    base: git(root, 'merge-base', 'origin/main', 'HEAD'),
    clean: git(root, 'status', '--porcelain', '--untracked-files=all') === '',
  };
}
async function select(root) {
  const sourceRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
  if (fs.realpathSync(root) !== fs.realpathSync(sourceRoot)) throw new Error('run this worktree’s own node-batches.mjs');
  const listed = readExceptions(NODE_LANE_EXCEPTIONS);
  if (new Set(listed.map(entry => entry.file)).size !== listed.length) throw new Error('duplicate exception rule');
  const result = nodeLaneFiles(root, null, listed);
  const tracked = new Set(git(root, 'ls-files', '-z', '--', ...result.files, ...result.excepted).split('\0'));
  for (const file of [...result.files, ...result.excepted]) if (!tracked.has(file)) throw new Error(`untracked Node input: ${file}`);
  return { files: result.files, exceptions: result.excepted };
}
function validSelection(selection) {
  if (!selection || !Array.isArray(selection.files) || !selection.files.length || !Array.isArray(selection.exceptions))
    throw new Error('missing Node selection or exception list');
  for (const [name, files] of [['files', selection.files], ['exceptions', selection.exceptions]]) {
    const seen = new Set();
    for (const file of files) {
      if (typeof file !== 'string' || !SAFE.test(file) || file.split('/').some(part => part === '.' || part === '..')) throw new Error(`unsafe ${name} path`);
      if (seen.has(file)) throw new Error(`duplicate ${name} path: ${file}`);
      seen.add(file);
    }
  }
  for (const file of selection.exceptions) if (selection.files.includes(file)) throw new Error(`selected exception: ${file}`);
}
function completeSpec(output) {
  if (typeof output !== 'string' || !output.endsWith('\n')) return false;
  const lines = output.trimEnd().split(/\r?\n/);
  const fields = ['tests', 'suites', 'pass', 'fail', 'cancelled', 'skipped', 'todo', 'duration_ms'];
  const values = {};
  for (const key of fields) {
    const matches = lines.filter(line => line.startsWith(`ℹ ${key} `));
    if (matches.length !== 1 || !/^\d+(?:\.\d+)?$/.test(matches[0].slice(key.length + 3))) return false;
    values[key] = Number(matches[0].slice(key.length + 3));
  }
  return lines.at(-1) === `ℹ duration_ms ${values.duration_ms}` && values.tests > 0 && values.fail === 0 &&
    values.cancelled === 0 && values.todo === 0 && values.tests === values.pass + values.skipped;
}
function lockCommand(files) {
  return ['scripts/heavy-lock.sh', 'env', ...UNSET.flatMap(name => ['-u', name]),
    'node', '--test', '--test-concurrency=1', '--test-reporter=spec', ...files];
}
async function runLock({ root, command, timeoutMs, env, signal }) {
  return new Promise(resolve => {
    let output = '', cancelled = false, deadline = false, settled = false;
    const child = spawn(command[0], command.slice(1), { cwd: root, env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
    const stop = () => { cancelled = true; child.kill('SIGTERM'); };
    signal?.addEventListener('abort', stop, { once: true });
    const timer = setTimeout(() => { deadline = true; child.kill('SIGTERM'); }, Math.max(1, timeoutMs));
    for (const stream of [child.stdout, child.stderr]) stream.on('data', chunk => { output += chunk.toString(); });
    const finish = (code, error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      signal?.removeEventListener('abort', stop);
      resolve({ exitCode: deadline ? 124 : cancelled ? 130 : code ?? 70, output,
        note: error?.message ?? (deadline ? 'round deadline' : cancelled ? 'cancelled' : null) });
    };
    child.on('error', error => finish(70, error));
    child.on('close', code => finish(code));
    if (signal?.aborted) stop();
  });
}
function readSupervisorStatus(file) {
  const source = fs.readFileSync(file, 'utf8');
  const keys = [...source.matchAll(/"([^"\\]+)"\s*:/g)].map(match => match[1]);
  const expected = ['id', 'supervisor', 'cleanup', 'commandExit', 'timedOut', 'drainExpired'];
  if (keys.length !== expected.length || new Set(keys).size !== expected.length ||
      keys.some(key => !expected.includes(key))) throw new Error('duplicate, missing or unknown supervisor status field');
  const record = JSON.parse(source);
  if (!record || typeof record.id !== 'string' || !record.id ||
      !Number.isSafeInteger(record.supervisor) || record.supervisor <= 0 ||
      !['complete', 'incomplete'].includes(record.cleanup) ||
      !(record.commandExit === null || Number.isInteger(record.commandExit)) ||
      typeof record.timedOut !== 'boolean' || typeof record.drainExpired !== 'boolean')
    throw new Error('invalid supervisor status');
  return record;
}
const DEFAULT = { now: () => performance.now(), inspect, select, runBatch: runLock };

export async function runBatches({ root, head, base, batchSize = 8, budgetMs = 2400000,
  evidenceRoot, signal, deps = DEFAULT }) {
  if (!root || !evidenceRoot || !SHA.test(head ?? '') || !SHA.test(base ?? '') ||
      !Number.isSafeInteger(batchSize) || batchSize < 1 || !Number.isSafeInteger(budgetMs) || budgetMs < 1)
    throw new Error('root, evidenceRoot, full head/base and positive batchSize/budgetMs required');
  const attempt = `${new Date().toISOString().replace(/[:.]/g, '-')}-${randomUUID()}`;
  const directory = path.join(evidenceRoot, attempt);
  fs.mkdirSync(directory, { recursive: false });
  const now = deps.now ?? DEFAULT.now;
  const started = now(), deadline = started + budgetMs;
  const result = { schemaVersion: 1, kind: 'supplementary-node-batches', attempt, head, base, batchSize,
    budgetMs, outcome: 'failed', reason: null, batches: [], queueMs: null, cleanupMs: null,
    elapsedMs: null, note: 'Candidate only; owner-gates and GitHub CI remain binding.' };
  const save = () => fs.writeFileSync(path.join(directory, 'result.json'), JSON.stringify(result, null, 2) + '\n');
  let frozen;
  const boundary = async () => {
    const identity = await (deps.inspect ?? inspect)(root);
    if (identity.head !== head || identity.base !== base || identity.clean !== true) throw new Error('HEAD, base or clean-tree identity changed');
    const selected = await (deps.select ?? select)(root);
    validSelection(selected);
    if (frozen && !isDeepStrictEqual(selected, frozen)) throw new Error('Node selection or exceptions changed');
    frozen ??= structuredClone(selected);
  };
  try {
    if (UNSET.some(name => process.env[name] !== undefined)) throw new Error('inherited heavy-lock context; run batches outside a held lock');
    await boundary();
    if (signal?.aborted) throw new Error('cancelled before first batch');
    for (let index = 0; index < frozen.files.length; index += batchSize) {
      await boundary();
      const remaining = Math.floor(deadline - now());
      if (remaining <= 0) throw new Error('whole-round budget exhausted');
      if (signal?.aborted) throw new Error('cancelled between batches');
      const files = frozen.files.slice(index, index + batchSize);
      const command = lockCommand(files);
      const batch = { index: result.batches.length, files, command, timeoutMs: remaining, exitCode: null,
        wallMs: null, queueMs: null, executionMs: null, cleanupMs: null, cleanup: 'unknown',
        log: `batch-${result.batches.length}.log`, status: `batch-${result.batches.length}-status.json` };
      result.batches.push(batch);
      save();
      const batchStart = now();
      const run = await (deps.runBatch ?? runLock)({ root, batch, command, timeoutMs: remaining, signal,
        env: { MADO_HEAVY_LOCK_WAIT_SECS: String(Math.max(1, Math.ceil(remaining / 1000))),
          MADO_HEAVY_LOCK_EXEC_SECS: String(Math.max(1, Math.ceil(remaining / 1000))),
          MADO_HEAVY_STATUS_PATH: path.join(directory, batch.status) } });
      batch.wallMs = now() - batchStart;
      batch.exitCode = run.exitCode;
      if (run.note) batch.note = run.note;
      fs.writeFileSync(path.join(directory, batch.log), run.output ?? '', { flag: 'wx' });
      try {
        const status = readSupervisorStatus(path.join(directory, batch.status));
        batch.cleanup = status.cleanup;
        batch.commandExit = status.commandExit;
        batch.timedOut = status.timedOut;
        batch.drainExpired = status.drainExpired;
        batch.supervisor = status.supervisor;
      } catch (error) { batch.statusError = error.message; }
      save();
      await boundary();
      if (run.exitCode !== 0 || batch.cleanup !== 'complete' || batch.commandExit !== 0 ||
          batch.timedOut !== false || batch.drainExpired !== false || batch.statusError)
        throw new Error(`batch ${batch.index} exit ${run.exitCode}; cleanup ${batch.cleanup}; status ${batch.statusError ?? 'recorded'}`);
      if (!completeSpec(run.output)) throw new Error(`batch ${batch.index} incomplete or failed test footer`);
      if (now() > deadline) throw new Error('whole-round budget exhausted');
    }
    await boundary();
    if (now() > deadline) throw new Error('whole-round budget exhausted after final boundary');
    if (result.batches.flatMap(batch => batch.files).length !== frozen.files.length) throw new Error('incomplete batch coverage');
    if (signal?.aborted) throw new Error('cancelled after final batch');
    result.outcome = 'candidate-success';
  } catch (error) { result.reason = error.message; }
  result.elapsedMs = now() - started;
  save();
  return result;
}

function cli(args) {
  if (args.length % 2 || args.some((arg, index) => index % 2 === 0 && !['--worktree', '--head', '--base', '--evidence-root', '--batch-size', '--budget-ms'].includes(arg)))
    throw new Error('usage: node scripts/perf/node-batches.mjs --worktree ROOT --head SHA --base SHA --evidence-root DIR [--batch-size N] [--budget-ms N]');
  const opts = {};
  for (let i = 0; i < args.length; i += 2) {
    if (Object.hasOwn(opts, args[i])) throw new Error(`duplicate ${args[i]}`);
    opts[args[i]] = args[i + 1];
  }
  return { root: opts['--worktree'], head: opts['--head'], base: opts['--base'], evidenceRoot: opts['--evidence-root'],
    batchSize: opts['--batch-size'] === undefined ? undefined : Number(opts['--batch-size']),
    budgetMs: opts['--budget-ms'] === undefined ? undefined : Number(opts['--budget-ms']) };
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const options = cli(process.argv.slice(2));
    const controller = new AbortController();
    process.on('SIGINT', () => controller.abort());
    process.on('SIGTERM', () => controller.abort());
    options.signal = controller.signal;
    const result = await runBatches(options);
    process.stdout.write(`${result.outcome} attempt=${result.attempt} batches=${result.batches.length} reason=${result.reason ?? 'none'}\n`);
    process.exitCode = result.outcome === 'candidate-success' ? 0 : 1;
  } catch (error) { process.stderr.write(`node-batches: ${error.message}\n`); process.exitCode = 2; }
}

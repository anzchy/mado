#!/usr/bin/env node
// #1130 P0-1: optional, stand-alone candidate runner. owner-gates does not call this.
import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { performance } from 'node:perf_hooks';
import { isDeepStrictEqual } from 'node:util';
import { normalizeFile } from './node-timing-reporter.mjs';
import { parseEvents, summarize } from './node-timing.mjs';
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
    originMain: git(root, 'rev-parse', 'refs/remotes/origin/main'),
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
  if (typeof output !== 'string' || !output.endsWith('\n')) return null;
  const lines = output.trimEnd().split(/\r?\n/);
  const fields = ['tests', 'suites', 'pass', 'fail', 'cancelled', 'skipped', 'todo', 'duration_ms'];
  const values = {};
  for (const key of fields) {
    const matches = lines.filter(line => line.startsWith(`ℹ ${key} `));
    if (matches.length !== 1 || !/^\d+(?:\.\d+)?$/.test(matches[0].slice(key.length + 3))) return null;
    values[key] = Number(matches[0].slice(key.length + 3));
  }
  return lines.at(-1) === `ℹ duration_ms ${values.duration_ms}` && values.tests > 0 && values.pass > 0 &&
    values.fail === 0 && values.cancelled === 0 && values.todo === 0 &&
    values.tests === values.pass + values.skipped ? values : null;
}
// Node emits one file-scoped test:summary per process-isolated input, then one
// cumulative summary. Keep the human spec reporter on stdout in parallel.
export default async function* nodeBatchReporter(source) {
  let timingFD = null;
  try {
    if (process.env.MADO_NODE_TIMING_PATH) timingFD = fs.openSync(process.env.MADO_NODE_TIMING_PATH, 'wx', 0o600);
  } catch { /* Timing is advisory; the file summaries below remain authoritative. */ }
  for await (const event of source) {
    if (timingFD !== null) {
      try {
        const kind = event.type.replace(/^test:/, '');
        if (['start', 'pass', 'fail', 'skip', 'todo', 'summary'].includes(kind)) {
          const data = event.data ?? {};
          const type = (kind === 'pass' || kind === 'fail') && data.todo ? 'todo' :
            kind === 'pass' && data.skip ? 'skip' : kind;
          const row = { type };
          if (type === 'todo' && kind === 'fail') row.todoFailed = true;
          if (type === 'skip' || type === 'todo') {
            const reason = type === 'skip' ? data.skip : data.todo;
            row.reason = typeof reason === 'string' && reason.length ? reason : null;
          }
          if (typeof data.file === 'string') row.file = normalizeFile(data.file);
          if (typeof data.name === 'string') row.name = data.name;
          if (Number.isInteger(data.nesting)) row.nesting = data.nesting;
          if (Number.isFinite(data.details?.duration_ms)) row.duration_ms = data.details.duration_ms;
          if (['test', 'suite'].includes(data.details?.type)) row.kind = data.details.type;
          if (kind === 'summary') {
            if (Number.isFinite(data.duration_ms)) row.duration_ms = data.duration_ms;
            if (typeof data.success === 'boolean') row.success = data.success;
            if (data.counts && typeof data.counts === 'object') {
              row.counts = {};
              for (const key of ['tests', 'suites', 'passed', 'failed', 'cancelled', 'skipped', 'todo', 'topLevel'])
                if (Number.isInteger(data.counts[key]) && data.counts[key] >= 0) row.counts[key] = data.counts[key];
            }
          }
          fs.writeSync(timingFD, JSON.stringify(row) + '\n');
        }
      } catch { try { fs.closeSync(timingFD); } catch {} timingFD = null; }
    }
    if (event.type === 'test:summary') yield JSON.stringify({ type: event.type, data: {
      file: event.data.file ?? null, success: event.data.success, counts: event.data.counts,
      duration_ms: event.data.duration_ms,
    } }) + '\n';
  }
  if (timingFD !== null) try { fs.closeSync(timingFD); } catch {}
}
function readFileSummaries(file, root, files, spec) {
  const raw = fs.readFileSync(file, 'utf8');
  if (!raw.endsWith('\n')) throw new Error('truncated per-file summary');
  const lines = raw.trimEnd().split('\n');
  if (lines.length !== files.length + 1) throw new Error('missing or duplicate per-file/global summary');
  const records = lines.map(line => {
    const item = JSON.parse(line);
    if (JSON.stringify(item) !== line || Object.keys(item).sort().join(',') !== 'data,type' ||
        item.type !== 'test:summary' || !item.data ||
        Object.keys(item.data).sort().join(',') !== 'counts,duration_ms,file,success' ||
        typeof item.data.success !== 'boolean' || !Number.isFinite(item.data.duration_ms) || item.data.duration_ms < 0)
      throw new Error('invalid or duplicate-key test summary');
    const counts = item.data.counts;
    const keys = ['cancelled', 'failed', 'passed', 'skipped', 'suites', 'tests', 'todo', 'topLevel'];
    if (!counts || Object.keys(counts).sort().join(',') !== keys.join(',') ||
        keys.some(key => !Number.isSafeInteger(counts[key]) || counts[key] < 0) ||
        counts.tests !== counts.passed + counts.skipped + counts.failed + counts.cancelled + counts.todo)
      throw new Error('invalid test summary counts');
    return item.data;
  });
  const observed = records.slice(0, -1), total = records.at(-1);
  const canonical = value => {
    const absolute = path.resolve(value);
    try { return fs.realpathSync(absolute); }
    catch (error) {
      // The injected in-memory selection in focused unit tests has no files.
      // A real CLI selection has already required every path to be tracked.
      if (error.code === 'ENOENT') return absolute;
      throw error;
    }
  };
  const frozen = new Map(files.map((name, index) => [canonical(path.resolve(root, name)), index]));
  if (frozen.size !== files.length) throw new Error('duplicate canonical input file');
  const byFile = new Map(), observedFiles = [];
  for (const item of observed) {
    if (typeof item.file !== 'string' || !path.isAbsolute(item.file)) throw new Error('summary file path is not absolute');
    const key = canonical(item.file), index = frozen.get(key);
    if (index === undefined || byFile.has(key)) throw new Error('extra, duplicate or wrong file summary');
    byFile.set(key, item);
    observedFiles.push(files[index]);
  }
  if (byFile.size !== files.length) throw new Error('missing file summary');
  const perFile = files.map(name => byFile.get(canonical(path.resolve(root, name))));
  for (let i = 0; i < files.length; i++) {
    const item = perFile[i];
    if (!item.success || item.counts.tests === 0 || item.counts.passed === 0 ||
        item.counts.failed || item.counts.cancelled || item.counts.todo)
      throw new Error(`file summary mismatch: ${files[i]}`);
  }
  if (total.file !== null || !total.success || total.counts.tests === 0 || total.counts.passed === 0)
    throw new Error('missing or unsuccessful cumulative summary');
  for (const key of Object.keys(total.counts))
    if (total.counts[key] !== perFile.reduce((sum, item) => sum + item.counts[key], 0))
      throw new Error(`cumulative ${key} differs from file summaries`);
  for (const [key, label] of [['tests','tests'], ['suites','suites'], ['passed','pass'], ['failed','fail'],
    ['cancelled','cancelled'], ['skipped','skipped'], ['todo','todo']])
    if (total.counts[key] !== spec[label]) throw new Error(`spec ${label} differs from cumulative summary`);
  if (total.duration_ms !== spec.duration_ms) throw new Error('spec duration differs from cumulative summary');
  return { filesCompleted: perFile.map((item, index) => ({ file: files[index], counts: item.counts, durationMs: item.duration_ms })),
    observedFiles };
}
function lockCommand(files, summaryPath) {
  return ['scripts/heavy-lock.sh', 'env', ...UNSET.flatMap(name => ['-u', name]),
    'node', '--test', '--test-concurrency=1', '--test-reporter=spec',
    `--test-reporter=${fileURLToPath(import.meta.url)}`,
    '--test-reporter-destination=stdout', `--test-reporter-destination=${summaryPath}`, ...files];
}
async function runLock({ root, command, timeoutMs, env, signal }) {
  return new Promise(resolve => {
    let output = '', attestation = '', cancelled = false, deadline = false, settled = false;
    const childEnv = { ...process.env, ...env, MADO_HEAVY_ATTEST_FD: '3' };
    delete childEnv.MADO_HEAVY_STATUS_PATH;
    delete childEnv.MADO_HEAVY_STATUS_DIR;
    const child = spawn(command[0], command.slice(1), { cwd: root, env: childEnv,
      stdio: ['ignore', 'pipe', 'pipe', 'pipe'] });
    const stop = () => { cancelled = true; child.kill('SIGTERM'); };
    signal?.addEventListener('abort', stop, { once: true });
    const timer = setTimeout(() => { deadline = true; child.kill('SIGTERM'); }, Math.max(1, timeoutMs));
    for (const stream of [child.stdout, child.stderr]) stream.on('data', chunk => { output += chunk.toString(); });
    child.stdio[3].on('data', chunk => { attestation += chunk.toString(); });
    const finish = (code, error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      signal?.removeEventListener('abort', stop);
      resolve({ exitCode: deadline ? 124 : cancelled ? 130 : code ?? 70, output, attestation,
        supervisorPid: child.pid ?? null,
        note: error?.message ?? (deadline ? 'round deadline' : cancelled ? 'cancelled' : null) });
    };
    child.on('error', error => finish(70, error));
    child.on('close', code => finish(code));
    if (signal?.aborted) stop();
  });
}
function readPrivateStatus(source, supervisorPid, seenIDs) {
  if (typeof source !== 'string' || !source.endsWith('\n')) throw new Error('missing private cleanup status');
  const lines = source.trimEnd().split('\n');
  if (lines.length !== 2) throw new Error('private status needs exactly one begin and one end');
  const parse = (line, expected) => {
    const keys = [...line.matchAll(/"((?:[^"\\]|\\.)*)"\s*:/g)].map(match => JSON.parse(`"${match[1]}"`));
    if (keys.length !== expected.length || new Set(keys).size !== expected.length ||
        keys.some(key => !expected.includes(key))) throw new Error('duplicate, missing or unknown private field');
    const value = JSON.parse(line);
    if (!value || Array.isArray(value) || Object.keys(value).length !== expected.length)
      throw new Error('invalid private record');
    return value;
  };
  const begin = parse(lines[0], ['kind', 'id', 'supervisor']);
  const end = parse(lines[1], ['kind', 'id', 'supervisor', 'cleanup', 'commandExit', 'timedOut', 'drainExpired']);
  if (begin.kind !== 'begin' || end.kind !== 'status' || !/^[a-f0-9]{32}$/.test(begin.id) ||
      begin.id !== end.id || seenIDs.has(begin.id) ||
      !Number.isSafeInteger(supervisorPid) || supervisorPid <= 0 ||
      begin.supervisor !== supervisorPid || end.supervisor !== supervisorPid)
    throw new Error('foreign or repeated private supervisor identity');
  if (end.cleanup !== 'complete' || end.commandExit !== 0 || end.timedOut !== false || end.drainExpired !== false)
    throw new Error('incomplete or contradictory private cleanup status');
  seenIDs.add(begin.id);
  return end;
}
const DEFAULT = { now: () => performance.now(), inspect, select, runBatch: runLock };

export async function runBatches({ root, head, base, batchSize = 8, budgetMs = 2400000,
  evidenceRoot, signal, deps = DEFAULT }) {
  if (!root || !evidenceRoot || !SHA.test(head ?? '') || !SHA.test(base ?? '') ||
      !Number.isSafeInteger(batchSize) || batchSize < 1 || !Number.isSafeInteger(budgetMs) || budgetMs < 1)
    throw new Error('root, evidenceRoot, full head/base and positive batchSize/budgetMs required');
  const attempt = `${new Date().toISOString().replace(/[:.]/g, '-')}-${randomUUID()}`;
  const directory = path.resolve(evidenceRoot, attempt);
  fs.mkdirSync(directory, { recursive: false });
  const now = deps.now ?? DEFAULT.now;
  const started = now(), deadline = started + budgetMs;
  const result = { schemaVersion: 1, kind: 'supplementary-node-batches', attempt, head, base, batchSize,
    budgetMs, outcome: 'failed', reason: null, batches: [], queueMs: null, cleanupMs: null,
    elapsedMs: null, diagnostics: { complete: false, warnings: [], cases: [], files: [], top15: [], counts: null,
      lastProgress: null, observations: { processStarts: null, activeWaitMs: null, lockWaitMs: null } },
    note: 'Supplementary only; owner-gates and GitHub CI remain binding.' };
  const save = () => fs.writeFileSync(path.join(directory, 'result.json'), JSON.stringify(result, null, 2) + '\n');
  let frozen;
  let originMain;
  let lastBatchEnd = null;
  const seenSupervisorIDs = new Set();
  const boundary = async () => {
    const identity = await (deps.inspect ?? inspect)(root);
    if (identity.head !== head || identity.base !== base || identity.clean !== true ||
        (identity.originMain !== undefined && originMain !== undefined && identity.originMain !== originMain))
      throw new Error('HEAD, base, origin/main or clean-tree identity changed');
    if (identity.originMain !== undefined && (!SHA.test(identity.originMain) || !identity.originMain))
      throw new Error('invalid origin/main identity');
    originMain ??= identity.originMain;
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
      const summaryPath = path.join(directory, `batch-${result.batches.length}-summary.jsonl`);
      const timingPath = path.join(directory, `batch-${result.batches.length}-timing.jsonl`);
      if (fs.existsSync(summaryPath)) throw new Error('refusing to overwrite test summary');
      const command = lockCommand(files, summaryPath);
      const batch = { index: result.batches.length, files, command, timeoutMs: remaining, exitCode: null,
        wallMs: null, queueMs: null, executionMs: null, cleanupMs: null, cleanup: 'unknown',
        log: `batch-${result.batches.length}.log`, privateStatus: `batch-${result.batches.length}-private.jsonl`,
        timing: path.basename(timingPath), betweenMs: lastBatchEnd === null ? 0 : now() - lastBatchEnd,
        summary: path.basename(summaryPath) };
      result.batches.push(batch);
      save();
      const batchStart = now();
      const run = await (deps.runBatch ?? runLock)({ root, batch, command, timeoutMs: remaining, signal,
        env: { MADO_NODE_TIMING_PATH: timingPath,
          MADO_HEAVY_LOCK_WAIT_SECS: String(Math.max(1, Math.ceil(remaining / 1000))),
          MADO_HEAVY_LOCK_EXEC_SECS: String(Math.max(1, Math.ceil(remaining / 1000))) } });
      batch.wallMs = now() - batchStart;
      lastBatchEnd = now();
      batch.exitCode = run.exitCode;
      if (run.note) batch.note = run.note;
      fs.writeFileSync(path.join(directory, batch.log), run.output ?? '', { flag: 'wx' });
      fs.writeFileSync(path.join(directory, batch.privateStatus), run.attestation ?? '', { flag: 'wx', mode: 0o600 });
      try {
        const status = readPrivateStatus(run.attestation, run.supervisorPid, seenSupervisorIDs);
        batch.cleanup = status.cleanup;
        batch.commandExit = status.commandExit;
        batch.timedOut = status.timedOut;
        batch.drainExpired = status.drainExpired;
        batch.supervisor = status.supervisor;
        batch.invocationID = status.id;
      } catch (error) { batch.statusError = error.message; }
      save();
      await boundary();
      if (run.exitCode !== 0 || batch.cleanup !== 'complete' || batch.commandExit !== 0 ||
          batch.timedOut !== false || batch.drainExpired !== false || batch.statusError)
        throw new Error(`batch ${batch.index} exit ${run.exitCode}; cleanup ${batch.cleanup}; status ${batch.statusError ?? 'recorded'}`);
      const spec = completeSpec(run.output);
      if (!spec) throw new Error(`batch ${batch.index} incomplete or failed test footer`);
      Object.assign(batch, readFileSummaries(summaryPath, root, files, spec));
      save();
      if (now() > deadline) throw new Error('whole-round budget exhausted');
    }
    await boundary();
    if (now() > deadline) throw new Error('whole-round budget exhausted after final boundary');
    if (result.batches.flatMap(batch => batch.files).length !== frozen.files.length) throw new Error('incomplete batch coverage');
    if (signal?.aborted) throw new Error('cancelled after final batch');
    result.outcome = 'candidate-success';
  } catch (error) { result.reason = error.message; }
  result.elapsedMs = now() - started;
  for (const batch of result.batches) {
    try {
      const report = summarize(parseEvents(fs.readFileSync(path.join(directory, batch.timing), 'utf8')));
      if (!report.complete) throw new Error('incomplete timing events');
      batch.timingComplete = true;
      result.diagnostics.cases.push(...report.cases);
      result.diagnostics.files.push(...report.files);
      result.diagnostics.lastProgress = report.lastProgress;
    } catch (error) {
      batch.timingComplete = false;
      result.diagnostics.warnings.push(`batch ${batch.index}: ${error.message}`);
    }
  }
  result.diagnostics.top15 = [...result.diagnostics.files].sort((a, b) =>
    (b.duration_ms ?? -1) - (a.duration_ms ?? -1)).slice(0, 15);
  result.diagnostics.complete = result.outcome === 'candidate-success' && result.batches.every(batch => batch.timingComplete);
  if (result.outcome === 'candidate-success') {
    const keys = ['tests', 'suites', 'passed', 'failed', 'cancelled', 'skipped', 'todo', 'topLevel'];
    result.diagnostics.counts = Object.fromEntries(keys.map(key => [key,
      result.batches.flatMap(batch => batch.filesCompleted).reduce((sum, item) => sum + item.counts[key], 0)]));
  }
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
if (process.argv[1] && fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url))) {
  try {
    const options = cli(process.argv.slice(2));
    const controller = new AbortController();
    process.on('SIGINT', () => controller.abort());
    process.on('SIGTERM', () => controller.abort());
    options.signal = controller.signal;
    const result = await runBatches(options);
    process.stdout.write(`${result.outcome} attempt=${result.attempt} batches=${result.batches.length} reason=${result.reason ?? 'none'}\n`);
    process.stdout.write(`supplementary Node wall=${result.elapsedMs}ms tests=${result.diagnostics.counts?.tests ?? 'unknown'} timing=${result.diagnostics.complete ? 'complete' : 'incomplete'}\n`);
    for (const batch of result.batches)
      process.stdout.write(`batch ${batch.index}: wall=${batch.wallMs ?? 'unknown'}ms between=${batch.betweenMs}ms files=${batch.files.length} exit=${batch.exitCode ?? 'unknown'}\n`);
    for (const row of result.diagnostics.top15)
      process.stdout.write(`top ${row.duration_ms ?? 'unknown'}ms ${row.file}\n`);
    for (const warning of result.diagnostics.warnings) process.stderr.write(`timing warning: ${warning}\n`);
    process.exitCode = result.outcome === 'candidate-success' ? 0 : 1;
  } catch (error) { process.stderr.write(`node-batches: ${error.message}\n`); process.exitCode = 2; }
}

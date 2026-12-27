#!/usr/bin/env node
// Runs one test command under a deadline and leaves evidence when it hangs (#391). The command's output is copied
// to the terminal and to <out>/test.log. When the deadline passes, the watchdog records `ps` CPU/RSS for the command's
// process tree, samples the test processes (`sample`, then `spindump` when passwordless sudo exists) within a capture
// budget, then sends TERM and, after a grace period, KILL to the command's process group and to every process of the
// tree by pid (swift test starts swiftpm-testing-helper in a process group of its own). The tree is also recorded
// every few seconds while the command runs, so a helper whose parent already exited is still found. Exit status: the
// command's own status, 128+signal when a signal ended it, or 124 when the watchdog ended it.
//
//   node scripts/ci/test-watchdog.mjs --out ci-logs/macui --timeout-seconds 1500 [--deadline-epoch N]
//     [--sample-seconds 10] [--capture-seconds 90] [--grace-seconds 15] [--snapshot-seconds 30] [--no-spindump]
//     [--match 'swiftpm-testing|PackageTests'] -- swift test …
//
// MADO_WATCHDOG_NO_SPINDUMP=1 has the same effect as --no-spindump.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { lastSummary, noTestsReason } from './swift-test-summary.mjs';

export const TIMEOUT_STATUS = 124;
const DEFAULTS = { sampleSeconds: 10, captureSeconds: 90, graceSeconds: 15, snapshotSeconds: 30, spindump: true,
  match: 'swiftpm-testing|PackageTests' };
// Extra time a sample or spindump call gets beyond its sampling duration, to write and symbolicate its report.
const REPORT_SECONDS = 20;

/** Options before `--`, the command after it. Throws on anything it does not understand. */
export function parseArgs(argv, env = process.env) {
  const split = argv.indexOf('--');
  if (split < 0 || split === argv.length - 1) throw Error('usage: test-watchdog.mjs [options] -- <command …>');
  const options = { ...DEFAULTS, command: argv.slice(split + 1) };
  if (env.MADO_WATCHDOG_NO_SPINDUMP === '1') options.spindump = false;
  const flags = argv.slice(0, split);
  const number = (flag, value) => {
    const n = Number(value);
    if (!Number.isFinite(n) || n <= 0) throw Error(`${flag} needs a positive number, got ${value}`);
    return n;
  };
  for (let i = 0; i < flags.length; i += 2) {
    const [flag, value] = [flags[i], flags[i + 1]];
    if (flag === '--no-spindump') { options.spindump = false; i -= 1; continue; }
    if (value === undefined) throw Error(`${flag} needs a value`);
    switch (flag) {
      case '--out': options.out = value; break;
      case '--timeout-seconds': options.timeoutSeconds = number(flag, value); break;
      case '--deadline-epoch': options.deadlineEpoch = number(flag, value); break;
      case '--sample-seconds': options.sampleSeconds = number(flag, value); break;
      case '--capture-seconds': options.captureSeconds = number(flag, value); break;
      case '--grace-seconds': options.graceSeconds = number(flag, value); break;
      case '--snapshot-seconds': options.snapshotSeconds = number(flag, value); break;
      case '--match': options.match = value; break;
      default: throw Error(`unknown option ${flag}`);
    }
  }
  if (!options.out) throw Error('--out is required');
  if (!options.timeoutSeconds && !options.deadlineEpoch) throw Error('--timeout-seconds or --deadline-epoch is required');
  return options;
}

/** Milliseconds until the earlier of the timeout and the absolute deadline (epoch seconds), never below zero. */
export function budgetMs({ timeoutSeconds, deadlineEpoch }, nowMs) {
  const limits = [];
  if (timeoutSeconds) limits.push(timeoutSeconds * 1000);
  if (deadlineEpoch) limits.push(deadlineEpoch * 1000 - nowMs);
  return Math.max(0, Math.min(...limits));
}

/** Every process in `ps -A -o pid=,ppid=,command=` text, as Map pid → { ppid, command }. */
export function parseProcesses(psText) {
  const processes = new Map();
  for (const line of psText.split('\n')) {
    const m = line.match(/^\s*(\d+)\s+(\d+)\s+(.*)$/);
    if (m) processes.set(Number(m[1]), { ppid: Number(m[2]), command: m[3] });
  }
  return processes;
}

/** Pids of `root` and all its descendants, from `ps -A -o pid=,ppid=,command=` text. */
export function processTree(psText, root) {
  const processes = parseProcesses(psText), children = new Map();
  for (const [pid, { ppid }] of processes) {
    if (!children.has(ppid)) children.set(ppid, []);
    children.get(ppid).push(pid);
  }
  const tree = [], queue = [root];
  while (queue.length) {
    const pid = queue.shift();
    if (tree.some(p => p.pid === pid)) continue;
    if (pid !== root && !processes.has(pid)) continue;
    tree.push({ pid, command: processes.get(pid)?.command ?? '' });
    queue.push(...(children.get(pid) ?? []));
  }
  return tree;
}

/** The processes worth sampling: those matching `match`, or the whole tree when none does. */
export function sampleTargets(tree, match) {
  const re = new RegExp(match);
  const matched = tree.filter(p => re.test(p.command));
  return matched.length ? matched : tree;
}

export function exitStatus({ timedOut, code, signal }) {
  if (timedOut) return TIMEOUT_STATUS;
  if (signal) return 128 + (os.constants.signals[signal] ?? 0);
  return code ?? 1;
}

const failedSummary = /^✘ Test run with .* failed after /;
const xctestFailure = /Executed \d+ tests?, with [1-9]\d* failures?/;
const damagedProfile = /^\s*warning: (.+\.profraw): invalid instrumentation profile data/;

/**
 * #1263: one line naming how a finished run ended, from its whole log and the values `exitStatus` gets. A run that
 * timed out, was ended by a signal (its own or one the watchdog received) or never started is incomplete whatever it
 * printed. Then: tests failed (the last Swift Testing summary failed, or XCTest counted a failure); incomplete (no
 * complete passing summary, the #1258 rule); tests passed (exit 0); tests passed but `llvm-profdata merge` failed,
 * naming the damaged profiles; tests passed, then the command failed. `(exit N)` is always the watchdog's status.
 */
export function outcome({ log = '', code, signal, timedOut, error }) {
  const status = exitStatus({ timedOut, code, signal });
  if (timedOut) return `incomplete: the deadline passed (exit ${status})`;
  if (signal) return `incomplete: ended by ${signal} (exit ${status})`;
  if (error) return `incomplete: the command did not start (exit ${status})`;
  const lines = log.split('\n').map(line => line.replace(/\r$/, ''));
  const last = lastSummary(lines);
  if ((last !== undefined && failedSummary.test(last)) || lines.some(line => xctestFailure.test(line)))
    return `tests failed (exit ${status})`;
  const reason = noTestsReason(lines);
  if (reason) return `incomplete: ${reason} (exit ${status})`;
  if (status === 0) return 'tests passed (exit 0)';
  if (lines.some(line => line.includes('error: terminated(') && line.includes('llvm-profdata merge'))) {
    const profiles = [...new Set(lines.map(line => damagedProfile.exec(line)?.[1]).filter(Boolean)
      .map(file => path.basename(file)))];
    return `tests passed, coverage merge failed (exit ${status})${profiles.length ? `: ${profiles.join(', ')}` : ''}`;
  }
  return `tests passed, then the command failed (exit ${status})`;
}

export const defaultRun = (cmd, args, options = {}) =>
  spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, ...options });
const LIST = ['-A', '-o', 'pid=,ppid=,command='];
const failed = result => result.error || result.status !== 0;
const describe = (what, result) => `${what} failed (status ${result.status ?? 'none'}` +
  `${result.signal ? `, ${result.signal}` : ''}${result.error ? `, ${result.error.message}` : ''})` +
  `${(result.stderr ?? '').trim() ? `: ${result.stderr.trim()}` : ''}`;

/**
 * Records and samples the hung tree into <out>/stacks within `captureSeconds`, and returns the paths it wrote, the
 * tree it found and the captures it skipped. `known` holds processes seen by earlier snapshots; one is kept only
 * while `ps` still lists it with the same command, so a reused pid is never signalled.
 */
function* diagnosticSteps({ root, known = [], out, sampleSeconds, captureSeconds, spindump = true, match,
  log, now = Date.now, onTree }) {
  const started = now();
  const left = () => captureSeconds * 1000 - (now() - started);
  const dir = path.join(out, 'stacks');
  fs.mkdirSync(dir, { recursive: true });
  const written = [], skipped = [], notes = [];
  const listing = yield ['ps', LIST, { timeout: 10_000 }];
  let tree;
  if (failed(listing)) {
    // Without a process list only the command's own group can be signalled.
    const note = `${describe('ps', listing)}; only the command's process group will be signalled`;
    log(`watchdog: ${note}`);
    notes.push(note);
    tree = [{ pid: root, command: '' }];
  } else {
    tree = processTree(listing.stdout, root);
    const current = parseProcesses(listing.stdout);
    for (const p of known)
      if (!tree.some(t => t.pid === p.pid) && current.get(p.pid)?.command === p.command) tree.push(p);
  }
  onTree?.(tree);
  const psFile = path.join(dir, 'ps.txt');
  const rows = [];
  for (const p of tree) {
    const row = yield ['ps', ['-o', 'pid=,ppid=,%cpu=,rss=,etime=,state=,command=', '-p', String(p.pid)], { timeout: 10_000 }];
    if (!failed(row) && row.stdout.trim()) rows.push(row.stdout.trim());
  }
  fs.writeFileSync(psFile, ['PID PPID %CPU RSS(KB) ELAPSED STATE COMMAND', ...rows, ...notes.map(n => `# ${n}`)].join('\n') + '\n');
  written.push(psFile);

  const targets = sampleTargets(tree, match);
  // A capture starts only when its whole sampling duration fits in what is left, and is cut off at that budget.
  function* capture(label, cmd, args, file, start) {
    if (left() < (sampleSeconds + 1) * 1000) { skipped.push(label); return; }
    log(`watchdog: ${start}`);
    const result = yield [cmd, args, { timeout: Math.min((sampleSeconds + REPORT_SECONDS) * 1000, left()) }];
    if (fs.existsSync(file)) written.push(file);
    else log(`watchdog: ${describe(label, result)}, no report written`);
  }
  for (const { pid, command } of targets) {
    const file = path.join(dir, `sample-${pid}.txt`);
    yield* capture(`sample ${pid}`, 'sample', [String(pid), String(sampleSeconds), '-file', file], file,
      `sampling ${pid} for ${sampleSeconds} s: ${command}`);
  }
  if (!spindump) log('watchdog: spindump disabled');
  else if (left() < (sampleSeconds + 1) * 1000) skipped.push(...targets.map(({ pid }) => `spindump ${pid}`));
  else if (failed(yield ['sudo', ['-n', 'true'], { timeout: 5_000 }])) log('watchdog: no passwordless sudo, spindump skipped');
  else for (const { pid } of targets) {
    const file = path.join(dir, `spindump-${pid}.txt`);
    yield* capture(`spindump ${pid}`, 'sudo', ['-n', 'spindump', String(pid), String(sampleSeconds), '-file', file], file,
      `spindump of ${pid} for ${sampleSeconds} s`);
  }
  if (skipped.length) log(`watchdog: capture budget of ${captureSeconds} s spent; skipped ${skipped.join(', ')}`);
  return { written, tree, skipped };
}

// Retain the synchronous API used by the pure diagnostic tests. Runtime capture
// drives the same steps asynchronously so signals can interrupt ps/sample too.
export function captureDiagnostics(options) {
  const steps = diagnosticSteps(options), run = options.run ?? defaultRun;
  let step = steps.next();
  while (!step.done) step = steps.next(run(...step.value));
  return step.value;
}

function runAsync(cmd, args, { timeout, signal } = {}) {
  if (signal?.aborted) return Promise.resolve({ status: null, error: Error('diagnostic operation interrupted') });
  return new Promise(resolve => {
    // A diagnostic command has its own group so abort also stops any subprocess
    // it started, without signalling the watchdog supervising the Swift group.
    const child = spawn(cmd, args, { detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '', error, timer;
    const stop = () => {
      error ??= Error('diagnostic operation interrupted or timed out');
      if (child.pid !== undefined) {
        try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
        try { process.kill(child.pid, 'SIGKILL'); } catch { /* already gone */ }
      }
    };
    for (const [stream, append] of [[child.stdout, chunk => { stdout += chunk; }], [child.stderr, chunk => { stderr += chunk; }]])
      stream.on('data', chunk => {
        append(chunk);
        if (stdout.length + stderr.length > 64 * 1024 * 1024) stop();
      });
    child.once('error', reason => { error = reason; });
    child.once('close', (status, childSignal) => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', stop);
      resolve({ status, signal: childSignal, error, stdout, stderr });
    });
    signal?.addEventListener('abort', stop, { once: true });
    if (signal?.aborted) stop();
    if (timeout) timer = setTimeout(stop, timeout);
  });
}

async function captureAsync(options, run, signal) {
  const steps = diagnosticSteps(options);
  let step = steps.next();
  while (!step.done) {
    if (signal.aborted) return null;
    const [cmd, args, opts] = step.value;
    const result = await run(cmd, args, { ...opts, signal });
    if (signal.aborted) return null;
    step = steps.next(result);
  }
  return step.value;
}

const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

export async function watch(options, { log = line => process.stderr.write(`${line}\n`), now = Date.now,
  run = defaultRun } = {}) {
  fs.mkdirSync(options.out, { recursive: true });
  const logFile = fs.createWriteStream(path.join(options.out, 'test.log'));
  const budget = budgetMs(options, now());
  log(`watchdog: ${options.command.join(' ')} (deadline in ${Math.round(budget / 1000)} s, log ${options.out}/test.log)`);
  const child = spawn(options.command[0], options.command.slice(1), { detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
  for (const [stream, sink] of [[child.stdout, process.stdout], [child.stderr, process.stderr]])
    stream.on('data', chunk => { sink.write(chunk); logFile.write(chunk); });
  const runtimeRun = run === defaultRun ? runAsync : async (...args) => run(...args);
  const background = new AbortController();
  let timedOut = false, interrupted, timeoutCleanup, interruptCleanup, snapshotPending;
  const known = new Map(), owned = new Map();
  const remember = tree => { for (const p of tree) if (p.pid !== child.pid) known.set(p.pid, p); };
  const snapshot = setInterval(() => {
    if (snapshotPending || background.signal.aborted || child.pid === undefined) return;
    snapshotPending = runtimeRun('ps', LIST, { timeout: 10_000, signal: background.signal }).then(listing => {
      if (!failed(listing) && !background.signal.aborted) remember(processTree(listing.stdout, child.pid));
    }).finally(() => { snapshotPending = null; });
  }, options.snapshotSeconds * 1000);
  const pids = () => [...owned.keys()];
  const signalOwned = name => {
    if (child.pid === undefined) return;
    for (const target of [-child.pid, ...pids()]) { try { process.kill(target, name); } catch { /* already gone */ } }
  };
  const workAlive = () => pids().some(alive) || (child.pid !== undefined && (alive(child.pid) || alive(-child.pid)));
  const kill = () => {
    if (!workAlive()) return;
    log('watchdog: sending KILL');
    signalOwned('SIGKILL');
  };
  const terminate = async (graceSeconds, interruptedPath = false) => {
    log('watchdog: sending TERM');
    signalOwned('SIGTERM');
    const until = Date.now() + graceSeconds * 1000;
    while (workAlive() && Date.now() < until) {
      if (interrupted && !interruptedPath) return;
      await sleep(25);
    }
    if (interrupted && !interruptedPath) return;
    kill();
    // Reaping is asynchronous on macOS. Keep ownership until the observed
    // processes disappear, with one second reserved inside the parent grace.
    const reapedBy = Date.now() + 1000;
    while (workAlive() && Date.now() < reapedBy) await sleep(25);
    const survivors = pids().filter(alive);
    if (survivors.length) log(`watchdog: still alive after KILL: ${survivors.join(', ')}`);
  };
  const timer = setTimeout(() => {
    if (interrupted) return;
    timedOut = true;
    clearInterval(snapshot);
    log(`watchdog: deadline passed after ${Math.round(budget / 1000)} s; capturing diagnostics`);
    timeoutCleanup = (async () => {
      const capture = await captureAsync({ root: child.pid, known: [...known.values()], out: options.out,
        sampleSeconds: options.sampleSeconds, captureSeconds: options.captureSeconds, spindump: options.spindump,
        match: options.match, log, now, onTree: remember }, runtimeRun, background.signal);
      if (!capture || interrupted) return;
      for (const p of capture.tree) if (p.pid !== child.pid) owned.set(p.pid, p);
      log(`watchdog: wrote ${capture.written.join(', ')}`);
      await terminate(options.graceSeconds);
    })();
  }, budget);

  const handlers = new Map();
  for (const name of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    const handler = () => {
      if (interrupted) return; // First signal commits the status and one cleanup.
      interrupted = name;
      clearTimeout(timer);
      clearInterval(snapshot);
      background.abort();
      log(`watchdog: received ${name}; terminating owned work`);
      interruptCleanup = (async () => {
        // Enumerate before TERM can orphan a detached helper. This independent
        // bounded query is not cancelled with the interrupted diagnostic work.
        // Ownership collection must not re-enter a slow PATH diagnostic wrapper
        // that was just aborted. macOS and the CI Unix hosts provide /bin/ps.
        const listing = await runtimeRun('/bin/ps', LIST, { timeout: 1000 });
        if (!failed(listing) && child.pid !== undefined) {
          const current = parseProcesses(listing.stdout);
          for (const p of processTree(listing.stdout, child.pid))
            if (p.pid !== child.pid) owned.set(p.pid, p);
          for (const p of [...known.values(), ...owned.values()]) {
            if (current.get(p.pid)?.command === p.command) owned.set(p.pid, p);
            else owned.delete(p.pid);
          }
        } else {
          // The full process table can fail while per-PID access still works.
          // Validate all remembered identities in one bounded batch, never one
          // timeout per process, so interruption stays inside the parent grace.
          const candidates = new Map([...known, ...owned]);
          owned.clear();
          if (candidates.size) {
            const perPid = await runtimeRun('/bin/ps', ['-p', [...candidates.keys()].join(','),
              '-o', 'pid=,ppid=,command='], { timeout: 1000 });
            if (!failed(perPid)) {
              const current = parseProcesses(perPid.stdout);
              for (const p of candidates.values())
                if (current.get(p.pid)?.command === p.command) owned.set(p.pid, p);
              log('watchdog: full interrupt process query failed; validated remembered descendants by PID');
            } else log('watchdog: unverified ownership after full and per-PID query failures; terminating root group only');
          } else log('watchdog: unverified ownership after process query failure; no remembered descendants, terminating root group only');
        }
        // The heavy-lock parent allows ten seconds after forwarding TERM. Its
        // interrupt path must not wait the ordinary fifteen-second timeout grace.
        await terminate(Math.min(options.graceSeconds, 2), true);
      })();
    };
    handlers.set(name, handler);
    process.on(name, handler);
  }
  const result = await new Promise(resolve => {
    child.on('error', error => resolve({ code: 127, error }));
    child.on('close', (code, signal) => resolve({ code, signal }));
  });
  clearTimeout(timer);
  clearInterval(snapshot);
  if (timeoutCleanup) await timeoutCleanup;
  if (interruptCleanup) await interruptCleanup;
  background.abort();
  if (snapshotPending) await snapshotPending;
  if (!timedOut && !interrupted && child.pid !== undefined && alive(-child.pid)) {
    // The command finished but left members of its process group behind; they must not outlive the step.
    log('watchdog: command exited; killing what is left of its process group');
    try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
  }
  await new Promise(resolve => logFile.end(resolve));
  for (const [name, handler] of handlers) process.removeListener(name, handler);
  if (result.error) log(`watchdog: cannot start ${options.command[0]}: ${result.error.message}`);
  const ended = { timedOut, ...result, ...(interrupted ? { signal: interrupted } : {}) };
  const status = exitStatus(ended);
  // #1263: read only after the log stream has ended, so the whole log is there.
  let text = '';
  try { text = fs.readFileSync(path.join(options.out, 'test.log'), 'utf8'); } catch { /* no log: nothing printed */ }
  log(`watchdog: outcome: ${outcome({ log: text, ...ended })}`);
  log(`watchdog: exit ${status}${timedOut ? ' (timed out)' : ''}`);
  return status;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  let options;
  try { options = parseArgs(process.argv.slice(2)); } catch (error) {
    process.stderr.write(`${error.message}\n`);
    process.exit(2);
  }
  process.exitCode = await watch(options);
}

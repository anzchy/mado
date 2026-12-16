import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

const finished = new Set(['pass', 'fail', 'skip', 'todo']);
const allowed = new Set(['start', ...finished, 'summary']);
const nonnegative = value => typeof value === 'number' && Number.isFinite(value) && value >= 0;
const countKeys = ['tests', 'suites', 'passed', 'failed', 'cancelled', 'skipped', 'todo'];

function matchesCounts(summary, rows) {
  if (!summary || !Object.hasOwn(summary, 'counts')) return true;
  const counts = summary.counts;
  if (!counts || typeof counts !== 'object' || countKeys.some(key => !Number.isSafeInteger(counts[key]) || counts[key] < 0)) return false;
  if (counts.tests !== counts.passed + counts.failed + counts.cancelled + counts.skipped + counts.todo) return false;
  const tests = rows.filter(row => row.kind === 'test');
  const suites = rows.filter(row => row.kind === 'suite');
  if (tests.length !== counts.tests || suites.length !== counts.suites || rows.length !== tests.length + suites.length) return false;
  if (counts.topLevel !== undefined && (!Number.isSafeInteger(counts.topLevel) || counts.topLevel !== rows.filter(row => row.nesting === 0).length)) return false;
  return tests.filter(row => row.result === 'pass').length === counts.passed &&
    tests.filter(row => row.result === 'fail').length === counts.failed + counts.cancelled &&
    tests.filter(row => row.result === 'skip').length === counts.skipped &&
    tests.filter(row => row.result === 'todo').length === counts.todo &&
    summary.success === (counts.failed + counts.cancelled === 0);
}

export function parseEvents(text) {
  const events = [];
  let parseError = !text.endsWith('\n');
  const lines = text.split('\n');
  for (const line of lines) {
    if (!line.trim()) continue;
    try {
      const value = JSON.parse(line);
      if (!value || typeof value !== 'object' || !allowed.has(value.type)) throw new Error('invalid event');
      events.push(value);
    } catch { parseError = true; break; }
  }
  events.parseError = parseError;
  return events;
}

export function summarize(events, { baseline, budgetMs = 1800000, warningMs = 0, observations = {} } = {}) {
  if (!Array.isArray(events)) throw new Error('events must be an array');
  const fileMap = new Map(), cases = [];
  const summaryEvents = events.filter(e => e.type === 'summary' && e.file === undefined);
  const terminal = summaryEvents.length === 1 && events.at(-1) === summaryEvents[0] && !events.parseError;
  const summary = terminal ? summaryEvents[0] : null;
  const fileSummaries = new Map();
  const entryByIndex = new Map(), segments = [];
  let pending = [], hasFileSummaries = false;
  let lastProgress = null, failed = false, valid = true, resultCount = 0;
  const starts = new Map(), results = new Map();
  const occurrences = new Map();
  // With --test-concurrency=1, each file summary closes precisely one test-entry run.
  // Its preceding results may name imported definition files; they still belong to that entry.
  for (const [index, e] of events.entries()) {
    if (e?.type === 'summary' && typeof e.file === 'string') {
      hasFileSummaries = true;
      if (!e.file || fileSummaries.has(e.file) || !Object.hasOwn(e, 'counts')) valid = false;
      fileSummaries.set(e.file, e.duration_ms);
      for (const pendingIndex of pending) entryByIndex.set(pendingIndex, e.file);
      segments.push({ summary: e, indices: pending });
      pending = [];
    } else if (e?.type === 'start' || finished.has(e?.type)) {
      pending.push(index);
    }
  }
  if (hasFileSummaries && pending.length) valid = false;
  const rowsByIndex = new Map();
  for (const [index, e] of events.entries()) {
    if (!e || !allowed.has(e.type)) { valid = false; continue; }
    if (e.type === 'summary') {
      if (!nonnegative(e.duration_ms) || typeof e.success !== 'boolean' ||
          (e.file !== undefined && (typeof e.file !== 'string' || !e.file))) valid = false;
      continue;
    }
    if (typeof e.file !== 'string' || !e.file || typeof e.name !== 'string' || !e.name ||
        !Number.isInteger(e.nesting) || e.nesting < 0 || (finished.has(e.type) && !nonnegative(e.duration_ms))) valid = false;
    const entryFile = hasFileSummaries ? entryByIndex.get(index) : e.file;
    if (hasFileSummaries && !entryFile) valid = false;
    const key = JSON.stringify([entryFile, e.file, e.name, e.nesting]);
    if (e.type === 'start') starts.set(key, (starts.get(key) ?? 0) + 1);
    if (finished.has(e.type)) { results.set(key, (results.get(key) ?? 0) + 1); resultCount++; }
    if (e.type === 'start' || finished.has(e.type)) {
      if (typeof e.file === 'string' && typeof e.name === 'string') lastProgress = { file: e.file, name: e.name, type: e.type };
    }
    if (!finished.has(e.type)) continue;
    if (e.type === 'fail') failed = true;
    if (typeof e.file !== 'string' || typeof e.name !== 'string' || !Number.isInteger(e.nesting) || e.nesting < 0) continue;
    const duration = nonnegative(e.duration_ms) ? e.duration_ms : null;
    if (e.kind !== undefined && e.kind !== 'test' && e.kind !== 'suite') valid = false;
    const occurrenceKey = JSON.stringify([entryFile, e.file, e.name, e.nesting, e.kind ?? null]);
    const occurrence = (occurrences.get(occurrenceKey) ?? 0) + 1;
    occurrences.set(occurrenceKey, occurrence);
    const row = { file: e.file, entryFile, name: e.name, nesting: e.nesting, duration_ms: duration, exclusive_ms: duration,
      result: e.type, kind: e.kind ?? null, occurrence };
    if (e.type === 'skip' || e.type === 'todo') row.reason = typeof e.reason === 'string' && e.reason.length ? e.reason : null;
    if (e.type === 'todo' && e.todoFailed === true) row.todoFailed = true;
    cases.push(row);
    rowsByIndex.set(index, row);
    if (!fileMap.has(entryFile)) fileMap.set(entryFile, []);
    fileMap.get(entryFile).push(row);
  }
  if (starts.size && [...starts].some(([key, count]) => results.get(key) !== count)) valid = false;
  if (starts.size && [...results].some(([key, count]) => starts.get(key) !== count)) valid = false;
  if (summary?.success === true && failed) valid = false;
  if (!matchesCounts(summary, cases)) valid = false;
  for (const segment of segments) {
    const rows = segment.indices.map(index => rowsByIndex.get(index)).filter(Boolean);
    if (!matchesCounts(segment.summary, rows)) valid = false;
  }
  // Node emits child results before parent results. A parent owns the child wall time;
  // subtract only direct children for exclusive case timing, never sum parent and child.
  for (const rows of fileMap.values()) {
    const stack = [];
    for (const row of [...rows].reverse()) {
      while (stack.length && stack.at(-1).nesting >= row.nesting) stack.pop();
      if (stack.length && row.duration_ms !== null && stack.at(-1).duration_ms !== null)
        stack.at(-1).exclusive_ms = Math.max(0, stack.at(-1).exclusive_ms - row.duration_ms);
      stack.push(row);
    }
  }
  const baselineFiles = new Map((baseline?.files ?? []).map(x => [x.file, x.duration_ms]));
  const files = [...fileMap].map(([file, rows]) => {
    // Sum only top-level tests. Node's file wrapper is one such result in a multi-file run.
    const top = rows.filter(x => x.nesting === Math.min(...rows.map(y => y.nesting)));
    const measured = top.every(x => x.duration_ms !== null);
    const duration_ms = fileSummaries.get(file) ?? (measured ? top.reduce((sum, x) => sum + x.duration_ms, 0) : null);
    const prior = baselineFiles.get(file);
    return { file, duration_ms, delta_ms: duration_ms !== null && nonnegative(prior) ? duration_ms - prior : null,
      warning: duration_ms !== null && nonnegative(prior) && duration_ms - prior > warningMs };
  }).sort((a, b) => (b.duration_ms ?? -1) - (a.duration_ms ?? -1));
  const complete = Boolean(summary && valid && resultCount > 0 && nonnegative(summary.duration_ms) && typeof summary.success === 'boolean');
  const duration_ms = complete ? summary.duration_ms : null;
  const known = key => nonnegative(observations[key]) && (key !== 'processStarts' || Number.isInteger(observations[key])) ? observations[key] : null;
  return { schemaVersion: 1, complete, failed: failed || summary?.success === false,
    exitCode: failed || summary?.success === false ? 1 : complete ? 0 : null,
    parseError: Boolean(events.parseError), duration_ms, headroom_ms: duration_ms === null ? null : budgetMs - duration_ms,
    budgetWarning: duration_ms !== null && duration_ms > budgetMs, counts: complete ? summary.counts ?? null : null,
    lastProgress, files, cases, observations: { processStarts: known('processStarts'), activeWaitMs: known('activeWaitMs'), lockWaitMs: known('lockWaitMs') } };
}

export function summarizeSpecLog(text, { budgetMs = 1800000 } = {}) {
  if (typeof text !== 'string') throw new Error('spec log must be text');
  const keys = ['tests', 'suites', 'pass', 'fail', 'cancelled', 'skipped', 'todo', 'duration_ms'];
  const totals = {};
  let valid = text.endsWith('\n');
  for (const key of keys) {
    const values = [...text.matchAll(new RegExp(`^ℹ ${key} ([0-9]+(?:\\.[0-9]+)?)$`, 'gm'))];
    if (values.length !== 1) { valid = false; continue; }
    totals[key] = Number(values[0][1]);
  }
  valid &&= totals.tests > 0 && totals.pass + totals.fail + totals.cancelled + totals.skipped + totals.todo === totals.tests;
  const footerStart = text.indexOf('ℹ tests ');
  const durationLine = `ℹ duration_ms ${totals.duration_ms}`;
  const durationStart = text.indexOf(durationLine, footerStart);
  if (footerStart < 0 || durationStart < 0) valid = false;
  const rows = footerStart < 0 ? [] : [...text.slice(0, footerStart).matchAll(/^ *([✔✖﹣⚠]) (.+) \([0-9]+(?:\.[0-9]+)?ms\)(?: # (.*))?$/gm)];
  const rowCount = kind => rows.filter(match => {
    const mark = match[1], todo = mark === '⚠' || match[3]?.startsWith('TODO');
    if (kind === 'todo') return todo;
    if (kind === 'skip') return mark === '﹣' && !todo;
    if (kind === 'fail') return mark === '✖' && !todo;
    return mark === '✔' && !todo;
  }).length;
  valid &&= rows.length === totals.tests + totals.suites && rowCount('pass') === totals.pass + totals.suites &&
    rowCount('fail') === totals.fail + totals.cancelled && rowCount('skip') === totals.skipped && rowCount('todo') === totals.todo;
  const trailing = durationStart < 0 ? '' : text.slice(durationStart + durationLine.length);
  const failureDetails = /^\n✖ failing tests:\n\n[\s\S]*^test at .+\n[✖⚠] .+ \([0-9]+(?:\.[0-9]+)?ms\)(?: # TODO)?\n/m.test(trailing);
  valid &&= trailing === '\n' || trailing === '\n\n' ||
    ((totals.fail > 0 || totals.cancelled > 0 || totals.todo > 0) && trailing.endsWith('\n') && failureDetails);
  const progress = [...text.matchAll(/^[✔✖﹣] (.+?) \([0-9.]+ms\)$/gm)].at(-1);
  const complete = Boolean(valid);
  const duration_ms = complete ? totals.duration_ms : null;
  return { schemaVersion: 1, source: 'historical-spec', complete, failed: complete ? totals.fail > 0 || totals.cancelled > 0 : null,
    exitCode: null, parseError: false, duration_ms, headroom_ms: complete ? budgetMs - duration_ms : null,
    budgetWarning: complete && duration_ms > budgetMs, lastProgress: progress ? { file: null, name: progress[1], type: 'spec-result' } : null,
    files: [], cases: [], observations: { processStarts: null, activeWaitMs: null, lockWaitMs: null } };
}

function usage() {
  throw new Error('usage: node scripts/perf/node-timing.mjs <events.ndjson> [--spec-log] [--baseline report.json] [--budget-ms N] [--warning-ms N] [--observations observations.json] [--out report.json]');
}
function command(argv) {
  if (!argv.length || argv[0].startsWith('--')) usage();
  const input = argv.shift();
  const specLog = argv[0] === '--spec-log';
  if (specLog) argv.shift();
  const args = {};
  while (argv.length) {
    const flag = argv.shift(), value = argv.shift();
    if (!['--baseline', '--budget-ms', '--warning-ms', '--observations', '--out'].includes(flag) || value === undefined || flag in args) usage();
    args[flag] = value;
  }
  const budgetMs = args['--budget-ms'] === undefined ? 1800000 : Number(args['--budget-ms']);
  if (!nonnegative(budgetMs)) usage();
  const warningMs = args['--warning-ms'] === undefined ? 0 : Number(args['--warning-ms']);
  if (!nonnegative(warningMs)) usage();
  const report = specLog ? summarizeSpecLog(fs.readFileSync(input, 'utf8'), { budgetMs }) : summarize(parseEvents(fs.readFileSync(input, 'utf8')), {
    baseline: args['--baseline'] ? JSON.parse(fs.readFileSync(args['--baseline'], 'utf8')) : undefined,
    budgetMs, warningMs, observations: args['--observations'] ? JSON.parse(fs.readFileSync(args['--observations'], 'utf8')) : undefined,
  });
  const output = JSON.stringify(report, null, 2) + '\n';
  if (args['--out']) fs.writeFileSync(args['--out'], output, { flag: 'wx' });
  else process.stdout.write(output);
  process.stderr.write(`Node timing: ${report.complete ? `${report.duration_ms} ms` : 'incomplete'}, ${report.files.length} files; top ${Math.min(report.files.length, 15)}:\n`);
  for (const row of report.files.slice(0, 15)) process.stderr.write(`  ${row.duration_ms ?? 'unknown'} ms ${row.file}${row.delta_ms === null ? '' : ` (${row.delta_ms >= 0 ? '+' : ''}${row.delta_ms} ms)`}${row.warning ? ' WARNING' : ''}\n`);
  if (report.budgetWarning) process.stderr.write('WARNING: budget exceeded\n');
  // This offline diagnostic never stands in for the tested command's exit status.
}
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync.native(process.argv[1])).href) {
  try { command(process.argv.slice(2)); }
  catch (error) { process.stderr.write(`${error.message}\n`); process.exitCode = 2; }
}

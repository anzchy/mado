#!/usr/bin/env node
// A read-only view. Only owner-gates and its normal evidence consumers decide the verdict.
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const sha = /^[a-f0-9]{40}$/i;
const keys = new Set(['head', 'swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests-retained',
  'apptests-hosted', 'apptests', 'node', 'source-scans', 'ledger', 'diffcheck', 'design', 'tdd-separation']);

function laneCode(key, value) {
  if (['swift', 'lcov'].includes(key) && value === 'skipped (no native inputs)') return 'skipped';
  if (['apptests-retained', 'apptests-hosted', 'node'].includes(key) && /^skipped \([^)]+\)$/.test(value)) return 'skipped';
  if (key === 'apptests' && value === 'skip (no App-facing change)') return 'skipped';
  const [code, ...details] = value.split(' ');
  if (!/^(0|[1-9]\d{0,2})$/.test(code) || Number(code) > 255) return null;
  const detail = details.join(' ');
  if (key === 'apptests-retained') {
    const match = /^(\d+)\/(\d+)( skipped-permission=2)?$/.exec(detail);
    if (!match || +match[2] > +match[1] || (code === '0' && (+match[1] === 0 || +match[2] !== 0))) return null;
  } else if (key === 'source-scans') {
    if (!/^files=.+$/.test(detail)) return null;
  } else if (details.length && !(key === 'apptests' && detail === 'skipped-permission=2')) return null;
  return Number(code);
}

// Parse each read from scratch. A truncation or replacement must revoke old stage results.
export function snapshot(text, expected) {
  const view = { diagnosticOnly: true, state: 'waiting', swift: 'pending', lcov: 'pending', failures: {} };
  const invalid = { diagnosticOnly: true, state: 'invalid', swift: 'invalid', lcov: 'invalid', failures: {} };
  if (!sha.test(expected)) return invalid;
  const seen = new Set();
  const lines = text.split(/\r?\n/);
  lines.pop(); // Unterminated tail belongs to the writer.
  for (const line of lines) {
    if (!line.trim()) continue;
    if (view.state === 'done' || /^\s*(?:owner-gates: refused:|refused:|result\s*=\s*no evidence)/.test(line)) return invalid;
    if (view.state === 'waiting') {
      if (!line.startsWith('head=') || line.slice(5).toLowerCase() !== expected.toLowerCase()) return invalid;
      view.state = 'running';
      view.head = expected;
      seen.add('head');
      continue;
    }
    if (line === 'DONE') {
      view.state = 'done';
      continue;
    }
    // Ignore context (load, logs, failure facts and reruns). Only primary lane records count.
    // Recognize case variants so the exact spelling check below rejects them as malformed.
    const key = line.match(/^\s*([\w-]+)\s*=/)?.[1].toLowerCase();
    if (!keys.has(key)) continue;
    if (seen.has(key) || !line.startsWith(key + '=')) return invalid;
    seen.add(key);
    const value = line.slice(key.length + 1);
    if (key === 'tdd-separation') {
      view.advisory = value;
      continue;
    }
    const code = laneCode(key, value);
    if (code === null) return invalid;
    if (key === 'swift' || key === 'lcov') view[key] = code === 'skipped' ? 'skipped' : code ? 'fail' : 'pass';
    if (typeof code === 'number' && code !== 0) view.failures[key] = code;
  }
  return view;
}

async function main([file, flag, expected, watch, ms, ...extra]) {
  if (!file || flag !== '--head' || !sha.test(expected) || extra.length ||
      (watch !== undefined && (watch !== '--watch' || !/^[1-9]\d*$/.test(ms) || !Number.isSafeInteger(Number(ms))))) {
    console.error('usage: node scripts/perf/gate-progress.mjs <summary.txt> --head <40-hex> [--watch <timeout-ms>]');
    return 2;
  }
  const deadline = performance.now() + Number(ms);
  let previous;
  while (true) {
    let text = '';
    try {
      text = readFileSync(file, 'utf8');
    } catch (error) {
      if (error.code !== 'ENOENT') {
        console.error(error.message);
        return 2;
      }
    }
    const view = snapshot(text, expected);
    const line = JSON.stringify(view);
    if (previous !== line) console.log(line);
    previous = line;
    if (view.state === 'invalid') return 2;
    if (!watch || view.state === 'done') return 0;
    const remaining = deadline - performance.now();
    if (remaining <= 0) {
      console.log(JSON.stringify({ ...view, state: 'timeout' }));
      return 124;
    }
    await delay(Math.min(500, remaining));
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = await main(process.argv.slice(2));
}

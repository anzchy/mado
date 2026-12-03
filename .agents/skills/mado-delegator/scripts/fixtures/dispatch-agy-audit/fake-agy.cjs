#!/usr/bin/env node
// #1005 offline agy for agy-audit-run.sh. Never the real agy: tests set MADO_AGY_BIN to this file (or a bin/agy link).
// MADO_FAKE_AGY (JSON scenario) and MADO_FAKE_AGY_LOG (JSON lines). At start it appends
// {argv, cwd, startedExisted, startedText, logExisted} for the report the settings allow it to write (`write_file(<report>)` in
// the --settings file; scenario.reportPath otherwise). Then, after `holdUntil` (a file) exists, it writes the report
// per `report` ('valid' by default, 'none', or literal text), prints agy-out / agy-err and exits with `exit` (0).
// A 'valid' report takes its Report-Task from the prompt (-p), the head from `head7` or the first 40-hex sha in the
// prompt, and its STAGE1 line from `stage1` or the stage-1 reports the settings allow it to read.
const fs = require('node:fs');
const path = require('node:path');

const scenario = JSON.parse(process.env.MADO_FAKE_AGY || '{}');
const argv = process.argv.slice(2);
const opt = name => { const i = argv.indexOf(name); return i >= 0 && i + 1 < argv.length ? argv[i + 1] : undefined; };
let allow = [];
try { allow = JSON.parse(fs.readFileSync(opt('--settings'), 'utf8')).permissions.allow || []; } catch { allow = []; }
const target = action => allow.map(e => new RegExp(`^${action}\\((.*)\\)$`).exec(e)).filter(Boolean).map(m => m[1]);
const report = target('write_file')[0] || scenario.reportPath;
const started = report ? `${report}.started` : undefined;
const startedExisted = Boolean(started && fs.existsSync(started));
const entry = { argv, cwd: process.cwd(), startedExisted, startedText: startedExisted ? fs.readFileSync(started, 'utf8') : null,
  logExisted: Boolean(report && fs.existsSync(`${report}.log`)) };
if (process.env.MADO_FAKE_AGY_LOG) fs.appendFileSync(process.env.MADO_FAKE_AGY_LOG, JSON.stringify(entry) + '\n');

if (scenario.holdUntil) {
  const until = Date.now() + 120000;
  const cell = new Int32Array(new SharedArrayBuffer(4));
  while (!fs.existsSync(scenario.holdUntil) && Date.now() < until) Atomics.wait(cell, 0, 0, 20);
}

const prompt = opt('-p') || '';
const kind = scenario.report === undefined ? 'valid' : scenario.report;
if (report && kind !== 'none') {
  let text = kind;
  if (kind === 'valid') {
    const task = (/^Report-Task: (\S+)$/m.exec(prompt) || [])[1] || 'unknown';
    const head7 = scenario.head7 || ((/\b[0-9a-f]{40}\b/.exec(prompt) || [''])[0].slice(0, 7)) || 'unknown';
    const reads = target('read_file');
    const base = dir => path.basename(reads.find(p => p.includes(`${path.sep}${dir}${path.sep}`)) || 'unknown');
    const stage1 = scenario.stage1 || `gpt=${base('gpt-auditor')} opus=${base('opus-auditor')}`;
    text = [`# agy-auditor final report`, `VERDICT APPROVE @ ${head7}`, `Report-Task: ${task}`, `STAGE1 ${stage1}`, '',
      '| # | Source | Severity | Status | Evidence |', '|---|---|---|---|---|', '', 'COUNT C0 H0 M0 L0 BLOCKING C0 H0', ''].join('\n');
  }
  fs.writeFileSync(report, text);
}
process.stdout.write('agy-out\n');
process.stderr.write('agy-err\n');
process.exit(Number(scenario.exit || 0));

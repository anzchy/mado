#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');
const root = process.cwd();
const mode = process.env.FAKE_BATCH_MODE || 'ok';
if (mode === 'hang') Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
const files = process.argv.slice(2).filter(arg => arg.endsWith('.test.mjs'));
fs.appendFileSync(path.join(root, '.build', 'invocations.jsonl'), JSON.stringify({ mode, files, args: process.argv.slice(2) }) + '\n');
const index = fs.readFileSync(path.join(root, '.build', 'invocations.jsonl'), 'utf8').trim().split('\n').length;
if (mode === 'split-utf8') {
  const bytes = Buffer.from('进度 UTF8\n');
  fs.writeSync(1, bytes.subarray(0, 1));
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
  fs.writeSync(1, bytes.subarray(1));
}
if (mode === 'mutate-tree' && index === 1) fs.appendFileSync(path.join(root, files[0]), '\n// changed between batches\n');
const status = {
  id: mode === 'wrong-identity' ? 'foreign-run' : 'fixture-' + index,
  supervisor: mode === 'wrong-identity' ? process.pid + 10000 : process.pid,
  cleanup: 'complete', commandExit: mode === 'fail' ? 1 : 0,
  timedOut: false, drainExpired: false,
};
if (process.env.MADO_HEAVY_STATUS_PATH && mode !== 'missing-status') {
  let source = JSON.stringify(status) + '\n';
  if (mode === 'duplicate-status') source = source.replace('"cleanup":"complete"', '"cleanup":"incomplete","cleanup":"complete"');
  if (mode === 'extra-status') source = source.replace('"drainExpired":false', '"drainExpired":false,"extra":1');
  fs.writeFileSync(process.env.MADO_HEAVY_STATUS_PATH, source);
}
if (process.env.MADO_HEAVY_ATTEST_FD && mode !== 'missing-private') {
  const id = index.toString(16).padStart(32, '0');
  const pid = mode === 'wrong-identity' ? process.pid + 10000 : process.pid;
  const begin = {kind:'begin',id,supervisor:pid};
  const end = {kind:'status',id:mode === 'wrong-private-id' ? 'f'.repeat(32) : id,supervisor:pid,
    cleanup:mode === 'incomplete-private' ? 'incomplete' : 'complete',
    commandExit:mode === 'contradict-exit' ? 1 : mode === 'fail' ? 1 : 0,
    timedOut:mode === 'timeout-private',drainExpired:mode === 'drain-private'};
  if (mode === 'repeat-private-id') begin.id = end.id = 'a'.repeat(32);
  let source = JSON.stringify(begin) + '\n' + JSON.stringify(end) + '\n';
  if (mode === 'duplicate-private') source += JSON.stringify(end) + '\n';
  if (mode === 'extra-private') source = source.replace('"drainExpired":false', '"drainExpired":false,"extra":1');
  fs.writeSync(Number(process.env.MADO_HEAVY_ATTEST_FD), source);
}
const executed = mode === 'omit-second' ? files.slice(0, 1) : files;
const destinations = process.argv.slice(2).filter(arg => arg.startsWith('--test-reporter-destination='));
const summaryPath = destinations.at(-1)?.slice('--test-reporter-destination='.length);
const counts = n => ({tests:n,failed:0,passed:n,cancelled:0,skipped:0,todo:0,topLevel:n,suites:0});
let summaries = executed.map(file => ({type:'test:summary',data:{success:true,counts:counts(1),duration_ms:1,file:path.resolve(root,file)}}));
if (mode === 'reverse-file-summaries') summaries.reverse();
if (mode === 'alias-file-summary' || mode === 'alias-duplicate-summary') {
  const alias = path.join(root, '.build', 'root-alias');
  fs.symlinkSync(root, alias);
  summaries[0] = {...summaries[0], data:{...summaries[0].data,file:path.join(alias,files[0])}};
  if (mode === 'alias-duplicate-summary') summaries[1] = {...summaries[1],data:{...summaries[1].data,file:path.resolve(root,files[0])}};
}
if (mode === 'different-suites') summaries[0] = {...summaries[0],data:{...summaries[0].data,counts:{...counts(2),suites:1,topLevel:1}}};
if (mode === 'missing-file-summary') summaries = summaries.slice(0, 1);
if (mode === 'extra-file-summary') summaries.push({type:'test:summary',data:{success:true,counts:counts(1),duration_ms:1,file:path.resolve(root,'scripts/perf/extra.test.mjs')}});
if (mode === 'duplicate-file-summary') summaries.push(summaries[0]);
if (mode === 'wrong-file-summary') summaries[0] = {...summaries[0],data:{...summaries[0].data,file:path.resolve(root,'scripts/perf/wrong.test.mjs')}};
let count = mode === 'omit-second' ? files.length : executed.length;
if (mode === 'different-suites') count = 3;
if (mode === 'zero-tests') count = 0;
let total = {type:'test:summary',data:{success:true,counts:counts(mode === 'total-mismatch' ? count + 1 : count),duration_ms:1}};
total = {...total, data:{file:null, ...total.data}};
if (mode === 'different-suites') total = {...total,data:{...total.data,counts:{...counts(3),suites:1,topLevel:2}}};
if (mode === 'all-skipped') {
  summaries = summaries.map(item => ({...item,data:{...item.data,counts:{...item.data.counts,passed:0,skipped:1}}}));
  total = {...total,data:{...total.data,counts:{...total.data.counts,passed:0,skipped:count}}};
}
if (mode !== 'missing-global') summaries.push(total);
if (mode === 'duplicate-global') summaries.push(total);
if (summaryPath) fs.writeFileSync(summaryPath, summaries.map(item => JSON.stringify(item)).join('\n') + '\n');
for (const file of executed) process.stdout.write('✔ ' + path.basename(file) + ' (1ms)\n');
process.stdout.write('ℹ tests ' + count + '\n');
if (mode === 'duplicate-count') process.stdout.write('ℹ tests ' + count + '\n');
process.stdout.write('ℹ suites ' + (mode === 'different-suites' ? 1 : 0) + '\nℹ pass ' + (mode === 'bad-count' ? count - 1 : mode === 'all-skipped' ? 0 : count) + '\nℹ fail 0\nℹ cancelled 0\nℹ skipped ' + (mode === 'all-skipped' ? count : 0) + '\nℹ todo 0\nℹ duration_ms 1\n');
process.exitCode = mode === 'fail' ? 1 : 0;
if (mode === 'exit75') process.exitCode = 75;
if (mode === 'exit124') process.exitCode = 124;

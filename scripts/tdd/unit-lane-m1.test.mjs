import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fixtureEnv } from './fixture-env.mjs';
import { root, lock, alive, delay } from './unit-lane.helpers.mjs';

// #1172: moved unchanged from unit-lane.test.mjs (the family and its shared fixture: unit-lane.helpers.mjs).

// M1 uses independent, long-lived external workloads. Its timing inputs do not
// depend on the legacy startup/hang fixture budgets in unit-lane.helpers.mjs
// (`short`) and unit-lane.test.mjs.
const m1Watchdog = path.join(root, 'scripts/ci/test-watchdog.mjs');
const m1SafetyMs = 45_000;
const m1SignalBoundMs = 8_000;

async function m1Until(predicate, message, timeoutMs = 20_000) {
  const until = Date.now() + timeoutMs;
  while (!predicate() && Date.now() < until) await delay(20);
  assert.ok(predicate(), message);
}

function m1Fixture(mode = 'ordinary') {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'unit-interrupt-'));
  const bin = path.join(dir, 'bin'); fs.mkdirSync(bin);
  const files = Object.fromEntries(['owned', 'leaderReady', 'helperReady', 'diagnostic', 'entered', 'snapshots', 'leave', 'admission']
    .map(name => [name, path.join(dir, name)]));
  const writeExe = (name, source) => fs.writeFileSync(path.join(bin, name), `#!${process.execPath}\n${source}`, { mode: 0o755 });
  writeExe('i632-M1-owned-swift', `
const fs=require('node:fs'),cp=require('node:child_process');
for(const sig of ['SIGINT','SIGTERM','SIGHUP'])process.on(sig,()=>{});
const helper=cp.spawn(process.execPath,['-e',
 "const fs=require('node:fs');for(const sig of ['SIGINT','SIGTERM','SIGHUP'])process.on(sig,()=>{});fs.writeFileSync(process.env.M1_HELPER_READY,'ready');setTimeout(()=>process.exit(0),${m1SafetyMs});setInterval(()=>{},100);/* i632-M1-owned-helper */"],{detached:true,stdio:'inherit'});
fs.writeFileSync(process.env.M1_OWNED,JSON.stringify({leader:process.pid,helper:helper.pid,watchdog:process.ppid}));
fs.writeFileSync(process.env.M1_LEADER_READY,'ready');
console.log('i632-M1 owned workload ready');
setTimeout(()=>process.exit(0),${m1SafetyMs});
setInterval(()=>{if(fs.existsSync(process.env.M1_LEAVE))process.exit(0);},20);
`);
  const block = `
for(const sig of ['SIGINT','SIGTERM','SIGHUP'])process.on(sig,()=>{});
fs.writeFileSync(process.env.M1_DIAGNOSTIC,String(process.pid));
fs.writeFileSync(process.env.M1_ENTERED,'entered');
setTimeout(()=>process.exit(0),${m1SafetyMs});setInterval(()=>{},100);
`;
  writeExe('sample', `const fs=require('node:fs');${block}`);
  writeExe('ps', `
const fs=require('node:fs'),cp=require('node:child_process'),args=process.argv.slice(2);
if(args.includes('-A')){
 const attempts=process.env.M1_SNAPSHOTS+'.attempts';
 const attempt=Number(fs.existsSync(attempts)?fs.readFileSync(attempts,'utf8'):0)+1;
 fs.writeFileSync(attempts,String(attempt));
 if(process.env.M1_MODE==='snapshot'&&attempt===1){${block}}
 else {
  const r=cp.spawnSync('/bin/ps',args,{encoding:'utf8',maxBuffer:64*1024*1024});
  process.stdout.write(r.stdout||'',error=>{
   if(error||r.error||r.status!==0)return;
   const count=Number(fs.existsSync(process.env.M1_SNAPSHOTS)?fs.readFileSync(process.env.M1_SNAPSHOTS,'utf8'):0)+1;
   const proof={status:r.status,error:null,stdout:r.stdout,bytes:Buffer.byteLength(r.stdout),finalRecord:r.stdout.trimEnd().split('\\n').at(-1)};
   const proofFile=process.env.M1_SNAPSHOTS+'.proof-'+count;
   fs.writeFileSync(proofFile+'.tmp',JSON.stringify(proof));fs.renameSync(proofFile+'.tmp',proofFile);
   fs.writeFileSync(process.env.M1_SNAPSHOTS+'.tmp',String(count));fs.renameSync(process.env.M1_SNAPSHOTS+'.tmp',process.env.M1_SNAPSHOTS);
  });
  process.stderr.write(r.stderr||'');process.exitCode=r.status??1;
 }
}else{const r=cp.spawnSync('/bin/ps',args,{encoding:'utf8',maxBuffer:64*1024*1024});process.stdout.write(r.stdout||'');process.stderr.write(r.stderr||'');process.exitCode=r.status??1;}
`);
  const env = { ...fixtureEnv(), PATH: `${bin}:${process.env.PATH}`, M1_MODE: mode,
    MADO_HEAVY_LOCK: path.join(dir, 'heavy.lock'), MADO_MDPRO_LOCK: path.join(dir, 'shared.lock'),
    MADO_HEAVY_LOCK_HELD: '', MDPRO_HEAVY_LOCK_HELD: '', MADO_HEAVY_LOCK_WAIT_SECS: '7200',
    M1_OWNED: files.owned, M1_LEADER_READY: files.leaderReady, M1_HELPER_READY: files.helperReady,
    M1_DIAGNOSTIC: files.diagnostic, M1_ENTERED: files.entered, M1_SNAPSHOTS: files.snapshots, M1_LEAVE: files.leave,
    MADO_WATCHDOG_NO_SPINDUMP: '1' };
  return { dir, bin, files, env, jobs: [] };
}

function m1Launch(f, executable, args) {
  const child = spawn(executable, args, { cwd: f.dir, env: f.env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
  const job = { child, output: '' };
  for (const stream of [child.stdout, child.stderr]) stream.on('data', chunk => { job.output += chunk; });
  job.exited = new Promise(resolve => {
    child.once('error', error => resolve({ code: 127, error }));
    child.once('exit', (code, signal) => resolve({ code, signal }));
  });
  job.closed = new Promise(resolve => child.once('close', resolve));
  f.jobs.push(job);
  return job;
}

function m1Status(result) { return result.code ?? (128 + os.constants.signals[result.signal]); }
function m1Owned(f) { return JSON.parse(fs.readFileSync(f.files.owned, 'utf8')); }
function m1Pids(f) {
  const owned = fs.existsSync(f.files.owned) ? m1Owned(f) : {};
  const result = [owned.leader, owned.helper, owned.watchdog];
  if (fs.existsSync(f.files.diagnostic)) result.push(Number(fs.readFileSync(f.files.diagnostic, 'utf8')));
  return result.filter(pid => Number.isSafeInteger(pid) && pid > 0);
}
function m1Kill(pid) {
  try { process.kill(-pid, 'SIGKILL'); } catch { /* already gone or not a group leader */ }
  try { process.kill(pid, 'SIGKILL'); } catch { /* already gone */ }
}
async function m1Finally(f) {
  // This runs after admission-time evidence and assertions, even on the expected
  // RED, before the test process can release its outer machine-wide lock.
  for (const pid of m1Pids(f)) m1Kill(pid);
  for (const job of f.jobs) m1Kill(job.child.pid);
  await Promise.all(f.jobs.map(job => job.closed));
  for (let n = 0; n < 100 && m1Pids(f).some(alive); n++) await delay(20);
  const survivors = m1Pids(f).filter(alive);
  fs.rmSync(f.dir, { recursive: true, force: true });
  assert.deepEqual(survivors, [], 'finally reaps every owned fake worker, including on RED');
}

function m1WatchArgs(f, mode = 'ordinary') {
  return [m1Watchdog, '--out', path.join(f.dir, 'capture'), '--timeout-seconds', mode === 'capture' ? '5' : '35',
    '--capture-seconds', '90', '--grace-seconds', '15', '--sample-seconds', '1',
    '--snapshot-seconds', mode === 'snapshot' || mode === 'orphan' ? '1' : '30',
    '--no-spindump', '--match', 'i632-M1-owned', '--', path.join(f.bin, 'i632-M1-owned-swift')];
}

async function m1Ready(f) {
  await m1Until(() => fs.existsSync(f.files.leaderReady) && fs.existsSync(f.files.helperReady), 'both owned workers become ready');
}

async function m1VerifiedSnapshot(f) {
  let proof, helperRow;
  await m1Until(() => {
    if (!fs.existsSync(f.files.snapshots)) return false;
    const completed = Number(fs.readFileSync(f.files.snapshots, 'utf8'));
    if (completed < 2) return false;
    // A newer successful snapshot means the watchdog finished consuming this
    // earlier one. The proof is published atomically after stdout has flushed.
    const file = `${f.files.snapshots}.proof-${completed - 1}`;
    if (!fs.existsSync(file)) return false;
    proof = JSON.parse(fs.readFileSync(file, 'utf8'));
    const helper = m1Owned(f).helper;
    helperRow = proof.stdout.split('\n').find(line => new RegExp(`^\\s*${helper}\\s+\\d+\\s+`).test(line));
    return Boolean(helperRow?.includes('i632-M1-owned-helper'));
  }, 'an earlier completed snapshot contains the actual detached helper and its command');
  assert.equal(proof.status, 0);
  assert.equal(proof.error, null);
  assert.equal(Buffer.byteLength(proof.stdout), proof.bytes, 'snapshot proof retains every captured byte');
  assert.ok(proof.stdout.endsWith('\n'), 'snapshot retains the final complete process record');
  assert.equal(proof.stdout.trimEnd().split('\n').at(-1), proof.finalRecord);
  assert.match(proof.finalRecord, /^\s*\d+\s+\d+\s+\S/);
  assert.ok(helperRow.trimEnd().endsWith('/* i632-M1-owned-helper */'), 'the helper command tail is present, not truncated');
  console.log('i632M1 complete snapshot proof', JSON.stringify({ bytes: proof.bytes,
    finalRecord: proof.finalRecord, helperPID: m1Owned(f).helper, helperCommand: helperRow }));
}

async function m1Follower(f) {
  const owned = m1Owned(f);
  const pids = [owned.leader, owned.helper];
  if (fs.existsSync(f.files.diagnostic)) pids.push(Number(fs.readFileSync(f.files.diagnostic, 'utf8')));
  const source = `const fs=require('node:fs');const pids=${JSON.stringify(pids)};fs.writeFileSync(${JSON.stringify(f.files.admission)},JSON.stringify({at:Date.now(),alive:pids.map(pid=>{try{process.kill(pid,0);return true;}catch{return false;}})}));`;
  const follower = m1Launch(f, lock, [process.execPath, '-e', source]);
  await m1Until(() => /\[heavy-lock\] waiting for/.test(follower.output), 'follower queues behind the interrupted workload');
  return follower;
}

async function m1Admission(f, follower, signalledAt) {
  await m1Until(() => fs.existsSync(f.files.admission), 'follower is admitted after interruption', 15_000);
  const admission = JSON.parse(fs.readFileSync(f.files.admission, 'utf8'));
  assert.deepEqual(admission.alive, admission.alive.map(() => false), 'owned workers are already dead when follower is admitted');
  assert.ok(admission.at - signalledAt < m1SignalBoundMs, 'signal-to-follower admission stays strictly below eight seconds');
  assert.equal(m1Status(await follower.exited), 0, follower.output);
}

test('i632M1 heavy-lock TERM kills owned work before follower admission', async () => {
  const f = m1Fixture();
  try {
    const leader = m1Launch(f, lock, [process.execPath, ...m1WatchArgs(f)]);
    await m1Ready(f);
    const follower = await m1Follower(f), signalledAt = Date.now();
    leader.child.kill('SIGTERM');
    await m1Admission(f, follower, signalledAt);
    assert.equal(m1Status(await leader.exited), 143, leader.output);
  } finally { await m1Finally(f); }
});

test('i632M1 direct INT TERM HUP and repeated signals preserve first status and unrelated sentinel', async () => {
  for (const [signal, expected, repeat] of [['SIGINT', 130, false], ['SIGTERM', 143, false], ['SIGHUP', 129, false], ['SIGINT', 130, true]]) {
    const f = m1Fixture();
    try {
      const sentinel = m1Launch(f, process.execPath, ['-e', `setTimeout(()=>process.exit(0),${m1SafetyMs});setInterval(()=>{},100);/* unrelated sentinel */`]);
      const leader = m1Launch(f, lock, [process.execPath, ...m1WatchArgs(f)]);
      await m1Ready(f);
      const follower = await m1Follower(f), signalledAt = Date.now(), pid = m1Owned(f).watchdog;
      process.kill(pid, signal);
      if (repeat) { await delay(100); try { process.kill(pid, 'SIGTERM'); } catch { /* original RED watchdog already exited */ } }
      await m1Admission(f, follower, signalledAt);
      assert.equal(m1Status(await leader.exited), expected, leader.output);
      assert.equal(alive(sentinel.child.pid), true, 'unrelated process survives owned-tree cleanup');
    } finally { await m1Finally(f); }
  }
});

test('i632M1 interruption stays responsive during blocked capture and snapshot subprocesses', async () => {
  for (const mode of ['capture', 'snapshot']) {
    const f = m1Fixture(mode);
    try {
      const leader = m1Launch(f, lock, [process.execPath, ...m1WatchArgs(f, mode)]);
      await m1Ready(f);
      await m1Until(() => fs.existsSync(f.files.entered), `real external ${mode} tool blocks`);
      const follower = await m1Follower(f), signalledAt = Date.now();
      leader.child.kill('SIGTERM');
      await m1Admission(f, follower, signalledAt);
      assert.equal(m1Status(await leader.exited), 143, leader.output);
      assert.match(leader.output, new RegExp(`watchdog: exit ${mode === 'capture' ? 124 : 143}(?:\\s|$)`),
        'watchdog keeps committed timeout status independently of the interrupted heavy-lock parent');
      assert.ok(fs.existsSync(path.join(f.dir, 'capture/test.log')), 'partial command evidence is retained');
    } finally { await m1Finally(f); }
  }
});

test('i632M1 a committed deadline keeps 124 when interrupted during capture', async () => {
  const f = m1Fixture('capture');
  try {
    // Direct watchdog exit (not inherited pipe close) gives an assertion RED
    // promptly even when the old synchronous diagnostic child survives it.
    const job = m1Launch(f, process.execPath, m1WatchArgs(f, 'capture'));
    await m1Ready(f);
    await m1Until(() => fs.existsSync(f.files.entered), 'deadline has entered actual blocked diagnostics');
    const signalledAt = Date.now();
    job.child.kill('SIGTERM');
    const result = await job.exited;
    assert.equal(m1Status(result), 124, job.output);
    assert.ok(Date.now() - signalledAt < m1SignalBoundMs, 'committed-timeout interrupt cleanup stays below eight seconds');
    const pids = m1Pids(f).filter(pid => pid !== job.child.pid);
    assert.deepEqual(pids.map(alive), pids.map(() => false), 'timeout and interrupt finish all owned work before watchdog exit');
  } finally { await m1Finally(f); }
});

test('i632M1 interrupt cleans a verified detached helper after its leader exits', async () => {
  const f = m1Fixture('orphan');
  try {
    const leader = m1Launch(f, lock, [process.execPath, ...m1WatchArgs(f, 'orphan')]);
    await m1Ready(f);
    await m1Until(() => fs.existsSync(f.files.snapshots) && Number(fs.readFileSync(f.files.snapshots, 'utf8')) >= 2,
      'a completed earlier real snapshot established helper ownership');
    await m1VerifiedSnapshot(f);
    fs.writeFileSync(f.files.leave, 'leave');
    await m1Until(() => !alive(m1Owned(f).leader), 'workload leader exits before interruption');
    assert.equal(alive(m1Owned(f).helper), true, 'detached helper remains live before interruption');
    const follower = await m1Follower(f), signalledAt = Date.now();
    process.kill(m1Owned(f).watchdog, 'SIGTERM');
    await m1Admission(f, follower, signalledAt);
    assert.equal(m1Status(await leader.exited), 143, leader.output);
  } finally { await m1Finally(f); }
});

// #759: macOS scans a newly written executable on its first exec (1.0 to 1.5 s measured on the mini, 3 ms after),
// longer than the watchdog's 1 s interrupt process query. A fixture run inside that bound is exec'd once first with
// `warm` arguments, so the bound measures the fixture and not the first-exec scan. The bound itself is unchanged.
function m1Executable(file, source, warm) {
  fs.writeFileSync(file, source, { mode: 0o755 });
  assert.equal(spawnSync(file, warm, { stdio: 'ignore', timeout: 30_000 }).error, undefined, `first exec of ${file}`);
}

test('#759 a fixture executable is past its first-exec scan before a 1 s bounded run', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'i759-first-exec-'));
  try {
    const file = path.join(dir, 'fresh-adapter');
    m1Executable(file, `#!/bin/sh\n# ${path.basename(dir)}\nexit 0\n`, []);
    const run = spawnSync(file, [], { timeout: 1000 });
    assert.equal(run.error, undefined, 'the bounded run reached the fixture');
    assert.equal(run.status, 0);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('i632M1 fallback validates a known orphan when the full interrupt process query fails', async () => {
  const f = m1Fixture('orphan');
  try {
    const failedQuery = path.join(f.dir, 'failed-full-query');
    f.env.M1_FAILED_QUERY = failedQuery;
    const processAdapter = path.join(f.bin, 'interrupt-process-adapter');
    // Only the interrupt collector's external /bin/ps invocation is redirected.
    // Real snapshots still establish ownership; per-PID queries use real ps.
    m1Executable(processAdapter, '#!/bin/sh\nif [ "$1" = "-A" ]; then\n  printf "failed\\n" > "$M1_FAILED_QUERY"\n  echo "full process query unavailable" >&2\n  exit 1\nfi\nexec /bin/ps "$@"\n',
      ['-p', String(process.pid), '-o', 'pid=']);
    const watched = path.join(f.dir, 'actual-watch-with-process-adapter.mjs');
    fs.writeFileSync(watched, `
import { watch, parseArgs, defaultRun } from ${JSON.stringify(m1Watchdog)};
const options=parseArgs(process.argv.slice(2));
process.exitCode=await watch(options,{run:(command,args,opts)=>defaultRun(command==='/bin/ps'?${JSON.stringify(processAdapter)}:command,args,opts)});
`);
    const sentinel = m1Launch(f, process.execPath, ['-e', `setTimeout(()=>process.exit(0),${m1SafetyMs});setInterval(()=>{},100);/* unrelated fallback sentinel */`]);
    const leader = m1Launch(f, lock, [process.execPath, watched, ...m1WatchArgs(f, 'orphan').slice(1)]);
    await m1Ready(f);
    await m1Until(() => fs.existsSync(f.files.snapshots) && Number(fs.readFileSync(f.files.snapshots, 'utf8')) >= 2,
      'completed real snapshots establish detached-helper identity before query failure');
    await m1VerifiedSnapshot(f);
    fs.writeFileSync(f.files.leave, 'leave');
    await m1Until(() => !alive(m1Owned(f).leader), 'leader exits before the full ownership query fails');
    assert.equal(alive(m1Owned(f).helper), true, 'known orphan is live before external interruption');
    assert.equal(alive(sentinel.child.pid), true, 'unrelated sentinel is live before external interruption');
    const follower = await m1Follower(f), signalledAt = Date.now();
    leader.child.kill('SIGTERM');
    await m1Until(() => fs.existsSync(failedQuery), 'real external full ownership query fails with evidence');
    await m1Admission(f, follower, signalledAt);
    assert.equal(m1Status(await leader.exited), 143, leader.output);
    assert.match(leader.output, /watchdog: exit 143(?:\s|$)/);
    assert.equal(alive(sentinel.child.pid), true, 'fallback validation does not kill unrelated work');
  } finally { await m1Finally(f); }
});

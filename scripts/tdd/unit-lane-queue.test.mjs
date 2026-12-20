import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { short, delay, fixture, run } from './unit-lane.helpers.mjs';

// #1172: moved unchanged from unit-lane.test.mjs (the family and its shared fixture: unit-lane.helpers.mjs).

test('queue delay does not consume the post-admission execution deadline', async t => {
  const f = fixture(t), ready = path.join(f.dir, 'ready'), released = path.join(f.dir, 'released');
  const stderrFile = path.join(f.dir, 'queued-stderr'), proofFile = path.join(f.dir, 'queue-proof.json');
  const queueBudgetSeconds = 30, queueHoldSeconds = 32;
  const holder = spawn('python3', ['-c', `
import fcntl,json,os,sys,time
lock_path,ready_path,released_path,stderr_path,proof_path,started_path=sys.argv[1:7]
budget,hold=float(sys.argv[7]),float(sys.argv[8])
with open(lock_path,'w') as owner:
 fcntl.flock(owner,fcntl.LOCK_EX)
 open(ready_path,'w').close()
 marker='[heavy-lock] waiting for '+lock_path
 deadline=time.monotonic()+20
 while time.monotonic()<deadline:
  try:
   with open(stderr_path) as log: waiting=marker in log.read()
  except FileNotFoundError: waiting=False
  if waiting:
   assert not os.path.exists(started_path),'Swift started while the holder still owns the lock'
   queued_wall_ms=time.time()*1000
   queued_ns=time.monotonic_ns()
   time.sleep(hold)
   assert not os.path.exists(started_path),'Swift started before lock release'
   released_ns=time.monotonic_ns()
   with open(proof_path,'w') as proof:
    json.dump({'queuedMonotonicNs':str(queued_ns),'releasedMonotonicNs':str(released_ns),
      'queuedWallMs':queued_wall_ms,'executionBudgetSeconds':budget,'holdSeconds':hold,
      'waitingMarker':marker,'startedBeforeRelease':False},proof)
   with open(released_path,'w') as release: release.write(str(time.time()*1000))
   break
  time.sleep(.02)
 else: raise RuntimeError('actual heavy-lock waiting marker was not observed within twenty seconds')
`, f.env.MADO_HEAVY_LOCK, ready, released, stderrFile, proofFile, f.env.STARTED,
  String(queueBudgetSeconds), String(queueHoldSeconds)]);
  let holderOutput = '';
  holder.stderr.on('data', chunk => { holderOutput += chunk; });
  const ended = new Promise(resolve => holder.on('close', resolve));
  t.after(() => { if (holder.exitCode === null) holder.kill('SIGKILL'); });
  try {
    for (let i = 0; i < 2000 && !fs.existsSync(ready); i++) await delay(10);
    assert.ok(fs.existsSync(ready));
    const start = Date.now(), r = run(f, { stderrFile, timeoutSeconds: queueBudgetSeconds });
    assert.equal(await ended, 0, holderOutput);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(Date.now() - start > short.timeoutSeconds * 1000);
    assert.ok(Date.now() - start > 2000, 'queue exceeds the actual two-second fixture run budget');
    assert.ok(fs.existsSync(f.env.STARTED), 'Swift ran after lock admission');
    assert.ok(Number(fs.readFileSync(f.env.STARTED, 'utf8')) >= Number(fs.readFileSync(released, 'utf8')));
    const proof = JSON.parse(fs.readFileSync(proofFile, 'utf8'));
    assert.equal(proof.executionBudgetSeconds, queueBudgetSeconds);
    assert.equal(proof.holdSeconds, queueHoldSeconds);
    assert.equal(proof.startedBeforeRelease, false);
    assert.equal(proof.waitingMarker, `[heavy-lock] waiting for ${f.env.MADO_HEAVY_LOCK}`);
    assert.ok(BigInt(proof.releasedMonotonicNs) - BigInt(proof.queuedMonotonicNs) > BigInt(queueBudgetSeconds) * 1_000_000_000n,
      'observed lock blocking exceeds the actual thirty-second execution budget');
    assert.match(r.stderr, /deadline in 30 s/);
  } finally {
    if (holder.exitCode === null) holder.kill('SIGKILL');
    await ended;
  }
});

import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, existsSync, writeFileSync, rmSync, mkdirSync, statSync, readdirSync } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { createRequire } from 'node:module';
import { runAttestedSync } from './status-channel.mjs';
import { fixtureEnv } from './fixture-env.mjs';
import { publishedPIDLines, safeKill, pidAlive } from './fixture-pid.mjs';

const root = process.cwd();
const scratch = mkdtempSync(path.join(os.tmpdir(), 'picsee-lock-tests-'));
after(() => rmSync(scratch, { recursive: true, force: true }));
const lock = path.join(root, 'scripts/heavy-lock.sh');
function environment() {
  const home = mkdtempSync(path.join(scratch, 'lock-'));
  const env = { ...fixtureEnv(), HOME: home, MADO_HEAVY_LOCK: path.join(home, '.mado/locks/heavy.lock'), MADO_MDPRO_LOCK: path.join(home, 'mdpro.lock'), MDPRO_HEAVY_LOCK_HELD: '', MADO_HEAVY_LOCK_WAIT_SECS: '15', MADO_HEAVY_LOCK_HELD: '' };
  delete env.MADO_HEAVY_CONTROL_FD;
  delete env.MADO_HEAVY_FLOCK_FD;
  return env;
}
function run(args, env) {
  return new Promise((resolve, reject) => {
    const child = spawn(lock, args, { env, cwd: root });
    let output = '';
    child.stdout.on('data', b => output += b);
    child.stderr.on('data', b => output += b);
    child.on('error', reject);
    child.on('close', (code, signal) => resolve({ code, signal, output }));
  });
}
const redOnly = process.env.MADO_HEAVY_TEST_FILTER;
function redTest(name, fn, options = {}) {
  test(name, {...options, skip: redOnly ? redOnly !== name : name.includes('BLOCKED-upstream')}, fn);
}

redTest('hugeFiniteDeadlineRejectedBeforeLockOrLaunch', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS: '1e308'};
  const marker = path.join(env.HOME, 'launched');
  const result = spawnSync(lock, ['touch', marker], {env, encoding:'utf8', timeout:5000});
  assert.ifError(result.error);
  assert.equal(result.status, 70, result.stderr);
  assert.equal(existsSync(marker), false);
  assert.equal(existsSync(env.MADO_HEAVY_LOCK), false, 'preflight precedes lock acquisition');
});

redTest('missingMalformedOrStaleCleanupStatusRejectsCounts', () => {
  const env=environment();
  for (const fault of ['missing','malformed','stale','contradictory']) {
    const r=runAttestedSync(lock,['true'],{env,encoding:'utf8',timeout:5000}, {fault});
    assert.equal(r.status,70,`${fault}: ${r.stderr}`);
    assert.equal(r.attested,false,`${fault} was accepted`);
  }
});

redTest('publicationFailureNeverReportsComplete', () => {
  const env={...environment(),MADO_HEAVY_FAULT_STATUS_WRITE:'1'};
  const r=runAttestedSync(lock,['true'],{env,encoding:'utf8',timeout:5000});
  assert.equal(r.status,70,r.stderr);
  assert.equal(r.attested,false);
  assert.doesNotMatch(r.stdout??'',/Tests run:/);
});

redTest('retryUsesFreshUnpredictableInvocationID', () => {
  const env={...environment(),MADO_APP_RESULT_ID:'fixed-ci-id',MADO_APP_RESULT_PATH:path.join(scratch,'fixed-ci.json')};
  const a=runAttestedSync(lock,['true'],{env,encoding:'utf8',timeout:5000});
  const b=runAttestedSync(lock,['true'],{env,encoding:'utf8',timeout:5000});
  assert.equal(a.status,0,a.stderr);assert.equal(b.status,0,b.stderr);
  assert.match(a.invocationID,/^[0-9a-f]{32}$/);
  assert.match(b.invocationID,/^[0-9a-f]{32}$/);
  assert.notEqual(a.invocationID,b.invocationID);
  assert.notEqual(a.statusPath,b.statusPath);
});

redTest('privateCleanupDestinationNeverReachesWorkload',()=>{
  const env=environment();
  const r=runAttestedSync(lock,['python3','-c',
    'import os,json; print(json.dumps({k:os.environ.get(k) for k in ("MADO_HEAVY_STATUS_DIR","MADO_HEAVY_ATTEST_FD","MADO_HEAVY_STATUS_PATH")}))'],
    {env,encoding:'utf8',timeout:5000});
  assert.equal(r.status,0,r.stderr);
  assert.deepEqual(JSON.parse(r.stdout.trim()),{
    MADO_HEAVY_STATUS_DIR:null,MADO_HEAVY_ATTEST_FD:null,MADO_HEAVY_STATUS_PATH:null});
  assert.equal(r.stdout.includes(r.invocationID),false);
  assert.equal(r.stderr.includes(r.invocationID),false);
});

redTest('privateStatusDestinationIsNotDiscoverableByChild',()=>{
  const directory=mkdtempSync(path.join(scratch,'private-temp-'));
  const script=`import {runAttestedSync} from ${JSON.stringify(new URL('./status-channel.mjs',import.meta.url).href)};
    const r=runAttestedSync(${JSON.stringify(lock)},['python3','-c',
      'import os; print(sum(name.startswith("mado-status-") for name in os.listdir(os.environ["TMPDIR"])))'],
      {env:process.env,encoding:'utf8',timeout:5000});
    process.stdout.write(r.stdout??'');process.stderr.write(r.stderr??'');process.exitCode=r.status;`;
  const r=spawnSync(process.execPath,['--input-type=module','-e',script],
    {env:{...environment(),TMPDIR:directory},encoding:'utf8',timeout:7000});
  assert.ifError(r.error);assert.equal(r.status,0,r.stderr);
  assert.equal(r.stdout.trim(),'0','a same-user child can enumerate a file destination');
});
redTest('stdoutCannotBecomePrivateStatusChannel',()=>{
 const env={...environment(),MADO_HEAVY_ATTEST_FD:'1'};
 const r=spawnSync(lock,['true'],{env,encoding:'utf8',timeout:5000});
 assert.ifError(r.error);assert.equal(r.status,70,r.stderr);
 assert.doesNotMatch(r.stdout,/"kind": "(?:begin|status)"/);
});

redTest('heldWithoutCredentialRefusesBeforeLaunch', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_HELD:'1'};
  const marker = path.join(env.HOME, 'launched');
  const result = spawnSync(lock, ['touch', marker], {env, encoding:'utf8', timeout:5000});
  assert.ifError(result.error);
  assert.equal(result.status, 70, result.stderr);
  assert.equal(existsSync(marker), false);
});

redTest('reverseMdproMissingHandoffRefusesBeforeLaunch', () => {
  const env = {...environment(), MDPRO_HEAVY_LOCK_HELD:'1'};
  const marker = path.join(env.HOME, 'launched');
  const result = spawnSync(lock, ['touch', marker], {env, encoding:'utf8', timeout:5000});
  assert.ifError(result.error);
  assert.equal(result.status, 70, result.stderr);
  assert.equal(existsSync(marker), false);
});

redTest('ciTopLevelRejectsUnverifiedMdproHandoffBeforeLaunch', () => {
  const env={...environment(),GITHUB_ACTIONS:'true',MADO_HEAVY_CI_TOP_LEVEL:'1',
    MADO_HEAVY_LOCK_HELD:'1',MDPRO_HEAVY_LOCK_HELD:'1'};
  const marker=path.join(env.HOME,'launched');
  const result=spawnSync(lock,['touch',marker],{env,encoding:'utf8',timeout:5000});
  assert.ifError(result.error);
  assert.equal(result.status,70,result.stderr);
  assert.match(result.stderr,/no verified handoff/);
  assert.equal(existsSync(marker),false,'unverified CI input never launches');
  assert.equal(existsSync(env.MADO_HEAVY_LOCK),false,'refusal precedes flock creation');
  assert.equal(existsSync(env.MADO_MDPRO_LOCK),false);
});

// #1260: a new parent sets no mdpro flag; its nested job runs and no directory appears.
redTest('newParentNestedJobRunsWithoutAnMdproDirectory', async () => {
  const env=environment();
  const marker=path.join(env.HOME,'nested-launched');
  const result=await run(['bash','-c','"$1" touch "$2"; exit $?','_',lock,marker],env);
  assert.equal(result.code,0,result.output);
  assert.equal(existsSync(marker),true);
  assert.equal(existsSync(env.MADO_MDPRO_LOCK),false);
});

redTest('nestedMdproFlagNeedsParentSharedOwnership', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const marker=path.join(env.HOME,'nested-launched');
  const result=await run(['bash','-c','MDPRO_HEAVY_LOCK_HELD=1 "$1" touch "$2"; exit $?','_',lock,marker],env);
  assert.equal(result.code,70,result.output);
  assert.match(result.output,/no verified handoff/,result.output);
  assert.equal(existsSync(marker),false);
});

redTest('reverseMdproDeadlineAndCancelReachWorkload — BLOCKED-upstream RED', async () => {
  const env = {...environment(), MDPRO_HEAVY_LOCK_HELD:'1', MADO_HEAVY_LOCK_EXEC_SECS:'10'};
  const pidFile = path.join(env.HOME, 'worker-pid');
  const supervisorPidFile = path.join(env.HOME, 'supervisor-pid');
  const parent = spawn('bash', ['-c',
    '"$1" python3 -c "import os,pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(3)" "$2" & echo $! > "$3"; wait',
    '_', lock, pidFile, supervisorPidFile], {env, cwd:root, stdio:'ignore'});
  try {
    await until(()=>existsSync(pidFile),'reverse nested workload launched');
    parent.kill('SIGKILL');
    await new Promise(resolve=>parent.once('close',resolve));
    await new Promise(resolve=>setTimeout(resolve,200));
    assert.throws(()=>process.kill(Number(readFileSync(pidFile,'utf8')),0),{code:'ESRCH'},
      'mdpro parent cancellation must reach its picsee workload');
  } finally {
    const supervisorPid=Number(readFileSync(supervisorPidFile,'utf8'));
    try {process.kill(supervisorPid,'SIGTERM');} catch(error) {if(error.code!=='ESRCH')throw error;}
    await new Promise(resolve=>setTimeout(resolve,300));
  }
}, {timeout:7000});

redTest('postLaunchSupervisorExceptionCancelsBeforeRelease', async () => {
  const env = {...environment(), MADO_HEAVY_FAULT_AFTER_LAUNCH:'1', MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1'};
  const pidFile = path.join(env.HOME, 'pid');env.MADO_HEAVY_FAULT_READY_PATH=pidFile;
  const result = await run(['python3','-c',
    'import os,pathlib,time,sys; pathlib.Path(sys.argv[1]+".tmp").write_text(str(os.getpid())); os.replace(sys.argv[1]+".tmp",sys.argv[1]); time.sleep(1)',pidFile],env);
  assert.equal(result.code, 70, result.output);
  assert.ok(existsSync(pidFile));
  assert.throws(() => process.kill(Number(readFileSync(pidFile,'utf8')),0), {code:'ESRCH'});
  const competitorEnv={...env};delete competitorEnv.MADO_HEAVY_FAULT_AFTER_LAUNCH;
  delete competitorEnv.MADO_HEAVY_FAULT_READY_PATH;
  assert.equal((await run(['true'],competitorEnv)).code,0);
});

redTest('outerTimeoutKillsNestedTermResistantDescendants', async () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS:'0.4', MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1',
    MADO_MDPRO_LOCK:'off'};
  const pidFile = path.join(env.HOME,'nested-pid');
  const script = `MADO_HEAVY_LOCK_KILL_GRACE_SECS=5 "$1" python3 -c 'import os,pathlib,signal,time,sys; signal.signal(signal.SIGTERM,signal.SIG_IGN); pathlib.Path(sys.argv[1]+".tmp").write_text(str(os.getpid())); os.replace(sys.argv[1]+".tmp",sys.argv[1]); time.sleep(2)' "$2"; :`;
  const result = await run(['bash','-c',script,'_',lock,pidFile],env);
  assert.equal(result.code,124,result.output);
  assert.ok(existsSync(pidFile),'nested descendant launched');
  assert.throws(()=>process.kill(Number(readFileSync(pidFile,'utf8')),0),{code:'ESRCH'});
  assert.equal((await run(['true'],env)).code,0);
});

// #705 T1: a job stopped at its deadline may still be forking (a build tool
// starting compilers). One KILL per stop misses a member forked after that
// snapshot: its parent is gone, nothing signals it again, the stop reports
// survivors and keeps the shared lock. KILL must repeat until the group is empty.
redTest('timeoutKillsMembersForkedAfterTheKillSnapshot', async () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS:'1', MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.2'};
  const manifest = path.join(env.HOME, 'forked-pids');
  // Each forked member appends its PID in one write; the forker ignores TERM and never stops forking.
  const forker = `process.on('SIGTERM',()=>{});const {spawn}=require('node:child_process'),fs=require('node:fs');` +
    `setInterval(()=>{const c=spawn('/bin/sleep',['7'],{stdio:'ignore'});c.unref();fs.appendFileSync(${JSON.stringify(manifest)},c.pid+'\\n');},4);`;
  try {
    const result = await run([process.execPath,'-e',forker],env);
    assert.match(result.output,/execution timeout/);
    assert.equal(result.code,124,result.output);
    assert.doesNotMatch(result.output,/incomplete cleanup/);
    assert.equal(existsSync(env.MADO_MDPRO_LOCK),false,'a complete cleanup releases the shared lock');
    const forked = publishedPIDLines(manifest) ?? [];
    assert.ok(forked.length > 10, `the job kept forking (${forked.length} members)`);
    assert.deepEqual(forked.filter(pidAlive), [], 'every forked member is gone');
  } finally {
    for (const pid of publishedPIDLines(manifest) ?? []) safeKill(pid, 'SIGKILL');
  }
}, {timeout:30000});

// #705 T2: a job killed by SIGKILL (jetsam on a full machine, kill -9) must exit
// 128+9, not crash the supervisor on signal.signal(SIGKILL) into a traceback and
// exit 1, the status of an ordinary test failure. The lock is released after.
redTest('jobKilledBySigkillExits137WithoutTraceback', async () => {
  const env = environment();
  const result = await run(['/bin/sh','-c','kill -KILL $$'],env);
  assert.equal(result.signal,null,result.output);
  assert.equal(result.code,137,result.output);
  assert.doesNotMatch(result.output,/Traceback|OSError|Invalid argument/);
  assert.equal(existsSync(env.MADO_MDPRO_LOCK),false,'the shared lock is released');
  const next = await run(['/bin/sh','-c','echo admitted'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'10'});
  assert.equal(next.code,0,next.output);
  assert.match(next.output,/admitted/);
}, {timeout:30000});

// Catchable job signals keep their existing report: the supervisor re-raises them.
test('job killed by a catchable signal is still re-raised', async () => {
  for (const sig of ['TERM','INT','HUP']) {
    const result = await run(['/bin/sh','-c',`kill -${sig} $$`],environment());
    assert.equal(result.signal,`SIG${sig}`,`${sig}: ${result.output}`);
    assert.doesNotMatch(result.output,/Traceback/);
  }
}, {timeout:30000});

redTest('outerCancelKillsNestedTermResistantDescendants', async () => {
  const env = {...environment(), MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1', MADO_MDPRO_LOCK:'off'};
  const pidFile = path.join(env.HOME,'nested-pid'), outerGroup=path.join(env.HOME,'outer-group');
  // Keep Bash alive as the session leader: Linux can tail-exec a final command,
  // making the nested supervisor a session leader that cannot call setpgid.
  const script = `ps -o pgid= -p $$ > "$3"; MADO_HEAVY_LOCK_KILL_GRACE_SECS=5 "$1" python3 -c 'import os,pathlib,signal,time,sys; signal.signal(signal.SIGTERM,signal.SIG_IGN); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())+" "+str(os.getpgrp())); time.sleep(2)' "$2"; :`;
  const holder = start(['bash','-c',script,'_',lock,pidFile,outerGroup],env);
  await until(()=>existsSync(pidFile),'nested descendant launched');
  await until(()=>/^[1-9]\d* [1-9]\d*$/.test(readFileSync(pidFile,'utf8')),'nested pid and group published'); // #1146
  const [nestedPid,nestedGroup]=readFileSync(pidFile,'utf8').split(' ').map(Number);
  assert.notEqual(nestedGroup,Number(readFileSync(outerGroup,'utf8').trim()),'nested work registers a separate same-session subgroup');
  const began=Date.now();holder.child.kill('SIGTERM');
  await holder.done;
  assert.ok(Date.now()-began<1500,'outer grace governs nested cleanup');
  assert.throws(()=>process.kill(nestedPid,0),{code:'ESRCH'});
}, {timeout:7000});

redTest('outerTimeoutAfterIntermediateSupervisorDeathKillsGrandchild', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_EXEC_SECS:'5',
    MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1'};
  const middle=path.join(env.HOME,'middle.sh'),inner=path.join(env.HOME,'inner.sh');
  const middlePid=path.join(env.HOME,'middle-supervisor-pid'),workerPid=path.join(env.HOME,'grandchild-pid');
  writeFileSync(middle,'"$1" bash "$2" "$1" "$4" &\necho $! > "$3"\nwait\nsleep 8\n');
  writeFileSync(inner,'"$1" python3 -c \'import os,pathlib,signal,sys,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(10)\' "$2" </dev/null >/dev/null 2>&1\n:');
  const holder=start(['bash',middle,lock,inner,middlePid,workerPid],env);
  let pid;
  try {
    try {await until(()=>existsSync(workerPid)&&existsSync(middlePid),'grandchild launches under middle supervisor');}
    catch(error) {throw new Error(`${error.message}: ${holder.output()}`);}
    await readPid(workerPid,'grandchild pid published');await readPid(middlePid,'middle supervisor pid published'); // #1146
    pid=Number(readFileSync(workerPid,'utf8'));
    process.kill(Number(readFileSync(middlePid,'utf8').trim()),'SIGKILL');
    const result=await holder.done;
    assert.equal(result.code,124,result.output);
    assert.throws(()=>process.kill(pid,0),{code:'ESRCH'},'outer owns grandchild after middle dies');
    assert.equal((await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'0.2'})).code,0,
      'outer releases only after grandchild drain');
  } finally {
    if(pid)try{process.kill(pid,'SIGKILL');}catch(error){if(error.code!=='ESRCH')throw error;}
    await holder.done;
  }
}, {timeout:18000});

redTest('nestedFlockCredentialSurvivesThreeLevels', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const middle=path.join(env.HOME,'middle.sh'),inner=path.join(env.HOME,'inner.sh');
  const marker=path.join(env.HOME,'launched');
  writeFileSync(middle,'"$1" bash "$2" "$1" "$3"\nexit $?');
  writeFileSync(inner,'"$1" touch "$2"\nexit $?');
  const result=await run(['bash',middle,lock,inner,marker],env);
  assert.equal(result.code,0,result.output);
  assert.ok(existsSync(marker),'third level receives inherited flock authority');
}, {timeout:7000});

redTest('detachedChildCannotKeepFlockAfterWrapperExits', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const pidFile=path.join(env.HOME,'detached-pid');
  const code=`import os,pathlib,subprocess,sys
child=subprocess.Popen(['sleep','8'],start_new_session=True,close_fds=False,
    stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
pathlib.Path(sys.argv[1]).write_text(str(child.pid))`;
  let pid;
  try {
    const first=await run(['python3','-c',code,pidFile],env);
    assert.equal(first.code,0,first.output);
    pid=Number(readFileSync(pidFile,'utf8'));
    process.kill(pid,0);
    const next=await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'0.4'});
    assert.equal(next.code,0,`detached child ${pid} retained flock: ${next.output}`);
    process.kill(pid,0);
  } finally {
    if(pid) try {process.kill(pid,'SIGKILL');} catch(error) {if(error.code!=='ESRCH') throw error;}
  }
}, {timeout:7000});

redTest('statusReportsLiveHolderWrapperChildrenAndAgeWithoutWaiting', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const ready=path.join(env.HOME,'status-ready');
  const holder=start(['bash','-c','sleep 5 & echo $! > "$1"; wait','_',ready],env);
  try {
    await until(()=>existsSync(ready),'holder child started');
    await readPid(ready,'holder child pid published'); // #1146
    const childPid=Number(readFileSync(ready,'utf8'));
    const result=spawnSync(lock,['--status'],{env,encoding:'utf8',timeout:1000});
    assert.ifError(result.error);
    assert.equal(result.status,0,result.stderr);
    const status=JSON.parse(result.stdout);
    assert.equal(status.lock,env.MADO_HEAVY_LOCK);
    assert.equal(status.holders.length,1);
    assert.ok(status.holders[0].holderPid>0);
    assert.equal(status.holders[0].wrapperPid,holder.child.pid);
    assert.ok(status.holders[0].childPids.includes(childPid));
    assert.ok(status.holders[0].ageSeconds>=0);
    assert.equal(status.holders[0].orphanOverBudget,false);
    process.kill(childPid,0);
  } finally {
    holder.child.kill('SIGTERM');
    await holder.done;
  }
}, {timeout:7000});

redTest('statusReportsOverBudgetOrphanWithoutKillingIt', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const child=spawn('sleep',['5'],{detached:true,stdio:'ignore'});
  try {
    const owner=path.join(path.dirname(env.MADO_HEAVY_LOCK),'heavy.lock.guardian-fake.owner');
    mkdirSync(path.dirname(owner),{recursive:true});
    writeFileSync(owner,`pid=${process.pid}\nsupervisor=99999999\nchild=${child.pid}\nstartedEpoch=${Date.now()/1000-3}\nbudgetSeconds=1\n`);
    const result=spawnSync(lock,['status'],{env,encoding:'utf8',timeout:1000});
    assert.ifError(result.error);
    assert.equal(result.status,0,result.stderr);
    const [holder]=JSON.parse(result.stdout).holders;
    assert.equal(holder.wrapperAlive,false);
    assert.ok(holder.childPids.includes(child.pid));
    assert.ok(holder.ageSeconds>holder.budgetSeconds);
    assert.equal(holder.orphanOverBudget,true);
    process.kill(child.pid,0);
  } finally {
    child.kill('SIGKILL');
  }
}, {timeout:3000});

redTest('statusReportsOnlyLiveNestedGroupAfterWrapperDies', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_EXEC_SECS:'5'};
  const nestedPidFile=path.join(env.HOME,'nested-pid');
  const holder=start(['bash','-c',
    '"$1" python3 -c "import os,pathlib,signal,sys,time; signal.signal(signal.SIGHUP,signal.SIG_IGN); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(8)" "$2"; :',
    '_',lock,nestedPidFile],env);
  let guardianPid=0, rootPid=0, nestedPid=0, nestedGroup=0;
  try {
    try {nestedPid=await readPid(nestedPidFile,'nested job started');}
    catch(error) {throw new Error(`${error.message}: ${holder.output()}`);}
    const owner=path.join(path.dirname(env.MADO_HEAVY_LOCK),
      readdirSync(path.dirname(env.MADO_HEAVY_LOCK)).find(name=>name.endsWith('.owner')));
    const fields=Object.fromEntries(readFileSync(owner,'utf8').split('\n').filter(line=>line.includes('=')).map(line=>line.split(/=(.*)/s).slice(0,2)));
    guardianPid=Number(fields.pid);rootPid=Number(fields.child);
    nestedGroup=Number(spawnSync('/bin/ps',['-o','pgid=','-p',String(nestedPid)],{encoding:'utf8'}).stdout.trim());
    assert.ok(nestedGroup>0 && nestedGroup!==rootPid,'real nested job has a separate group');
    assert.ok(JSON.parse(spawnSync(lock,['status'],{env,encoding:'utf8'}).stdout).holders[0].childPids.includes(nestedPid),'nested job visible before wrapper loss');
    process.kill(guardianPid,'SIGSTOP');
    process.kill(holder.child.pid,'SIGSTOP');
    await until(()=>{
      const pids=[guardianPid,holder.child.pid];
      return pids.every(pid=>spawnSync('/bin/ps',['-o','stat=','-p',String(pid)],{encoding:'utf8'}).stdout.trim().startsWith('T'));
    },'all owners stopped before wrapper loss');
    process.kill(nestedGroup,'SIGKILL');
    await until(()=>{
      const stat=spawnSync('/bin/ps',['-o','stat=','-p',String(rootPid)],{encoding:'utf8'}).stdout.trim();
      return !stat || stat.startsWith('Z');
    },'root group exited naturally');
    process.kill(holder.child.pid,'SIGKILL');
    await new Promise(resolve=>setTimeout(resolve,100));
    writeFileSync(owner,readFileSync(owner,'utf8').replace(/startedEpoch=[^\n]+/,`startedEpoch=${Date.now()/1000-6}`));
    const result=spawnSync(lock,['status'],{env,encoding:'utf8',timeout:1000});
    assert.ifError(result.error);assert.equal(result.status,0,result.stderr);
    const [status]=JSON.parse(result.stdout).holders;
    assert.equal(status.wrapperAlive,false);
    assert.ok(status.childPids.includes(nestedPid),`registered nested group must appear: ${JSON.stringify({status,nestedPid,nestedGroup,owner:readFileSync(owner,'utf8'),ps:spawnSync('/bin/ps',['-o','pid=,pgid=,stat=','-p',[nestedPid,nestedGroup,guardianPid,rootPid].join(',')],{encoding:'utf8'}).stdout,output:holder.output()})}`);
    assert.equal(status.childPids.includes(rootPid),false,'root group has exited');
    assert.equal(status.orphanOverBudget,true);
    process.kill(nestedPid,0);
  } finally {
    if(nestedGroup>0 && nestedGroup!==process.pid) try {process.kill(-nestedGroup,'SIGKILL');} catch(error) {if(error.code!=='ESRCH')throw error;}
    if(guardianPid) try {process.kill(guardianPid,'SIGCONT');} catch(error) {if(error.code!=='ESRCH')throw error;}
    holder.child.kill('SIGCONT');holder.child.kill('SIGTERM');
    await holder.done;
  }
}, {timeout:12000});

redTest('statusIsReadOnlyAndMissingCommandStillExits64', () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_WAIT_SECS:'0'};
  const missing=spawnSync(lock,[],{env,encoding:'utf8',timeout:1000});
  assert.equal(missing.status,64,missing.stderr);
  assert.equal(existsSync(env.MADO_HEAVY_LOCK),false);
  const status=spawnSync(lock,['--status'],{env,encoding:'utf8',timeout:1000});
  assert.equal(status.status,0,status.stderr);
  assert.deepEqual(JSON.parse(status.stdout).holders,[]);
  assert.equal(existsSync(env.MADO_HEAVY_LOCK),false);
});

redTest('nestedCompletePublishesWhileAncestorAlive', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const status=path.join(env.HOME,'nested-status.json'), sibling=path.join(env.HOME,'sibling');
  const script='MADO_HEAVY_STATUS_PATH="$1" "$2" true; touch "$3"; sleep 1';
  const holder=start(['bash','-c',script,'_',status,lock,sibling],env);
  try {
    await until(()=>existsSync(sibling),'nested completed while ancestor is alive');
    process.kill(holder.child.pid,0);
    assert.ok(existsSync(status),'nested supervisor must publish local cleanup before ancestor exits');
    assert.equal(JSON.parse(readFileSync(status,'utf8')).cleanup,'complete');
  } finally {await holder.done;}
}, {timeout:7000});

redTest('realRunProcessGroupNeverReportsDrainedWithSurvivors', async () => {
  const env={...environment(),MADO_HEAVY_FAULT_QUERY:'1',MADO_HEAVY_LOCK_DRAIN_SECS:'0.1',MADO_MDPRO_LOCK:'off'};
  const pidFile=path.join(env.HOME,'survivor-pid');
  const status=path.join(env.HOME,'status.json');
  env.MADO_HEAVY_STATUS_PATH=status;
  const result=await run(['bash','-c',
    'python3 -c "import os,pathlib,signal,sys,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(2)" "$1" </dev/null >/dev/null 2>&1 & while ! test -s "$1"; do sleep 0.01; done; exit 1',
    '_',pidFile],env);
  assert.equal(result.code,70,result.output);
  assert.ok(existsSync(pidFile),'real descendant was launched');
  assert.equal(JSON.parse(readFileSync(status,'utf8')).cleanup,'incomplete');
  assert.match(result.output,/unknown|incomplete/i);
  const contenderEnv={...env};delete contenderEnv.MADO_HEAVY_FAULT_QUERY;
  delete contenderEnv.MADO_HEAVY_STATUS_PATH;
  assert.equal((await run(['true'],contenderEnv)).code,0);
  assert.throws(()=>process.kill(Number(readFileSync(pidFile,'utf8')),0),{code:'ESRCH'});
});

redTest('nestedExecutionKeepsLockUntilLastProtectedDescendantExits', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const hostPid=path.join(env.HOME,'host-pid'),hostDone=path.join(env.HOME,'host-done'),commandDone=path.join(env.HOME,'command-done');
  const script=`python3 -c 'import os,pathlib,sys,time; p=os.fork();
if p==0:
 os.setsid(); os.closerange(3,256); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(1); pathlib.Path(sys.argv[2]).touch(); os._exit(0)
os.waitpid(p,0) if False else None' "$1" "$2"; while ! test -s "$1"; do sleep 0.02; done; "$3" --register-host "$(cat "$1")"; result=$?; touch "$4"; exit $result`;
  const holder=start(['bash','-c',script,'_',hostPid,hostDone,lock,commandDone],env);
  await until(()=>existsSync(hostPid),'out-of-group host launched');
  await until(()=>existsSync(commandDone),'worker command completed');
  const contender=await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'0.2'});
  assert.equal(contender.code,75,contender.output);
  assert.equal((await holder.done).code,0,'host registration succeeded');
  assert.ok(existsSync(hostDone));
  assert.equal((await run(['true'],env)).code,0);
}, {timeout:7000});

redTest('guardianRetainsLockAfterSupervisorDeathWithOutOfGroupHost', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_WAIT_SECS:'2'};
  const hostPid=path.join(env.HOME,'host-pid'), registered=path.join(env.HOME,'registered');
  const script=`python3 -c 'import os,pathlib,sys,time; p=os.fork();
if p==0:
 os.setsid(); null=os.open("/dev/null",os.O_RDWR); os.dup2(null,0); os.dup2(null,1); os.dup2(null,2); os.closerange(3,256); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(2); os._exit(0)
' "$1"; while ! test -s "$1"; do sleep 0.02; done; "$2" --register-host "$(cat "$1")"; touch "$3"`;
  const holder=start(['bash','-c',script,'_',hostPid,lock,registered],env);
  await until(()=>existsSync(registered),'host registered before parent death');
  const pid=Number(readFileSync(hostPid,'utf8'));
  holder.child.kill('SIGKILL');
  await holder.done;
  const probe=await run(['bash','-c','if kill -0 "$1" 2>/dev/null; then exit 23; fi','_',String(pid)],env);
  assert.equal(probe.code,0,'competitor may enter only after host is absent');
  assert.throws(()=>process.kill(pid,0),{code:'ESRCH'});
}, {timeout:7000});

// #1146: the fixture publishes the guardian pid as write_text does (truncate, then write); publishDelay widens
// that window so a reader that trusts the file's existence alone reads '' (pid 0) on every run.
async function orphanedGuardianScenario({publishDelay=0}={}) {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const pidFile=path.join(env.HOME,'guardian-pid');
  const fixture=`import fcntl,os,pathlib,subprocess,sys,time
lock=pathlib.Path(os.environ['MADO_HEAVY_LOCK']);lock.parent.mkdir(parents=True,exist_ok=True)
fd=os.open(str(lock),os.O_CREAT|os.O_RDWR,0o600);fcntl.flock(fd,fcntl.LOCK_EX)
updates_r,updates_w=os.pipe();ready_r,ready_w=os.pipe()
owner=lock.parent/'heavy.lock.guardian-repro.owner'
log=lock.parent/'heavy.lock.guardian-repro.log'
with open(log,'ab',buffering=0) as error:
 guardian_env=dict(os.environ,MADO_HEAVY_GUARDIAN_OWNER=str(owner),MADO_HEAVY_GUARDIAN_SUPERVISOR=str(os.getpid()),MADO_HEAVY_GUARDIAN_ARGC='1')
 guardian=subprocess.Popen([sys.executable,'scripts/tdd/heavy-lock.py','--guardian',str(updates_r),str(ready_w)],env=guardian_env,pass_fds=(updates_r,ready_w,fd),start_new_session=True,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=error)
os.close(updates_r);os.close(ready_w)
assert os.read(ready_r,1)==b'R'
with open(sys.argv[1],'w') as published:
 time.sleep(float(sys.argv[2]));published.write(str(guardian.pid))
time.sleep(30)`;
  const supervisor=spawn('python3',['-c',fixture,pidFile,String(publishDelay)],{env,cwd:root,stdio:'ignore'});
  let guardianPid;
  try {
    await until(()=>existsSync(pidFile),'guardian ready');
    await readPid(pidFile,'guardian pid published'); // #1146: the file exists before its pid is written
    guardianPid=Number(readFileSync(pidFile,'utf8'));
    assert.ok(guardianPid>0,`guardian pid read before its publication completed (read ${JSON.stringify(readFileSync(pidFile,'utf8'))} as ${guardianPid})`);
    supervisor.kill('SIGKILL');
    await new Promise(resolve=>supervisor.once('close',resolve));
    const contender=await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'1'});
    assert.equal(contender.code,0,'orphaned guardian must release flock within one second');
    const owner=readFileSync(path.join(env.HOME,'.mado/locks/heavy.lock.guardian-repro.owner'),'utf8');
    assert.match(owner,new RegExp(`^pid=${guardianPid}$`,'m'));
    assert.match(owner,/^cmd=.+heavy-lock.py --guardian/m);
    assert.match(owner,/^started=.+/m);
    assert.match(readFileSync(path.join(env.HOME,'.mado/locks/heavy.lock.guardian-repro.log'),'utf8'),/root was never published/);
  } finally {
    supervisor.kill('SIGKILL');
    if(guardianPid>0) try {process.kill(guardianPid,'SIGKILL');} catch(error) {if(error.code!=='ESRCH')throw error;}
  }
}

redTest('orphanedGuardianWithoutRootReleasesFlockAndLeavesDiagnostics', () => orphanedGuardianScenario(), {timeout:7000});

redTest('orphanedGuardianPidIsReadOnlyAfterItsPublicationCompletes', () => orphanedGuardianScenario({publishDelay:0.3}), {timeout:7000});

redTest('orphanedGuardianDiagnosticsNeverPersistJobArguments', async () => {
  const env=environment();
  const ready=path.join(env.HOME,'worker-ready');
  const secret='credential=picsee-fixture-secret-666';
  const holder=start(['python3','-c',
    'import pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text("ready"); time.sleep(30)',
    ready,secret],env);
  try {
    await until(()=>existsSync(ready),'worker launched');
    holder.child.kill('SIGKILL');
    await holder.done;
    const diagnostics=path.join(env.HOME,'.mado/locks');
    await until(()=>readdirSync(diagnostics).some(name=>name.endsWith('.log') &&
      readFileSync(path.join(diagnostics,name),'utf8').includes('supervisor disappeared')),
      'guardian orphan cleanup');
    const files=readdirSync(diagnostics).filter(name=>/heavy\.lock\.guardian-.*\.(owner|log)$/.test(name));
    assert.equal(files.length,2,'orphan diagnostics are retained');
    for(const name of files) {
      assert.equal(readFileSync(path.join(diagnostics,name),'utf8').includes(secret),false,
        `${name} must not retain the job argument`);
    }
    assert.match(readFileSync(path.join(diagnostics,files.find(name=>name.endsWith('.owner'))),'utf8'),
      /^job=argc=\d+$/m);
  } finally {
    holder.child.kill('SIGKILL');
  }
}, {timeout:7000});

redTest('guardianRootPublicationHasDeadlineWhileSupervisorLives', async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const ready=path.join(env.HOME,'ready');
  const fixture=`import fcntl,os,pathlib,subprocess,sys,time
lock=pathlib.Path(os.environ['MADO_HEAVY_LOCK']);lock.parent.mkdir(parents=True,exist_ok=True)
fd=os.open(str(lock),os.O_CREAT|os.O_RDWR,0o600);fcntl.flock(fd,fcntl.LOCK_EX)
r,w=os.pipe();rr,rw=os.pipe()
owner=lock.parent/'heavy.lock.guardian-deadline.owner';log=lock.parent/'heavy.lock.guardian-deadline.log'
with open(log,'ab',buffering=0) as error:
 env=dict(os.environ,MADO_HEAVY_GUARDIAN_OWNER=str(owner),MADO_HEAVY_GUARDIAN_SUPERVISOR=str(os.getpid()),MADO_HEAVY_GUARDIAN_ARGC='1')
 guardian=subprocess.Popen([sys.executable,'scripts/tdd/heavy-lock.py','--guardian',str(r),str(rw)],env=env,pass_fds=(r,rw,fd),start_new_session=True,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=error)
os.close(r);os.close(rw);assert os.read(rr,1)==b'R'
pathlib.Path(sys.argv[1]).write_text(str(guardian.pid))
time.sleep(30)`;
  const supervisor=spawn('python3',['-c',fixture,ready],{env,cwd:root,stdio:'ignore'});
  let guardianPid;
  try {
    await until(()=>existsSync(ready),'guardian ready');
    await readPid(ready,'guardian pid published'); // #1146
    guardianPid=Number(readFileSync(ready,'utf8'));
    const log=path.join(env.HOME,'.mado/locks/heavy.lock.guardian-deadline.log');
    await until(()=>readFileSync(log,'utf8').includes('root was never published before deadline'),
      'guardian publication deadline');
    assert.equal(supervisor.exitCode,null,'supervisor is still alive at guardian deadline');
    assert.match(readFileSync(path.join(env.HOME,'.mado/locks/heavy.lock.guardian-deadline.owner'),'utf8'),
      new RegExp(`^pid=${guardianPid}$`,'m'));
  } finally {
    supervisor.kill('SIGKILL');
    await new Promise(resolve=>supervisor.once('close',resolve));
    if(guardianPid) try {process.kill(guardianPid,'SIGKILL');} catch(error) {if(error.code!=='ESRCH')throw error;}
  }
  assert.equal((await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'1'})).code,0);
}, {timeout:7000});

redTest('ciAppInvocationPreservesHeldSupervision', async () => {
  const env={...environment(),MADO_HEAVY_LOCK_HELD:'1',MADO_HEAVY_CI_TOP_LEVEL:'1',
    MADO_HEAVY_CI_TEST:'1',MADO_MDPRO_LOCK:'off'};
  const statusPath=path.join(env.HOME,'ci-status.json');env.MADO_HEAVY_STATUS_PATH=statusPath;
  const result=await run(['bash','-c','test -n "$MADO_HEAVY_CONTROL_FD" && test "$MADO_HEAVY_LOCK_HELD" = 1'],env);
  assert.equal(result.code,0,result.output);
  assert.equal(JSON.parse(readFileSync(statusPath,'utf8')).cleanup,'complete');
  const workflow=readFileSync(path.join(root,'.github/workflows/ci.yml'),'utf8');
  const step=workflow.slice(workflow.indexOf('- name: Run App tests'),workflow.indexOf('- name: Report App test evidence'));
  assert.match(step,/MADO_HEAVY_CI_TOP_LEVEL/);
  assert.match(step,/MADO_HEAVY_LOCK_EXEC_SECS=2400 scripts\/heavy-lock\.sh node scripts\/tdd\/app-lane\.mjs/);
});
redTest('ciSupervisedAppStepsOutlastTheirOwnDeadlines', () => {
  const workflow=readFileSync(path.join(root,'.github/workflows/ci.yml'),'utf8');
  const app=workflow.slice(workflow.indexOf('- name: Run App tests'),workflow.indexOf('- name: Report App test evidence'));
  const compare=workflow.slice(workflow.indexOf('- name: Run App host comparison'),workflow.indexOf('- name: Upload App host comparison'));
  const repeat=app.match(/MADO_HEAVY_LOCK_EXEC_SECS=(\d+) scripts\/heavy-lock\.sh node scripts\/ci\/app-repeat\.mjs/);
  const ordinary=app.match(/MADO_HEAVY_LOCK_EXEC_SECS=(\d+) scripts\/heavy-lock\.sh node scripts\/tdd\/app-lane\.mjs/);
  const hosted=compare.match(/MADO_HEAVY_LOCK_EXEC_SECS:\s*['"]?(\d+)/);
  assert.ok(repeat,'repeat outer budget is explicit');
  assert.ok(ordinary,'App lane outer budget is explicit');
  assert.ok(hosted,'comparison outer budget is explicit');
  assert.ok(Number(repeat[1])>=6900 && Number(repeat[1])<=7200,'repeat fits 115-minute deadline and 120-minute job');
  assert.ok(Number(ordinary[1])>=2100 && Number(ordinary[1])<=2700,'App lane fits native deadline and 45-minute job');
  assert.ok(Number(hosted[1])>=6900 && Number(hosted[1])<=7200,'comparison fits 115-minute deadline and 120-minute job');
});
test('uses picsee machine-wide default and exports nesting flag', () => {
  const env = environment();
  const r = spawnSync(lock, ['bash', '-c', 'test "$MADO_HEAVY_LOCK_HELD" = 1 && test -f "$HOME/.mado/locks/heavy.lock"'], { env });
  assert.equal(r.status, 0, r.stderr.toString());
});
test('two independent invocations serialize command lifetimes', async () => {
  const env = environment();
  const events = path.join(env.HOME, 'events');
  const cmd = ['bash', '-c', 'echo start >> "$1"; sleep 0.3; echo end >> "$1"', '_', events];
  const results = await Promise.all([run(cmd, env), run(cmd, env)]);
  assert.deepEqual(results.map(r => r.code), [0, 0]);
  assert.equal(readFileSync(events, 'utf8'), 'start\nend\nstart\nend\n');
});
test('nested use shares held flag without deadlock', () => {
  const env = environment();
  // The explicit exit keeps Bash as parent on Linux while preserving nested status.
  const r = spawnSync(lock, ['bash', '-c', 'test "$MADO_HEAVY_LOCK_HELD" = 1 && "$1" true; status=$?; exit "$status"', '_', lock], { env, timeout: 5000 });
  assert.equal(r.status, 0, r.stderr.toString());
});
test('preserves child exit code', () => {
  assert.equal(spawnSync(lock, ['bash', '-c', 'exit 23'], { env: environment() }).status, 23);
});
test('TERM reaches child group before releasing the lock', async () => {
  const env = environment();
  const ready = path.join(env.HOME, 'ready');
  const stopped = path.join(env.HOME, 'stopped');
  const child = spawn(lock, ['bash', '-c', 'trap \'echo stopped > "$2"; exit 0\' TERM; touch "$1"; while :; do sleep 0.1; done', '_', ready, stopped], { env });
  child.stdout.resume(); child.stderr.resume();
  const done = new Promise(resolve => child.on('close', (code, signal) => resolve({code, signal})));
  for (let i = 0; i < 100 && !existsSync(ready); i++) await new Promise(r => setTimeout(r, 20));
  assert.ok(existsSync(ready), 'child started');
  child.kill('SIGTERM');
  assert.equal((await done).signal, 'SIGTERM');
  assert.ok(existsSync(stopped), 'child received TERM');
  assert.equal((await run(['true'], env)).code, 0, 'lock available after termination');
});
test('HUP stops the command before releasing the lock', async () => {
  const env = environment();
  const ready = path.join(env.HOME, 'ready');
  const stopped = path.join(env.HOME, 'stopped');
  // Natural completion is bounded so a failing baseline leaves no orphan job.
  const child = spawn(lock, ['bash', '-c', 'trap \'echo stopped > "$2"; exit 0\' TERM; touch "$1"; sleep 0.8', '_', ready, stopped], { env });
  child.stdout.resume(); child.stderr.resume();
  const done = new Promise(resolve => child.on('close', (code, signal) => resolve({code, signal})));
  for (let i = 0; i < 100 && !existsSync(ready); i++) await new Promise(r => setTimeout(r, 20));
  assert.ok(existsSync(ready));
  child.kill('SIGHUP');
  assert.equal((await done).signal, 'SIGHUP');
  assert.ok(existsSync(stopped), 'child must receive termination before lock release');
  assert.equal((await run(['true'], env)).code, 0, 'lock available after hangup');
});

for (const sig of ['SIGINT', 'SIGHUP']) {
  redTest(`groupDirected${sig}StopsWorkerAndReleasesLock`, async () => {
    const env={...environment(), MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1'};
    const pidFile=path.join(env.HOME,'group-worker');
    const child=spawn(lock,['python3','-c',
      'import os,pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(3)',pidFile],
      {env,cwd:root,detached:true,stdio:['ignore','pipe','pipe']});
    let output=''; child.stdout.on('data',b=>output+=b);child.stderr.on('data',b=>output+=b);
    const done=new Promise((resolve,reject)=>{child.on('error',reject);child.on('close',(code,signal)=>resolve({code,signal}));});
    try {
      await until(()=>existsSync(pidFile),'worker launched');
      await readPid(pidFile,'worker pid published'); // #1146
      process.kill(-child.pid,sig);
      const result=await done;
      assert.equal(result.signal,sig,output);
      const pid=Number(readFileSync(pidFile,'utf8'));
      assert.throws(()=>process.kill(pid,0),{code:'ESRCH'},'group cancellation drains worker');
      assert.equal((await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'0.5'})).code,0,
        'lock released after worker drain');
    } finally {
      try {process.kill(-child.pid,'SIGKILL');} catch(error) {if(error.code!=='ESRCH')throw error;}
      await done;
    }
  }, {timeout:10000});
}

redTest('guardianLossStillDrainsWorkerBeforeExit70', async () => {
  const env={...environment(),MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1'};
  const pidFile=path.join(env.HOME,'worker-pid');
  const holder=start(['python3','-c',
    'import os,pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(3)',pidFile],env);
  try {
    await until(()=>existsSync(pidFile),'worker launched');
    await readPid(pidFile,'worker pid published'); // #1146
    const rows=spawnSync('ps',['-axo','pid=,ppid=,command='],{encoding:'utf8'});
    assert.equal(rows.status,0,rows.stderr);
    const guardianPid=rows.stdout.split('\n').map(line=>line.trim().match(/^(\d+)\s+(\d+)\s+.*heavy-lock\.py --guardian /))
      .filter(Boolean).find(match=>Number(match[2])===holder.child.pid)?.[1];
    assert.ok(guardianPid,'guardian process found');
    const began=Date.now();
    process.kill(Number(guardianPid),'SIGKILL');
    const result=await holder.done;
    assert.ok(Date.now()-began<1500,'guardian loss stops the worker promptly');
    assert.equal(result.code,70,result.output);
    assert.throws(()=>process.kill(Number(readFileSync(pidFile,'utf8')),0),{code:'ESRCH'});
    assert.equal(existsSync(env.MADO_MDPRO_LOCK),false,
      'verified guardian-loss cleanup releases shared ownership');
    assert.equal((await run(['true'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'0.5'})).code,0,
      'guardian-loss cleanup released both locks');
  } finally {
    holder.child.kill('SIGTERM');
    await holder.done;
  }
}, {timeout:10000});

async function until(check, message) {
  for (let i = 0; i < 200 && !check(); i++) await new Promise(r => setTimeout(r, 20));
  assert.ok(check(), message);
}
// #759: a job's pid file exists before its pid is written.
async function readPid(file, message) {
  await until(()=>existsSync(file)&&Number(readFileSync(file,'utf8'))>0, message);
  await until(()=>existsSync(file), message);
  return Number(readFileSync(file,'utf8'));
}
test('#759 readPid never reads a created but still empty pid file as pid 0', async () => {
  const dir=mkdtempSync(path.join(os.tmpdir(),'heavy-pid-')), file=path.join(dir,'pid');
  writeFileSync(file,'');
  const write=setTimeout(()=>writeFileSync(file,'4321\n'),100);
  try {
    assert.equal(await readPid(file,'pid written'),4321);
  } finally { clearTimeout(write); rmSync(dir,{recursive:true,force:true}); }
});
function start(args, env) {
  const child = spawn(lock, args, { env, cwd: root });
  let output = '';
  child.stdout.on('data', b => output += b); child.stderr.on('data', b => output += b);
  const done = new Promise((resolve,reject) => {
    child.on('error',reject);child.on('close',(code,signal) => resolve({code,signal,output}));
  });
  return {child,done,output:()=>output};
}
test('SIGKILLed supervisor drains its child before admitting two waiters', {timeout:25000}, async () => {
  const env={...environment(),MADO_MDPRO_LOCK:'off'};
  const events=path.join(env.HOME,'events');
  const release=path.join(env.HOME,'release');
  const holder=start(['bash','-c','echo holder-start >> "$1"; for ((i=0;i<600;i++)); do test -f "$2" && break; sleep 0.02; done; echo holder-end >> "$1"','_',events,release],env);
  await until(()=>existsSync(events),'holder starts');
  const cmd=['bash','-c','echo start >> "$1"; sleep 0.1; echo end >> "$1"','_',events];
  const waiters=[start(cmd,env),start(cmd,env)];
  try {
    await until(()=>waiters.every(w=>w.output().includes('waiting')),'both waiters queue before kill');
    const exited=new Promise(resolve=>holder.child.on('exit',(code,signal)=>resolve({code,signal})));
    holder.child.kill('SIGKILL');
    assert.equal((await exited).signal,'SIGKILL');
    await until(()=>readFileSync(events,'utf8').includes('start\nend\nstart\nend\n'),
      'guardian drains the holder and admits both waiters');
    assert.equal(readFileSync(events,'utf8').includes('holder-end'),false,
      'the killed supervisor does not leave the holder running');
  } finally {
    writeFileSync(release,'release');
    await holder.done;
    const result=await Promise.all(waiters.map(w=>w.done));
    assert.deepEqual(result.map(r=>r.code),[0,0]);
  }
  assert.equal(readFileSync(events,'utf8'),'holder-start\nstart\nend\nstart\nend\n');
});
test('three-way contention never overlaps', {timeout:25000}, async () => {
  const env=environment();
  const events=path.join(env.HOME,'events');
  const active=path.join(env.HOME,'active');
  const cmd=['bash','-c','mkdir "$2" || exit 22; echo start >> "$1"; sleep 0.2; echo end >> "$1"; rmdir "$2"','_',events,active];
  const result=await Promise.all([run(cmd,env),run(cmd,env),run(cmd,env)]);
  assert.deepEqual(result.map(r=>r.code),[0,0,0]);
  assert.equal(readFileSync(events,'utf8'),'start\nend\nstart\nend\nstart\nend\n');
});
test('lock wait timeout keeps exit 75 without entering the command', async () => {
  const env=environment();
  const ready=path.join(env.HOME,'ready');
  const holder=start(['bash','-c','touch "$1"; sleep 4','_',ready],env);
  try {
    await until(()=>existsSync(ready),'holder owns kernel lock');
    const waiting=await run(['bash','-c','echo must-not-run'],{...env,MADO_HEAVY_LOCK_WAIT_SECS:'1'});
    assert.equal(waiting.code,75);
    assert.doesNotMatch(waiting.output,/must-not-run/);
  } finally {
    holder.child.kill('SIGTERM');
    await holder.done;
  }
});

// #1260: one heavy lock. The tool never reads, creates, changes or deletes mdpro's former
// directory lock, and MADO_MDPRO_LOCK / PICSEE_MDPRO_LOCK have no effect. Every path is
// private to this test's temporary HOME.
const pause = ms => new Promise(r => setTimeout(r, ms));
// One snapshot function, used by the test and (as source) inside the job, so "during" and
// "before/after" are compared in the same form.
const pathStateSource = `(p) => {
  const fs = require('node:fs'), path = require('node:path');
  // The parent's mtime and entries catch a create-then-remove of the path itself.
  const parentDir = path.dirname(p);
  const parent = fs.existsSync(parentDir) ? {mtimeMs: fs.statSync(parentDir).mtimeMs, entries: fs.readdirSync(parentDir).sort()} : 'absent';
  let s;
  try { s = fs.lstatSync(p); } catch (error) { if (error.code === 'ENOENT') return {state: 'absent', parent}; throw error; }
  const dir = s.isDirectory(), owner = path.join(p, 'owner');
  return {state: dir ? 'dir' : s.isFile() ? 'file' : 'other', ino: s.ino, mtimeMs: s.mtimeMs, parent,
    entries: dir ? fs.readdirSync(p).sort() : null,
    bytes: dir ? (fs.existsSync(owner) ? fs.readFileSync(owner, 'utf8') : null) : fs.readFileSync(p, 'utf8')};
}`;
const pathState = new Function('require', `return (${pathStateSource})`)(createRequire(import.meta.url));
async function deadPid() { const dead = spawn('true'); await new Promise(r => dead.on('close', r)); return dead.pid; }
async function makeMdproShape(p, shape) {
  const owner = pid => `pid=${pid}\nstarted=fixture\ncwd=/fixture\ncmd=argc=1\n`;
  if (shape === 'absent') return;
  mkdirSync(path.dirname(p), {recursive: true});
  if (shape === 'plain file') { writeFileSync(p, 'peer'); return; }
  mkdirSync(p);
  if (shape === 'live-owner directory') writeFileSync(path.join(p, 'owner'), owner(process.pid));
  if (shape === 'dead-owner directory') writeFileSync(path.join(p, 'owner'), owner(await deadPid()));
}
const mdproShapes = ['absent', 'live-owner directory', 'dead-owner directory', 'ownerless directory', 'plain file'];
// Runs one job that records the path's state and the job's MDPRO_HEAVY_LOCK_HELD while it runs.
async function runRecordingMdproPath(env, target) {
  const markers = path.join(env.HOME, 'markers'); mkdirSync(markers, {recursive: true});
  const marker = path.join(markers, `during-${Math.random().toString(16).slice(2)}`);
  const job = [process.execPath, '-e',
    `const state=(${pathStateSource})(process.argv[1]);` +
    `require('node:fs').writeFileSync(process.argv[2], JSON.stringify({state, flag: process.env.MDPRO_HEAVY_LOCK_HELD ?? 'unset'}));`,
    target, marker];
  const began = Date.now();
  const result = await run(job, env);
  return {...result, elapsed: Date.now() - began, during: existsSync(marker) ? JSON.parse(readFileSync(marker, 'utf8')) : null};
}
function mdproFreeEnvironment(extra = {}) {
  const env = {...environment(), MADO_HEAVY_LOCK_WAIT_SECS: '1', ...extra};
  delete env.MADO_MDPRO_LOCK; delete env.PICSEE_MDPRO_LOCK; delete env.MDPRO_HEAVY_LOCK_HELD;
  return env;
}
async function assertMdproPathIgnored(env, target, label) {
  const before = pathState(target);
  const result = await runRecordingMdproPath(env, target);
  assert.equal(result.code, 0, `${label}: the job must run at once: ${result.output}`);
  assert.ok(result.elapsed < 5000, `${label}: admitted without waiting (${result.elapsed} ms)`);
  assert.doesNotMatch(result.output, /mdpro|not a directory|held by/, `${label}: no mdpro wait or diagnostic`);
  assert.deepEqual(result.during?.state, before, `${label}: the path is unchanged while the job runs`);
  assert.deepEqual(pathState(target), before, `${label}: the path is unchanged afterwards`);
  return result;
}

redTest('i1260DefaultMdproPathNeverBlocksOrChanges', async () => {
  for (const shape of mdproShapes) {
    const env = mdproFreeEnvironment();
    const target = path.join(env.HOME, '.cache/mdpro-heavy.lock');
    await makeMdproShape(target, shape);
    const result = await assertMdproPathIgnored(env, target, shape);
    assert.equal(result.during.flag, 'unset', `${shape}: the job never sees MDPRO_HEAVY_LOCK_HELD`);
    if (shape === 'absent') assert.equal(existsSync(path.join(env.HOME, '.cache')), false, 'absent: not even its parent is created');
  }
}, {timeout: 30000});

redTest('i1260LeftoverMdproVariablesHaveNoEffect', async () => {
  const baseline = await runRecordingMdproPath(mdproFreeEnvironment(), path.join(scratch, 'no-such-path'));
  assert.equal(baseline.code, 0, baseline.output);
  assert.equal(baseline.during.flag, 'unset', 'baseline: the job never sees MDPRO_HEAVY_LOCK_HELD');
  for (const name of ['MADO_MDPRO_LOCK', 'PICSEE_MDPRO_LOCK']) {
    for (const value of ['live-owner directory', 'absent path', 'off']) {
      const env = mdproFreeEnvironment();
      // Its own folder: the tool writes .mado/ under HOME, the parent snapshot must not see that.
      const target = path.join(env.HOME, 'mdpro-path/leftover-mdpro.lock');
      if (value === 'live-owner directory') await makeMdproShape(target, value);
      else mkdirSync(path.dirname(target), {recursive: true});
      env[name] = value === 'off' ? 'off' : target;
      const result = await assertMdproPathIgnored(env, target, `${name}=${value}`);
      assert.equal(result.during.flag, baseline.during.flag, `${name}=${value}: same job environment as the baseline`);
    }
  }
}, {timeout: 30000});

test('a plain file at an explicit MADO_MDPRO_LOCK path no longer fails the run', async () => {
  const env = mdproFreeEnvironment();
  const target = path.join(env.HOME, 'mdpro-path/mdpro.lock');
  await makeMdproShape(target, 'plain file');
  env.MADO_MDPRO_LOCK = target;
  await assertMdproPathIgnored(env, target, 'plain file');
  assert.equal(readFileSync(target, 'utf8'), 'peer');
});

// While a job holds the flock, a probe with no wait budget exits 75 without launching.
async function flockHeld(env) {
  const probe = await run(['bash', '-c', 'echo probe-entered'], {...env, MADO_HEAVY_LOCK_WAIT_SECS: '0'});
  assert.ok([0, 75].includes(probe.code), probe.output);
  assert.equal(/probe-entered/.test(probe.output), probe.code === 0, probe.output);
  return probe.code === 75;
}

test('exits and signals propagate under the flock alone', async () => {
  for (const ending of ['exit 0', 'exit 3', 'kill -TERM $$']) {
    const env = mdproFreeEnvironment();
    const result = await run(['bash', '-c', ending], env);
    assert.equal(result.code, ending === 'exit 0' ? 0 : ending === 'exit 3' ? 3 : null, result.output);
    assert.equal(result.signal, ending.startsWith('kill') ? 'SIGTERM' : null, result.output);
    assert.equal(await flockHeld(env), false, `${ending}: the flock is free afterwards`);
  }
});

test('INT and TERM keep the flock through the group kill grace', async () => {
  for (const sig of ['SIGINT', 'SIGTERM']) {
    // The grace is long enough for a cold probe on a loaded Mac; the job outlives it and is KILLed.
    const env = {...environment(), MADO_HEAVY_LOCK_KILL_GRACE_SECS: '4'};
    const ready = path.join(env.HOME, 'ready');
    const job = start(['python3', '-c', 'import os,signal,time,pathlib,sys; signal.signal(signal.SIGTERM,signal.SIG_IGN); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(8)', ready], env);
    const pid = await readPid(ready, 'ignoring child started');
    try {
      job.child.kill(sig); await pause(150);
      process.kill(pid, 0);
      assert.equal(await flockHeld(env), true, `${sig}: the flock stays held while the child ignores TERM`);
    } finally { await job.done; }
    assert.equal((await job.done).signal, sig);
    assert.throws(() => process.kill(pid, 0), {code: 'ESRCH'});
    assert.equal(await flockHeld(env), false, `${sig}: released after the group is gone`);
  }
});

test('AC-6 the job never receives an mdpro flag; direct HELD needs a credential', async () => {
  for (const direct of [false, true]) {
    const env = {...environment(), MADO_MDPRO_LOCK: 'off', MADO_HEAVY_LOCK_HELD: direct ? '1' : ''};
    const result = await run(['bash', '-c', 'test -z "$MDPRO_HEAVY_LOCK_HELD"'], env);
    assert.equal(result.code, direct ? 70 : 0, result.output);
    assert.equal(existsSync(env.MADO_HEAVY_LOCK), !direct);
  }
  const unset = await run(['bash', '-c', 'test -z "${MDPRO_HEAVY_LOCK_HELD+x}"'], mdproFreeEnvironment());
  assert.equal(unset.code, 0, `default settings export no MDPRO_HEAVY_LOCK_HELD: ${unset.output}`);
  assert.equal((await run(['bash', '-c', 'test "$MDPRO_HEAVY_LOCK_HELD" = 1'], {...environment(), MADO_HEAVY_LOCK_HELD: '1', MDPRO_HEAVY_LOCK_HELD: '1'})).code, 70);
});

test('B2 leader exit keeps the flock until the same-group worker finishes', async () => {
  for (const ending of ['exit 3', 'kill -TERM $$']) {
    const env = environment(), ready = path.join(env.HOME, 'worker'), done = path.join(env.HOME, 'done'), release = path.join(env.HOME, 'release');
    // The worker ends only when released, so the probe below cannot race its exit.
    const job = start(['bash', '-c', `(touch "$1"; while ! test -f "$3"; do sleep 0.02; done; touch "$2") & ${ending}`, '_', ready, done, release], env);
    try {
      await until(() => existsSync(ready), 'background worker started');
      await pause(200);
      assert.equal(existsSync(done), false, 'worker still running');
      assert.equal(await flockHeld(env), true, 'flock held for the worker after the leader exited');
    } finally { writeFileSync(release, ''); await job.done; }
    assert.ok(existsSync(done));
    const result = await job.done;
    assert.equal(result.code, ending === 'exit 3' ? 3 : null, result.output);
    assert.equal(result.signal, ending === 'exit 3' ? null : 'SIGTERM');
    assert.equal(await flockHeld(env), false, 'released after the worker finished');
  }
});

test('N2 reverse nesting refuses before the flock and leaves an mdpro path untouched', async () => {
  const env = {...environment(), MDPRO_HEAVY_LOCK_HELD: '1', MADO_HEAVY_LOCK_WAIT_SECS: '0.2'};
  await makeMdproShape(env.MADO_MDPRO_LOCK, 'live-owner directory');
  const before = pathState(env.MADO_MDPRO_LOCK);
  const result = await run(['bash', '-c', 'test "$MADO_HEAVY_LOCK_HELD" = 1 && test "$MDPRO_HEAVY_LOCK_HELD" = 1 && test -f "$MADO_HEAVY_LOCK"'], env);
  assert.equal(result.code, 70, result.output);
  assert.match(result.output, /no verified handoff/);
  assert.equal(existsSync(env.MADO_HEAVY_LOCK), false);
  assert.deepEqual(pathState(env.MADO_MDPRO_LOCK), before);
});

for (const mode of ['survivors']) {
  test(`fault injection: ${mode}`, () => {
    const env = {...environment(), MADO_HEAVY_LOCK_WAIT_SECS: '0.1', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0'};
    const result = spawnSync('python3', ['scripts/tdd/fixtures/heavy-lock-faults.py', 'scripts/tdd/heavy-lock.py', mode], {env, encoding: 'utf8', timeout: 5000});
    assert.ifError(result.error);
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stderr, /Traceback/);
    assert.match(result.stderr, /WARNING.*incomplete cleanup.*123456789/);
  });
}

test('R1 reverse nesting fails promptly without disturbing the flock holder', async () => {
  const env = environment(), ready = path.join(env.HOME, 'ready'), release = path.join(env.HOME, 'release');
  const holder = start(['bash', '-c', 'touch "$1"; while ! test -f "$2"; do sleep 0.02; done', '_', ready, release], env);
  try {
    await until(() => existsSync(ready), 'holder owns the flock');
    const began = Date.now();
    const nested = spawnSync(lock, ['echo', 'must-not-launch'], {env: {...env, MDPRO_HEAVY_LOCK_HELD: '1'}, encoding: 'utf8', timeout: 1500});
    assert.ifError(nested.error);
    assert.equal(nested.status, 70, nested.stderr);
    assert.ok(Date.now() - began < 1500);
    assert.match(nested.stderr, /no verified handoff/);
    assert.doesNotMatch(nested.stdout, /must-not-launch/);
    process.kill(holder.child.pid, 0);
    assert.equal(await flockHeld(env), true, 'the holder keeps the flock');
  } finally { writeFileSync(release, ''); }
  assert.equal((await holder.done).code, 0);
});

// #1260 compatibility with a copy of the tool from before the change (another worktree, an
// older pane). It is the commit this branch started from; agent-tests check out full history.
const OLD_TOOL_COMMIT = 'ca23177c55862aea8f4d76c3d34e961455ad881f';
function oldToolCopy() {
  const dir = mkdtempSync(path.join(scratch, 'old-tool-'));
  mkdirSync(path.join(dir, 'scripts/tdd'), {recursive: true});
  for (const file of ['scripts/heavy-lock.sh', 'scripts/tdd/heavy-lock.py']) {
    const shown = spawnSync('git', ['show', `${OLD_TOOL_COMMIT}:${file}`], {cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024});
    if (shown.status !== 0) assert.fail(`the pinned old tool ${OLD_TOOL_COMMIT} is unavailable (${file}): ${shown.stderr}`);
    writeFileSync(path.join(dir, file), shown.stdout, {mode: 0o755});
  }
  return path.join(dir, 'scripts/heavy-lock.sh');
}
function startWith(tool, args, env) {
  const child = spawn(tool, args, {env, cwd: root});
  let output = '';
  child.stdout.on('data', b => output += b); child.stderr.on('data', b => output += b);
  const done = new Promise((resolve, reject) => { child.on('error', reject); child.on('close', (code, signal) => resolve({code, signal, output})); });
  return {child, done, output: () => output};
}

test('i1260OldAndNewToolCopiesExcludeEachOther', {timeout: 30000}, async () => {
  const tools = {old: oldToolCopy(), new: lock};
  for (const [first, second] of [['old', 'new'], ['new', 'old']]) {
    const env = environment(), events = path.join(env.HOME, 'events'), release = path.join(env.HOME, 'release');
    const holder = startWith(tools[first], ['bash', '-c', 'echo "$2-start" >> "$1"; while ! test -f "$3"; do sleep 0.02; done; echo "$2-end" >> "$1"', '_', events, first, release], env);
    let waiter;
    try {
      await until(() => existsSync(events), `${first} holder started`);
      waiter = startWith(tools[second], ['bash', '-c', 'echo "$2-start" >> "$1"; echo "$2-end" >> "$1"', '_', events, second], env);
      await until(() => waiter.output().includes('waiting for'), `${second} waits for the ${first} holder`);
      await pause(200);
      assert.equal(readFileSync(events, 'utf8'), `${first}-start\n`, `${second} must not enter beside ${first}`);
    } finally { writeFileSync(release, ''); }
    const results = await Promise.all([holder.done, waiter.done]);
    assert.deepEqual(results.map(r => r.code), [0, 0], results.map(r => r.output).join(''));
    assert.equal(readFileSync(events, 'utf8'), `${first}-start\n${first}-end\n${second}-start\n${second}-end\n`);
    assert.equal(existsSync(env.MADO_MDPRO_LOCK), false, 'the old copy released its private directory');
  }
});

test('i1260OldNestedJobUnderNewParentRunsWithoutAnMdproDirectory', {timeout: 30000}, async () => {
  const old = oldToolCopy();
  const env = environment(), marker = path.join(env.HOME, 'old-nested-ran');
  // New parent → old nested supervisor: the old copy skips its directory when nested (HELD).
  const result = await run(['bash', '-c', '"$1" touch "$2"; status=$?; exit "$status"', '_', old, marker], env);
  assert.equal(result.code, 0, result.output);
  assert.ok(existsSync(marker), 'the old nested job ran');
  assert.equal(existsSync(env.MADO_MDPRO_LOCK), false, 'no mdpro directory was created at any level');
});

test('i1260NestedJobUnderOldParentWithMdproFlagIsAdmitted', {timeout: 30000}, async () => {
  const old = oldToolCopy();
  const env = environment(), marker = path.join(env.HOME, 'grandchild-ran');
  // Old parent → new nested supervisor → new grandchild supervisor; each level keeps its shell running.
  // The grandchild still sees the old parent's flag: the new tool neither strips it nor refuses it
  // while the handoff it forwards says the old parent holds the directory (shared=parent_shared).
  const script = 'test "$MDPRO_HEAVY_LOCK_HELD" = 1 || exit 41; "$1" bash -c \'"$1" bash -c "test \\"\\$MDPRO_HEAVY_LOCK_HELD\\" = 1 && touch \\"\\$1\\"" _ "$2"; status=$?; exit "$status"\' _ "$1" "$2"; status=$?; exit "$status"';
  const result = await new Promise((resolve, reject) => {
    const child = spawn(old, ['bash', '-c', script, '_', lock, marker], {env, cwd: root});
    let output = ''; child.stdout.on('data', b => output += b); child.stderr.on('data', b => output += b);
    child.on('error', reject); child.on('close', code => resolve({code, output}));
  });
  assert.equal(result.code, 0, result.output);
  assert.ok(existsSync(marker), 'the new grandchild ran');
  assert.equal(existsSync(env.MADO_MDPRO_LOCK), false, 'the old parent released its private directory');
});

// F5: exercise the real process listing with an unreaped zombie.
test('F5 real-kernel unreaped zombie group drains without exception', () => {
  const r = spawnSync('python3', ['scripts/tdd/fixtures/heavy-lock-faults.py', 'scripts/tdd/heavy-lock.py', 'zombie-group'], {env: environment(), timeout: 5000});
  assert.equal(r.status, 0, r.stderr.toString());
  assert.doesNotMatch(r.stderr.toString(), /Traceback/);
});
redTest('fix1ProcOwnershipProofRejectsPgrpZeroZombieStraddleAndReadErrors', () => {
  const r = spawnSync('python3', ['scripts/tdd/fixtures/heavy-lock-faults.py', 'scripts/tdd/heavy-lock.py', 'proc-ownership'], {env: environment(), timeout: 5000});
  assert.equal(r.status, 0, r.stderr.toString());
  assert.doesNotMatch(r.stderr.toString(), /Traceback/);
});
for (const mode of ['eperm-signal']) {
  test(`F5 supervisor ignores EPERM while signalling a verified PID`, () => {
    const env = {...environment(), MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0'};
    const r = spawnSync('python3', ['scripts/tdd/fixtures/heavy-lock-faults.py', 'scripts/tdd/heavy-lock.py', mode], {
      env, timeout: 5000,
    });
    assert.doesNotMatch(r.stderr.toString(), /Traceback/);
    assert.equal(r.status,0,r.stderr.toString());
  });
}

// #672 WI-2: the delegator learns about an over-budget holder from its own status loop.
const listenNotify = path.join(root, '.agents/skills/mado-delegator/scripts/listen-notify.py');
function lockAlerts(home) {
  const dir = path.join(home, '.mado/herdr/delegator/lock-alerts');
  return existsSync(dir) ? readdirSync(dir).filter(name => name.endsWith('.json')).map(name => path.join(dir, name)) : [];
}

redTest('lockAgeAlertFiresWhenHolderExceedsBudget', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS: '0.5', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0.2'};
  const command = ['bash', '-c', 'sleep 30 & wait', 'lock-age-fixture'];
  const result = spawnSync(lock, command, {env, encoding: 'utf8', timeout: 20000});
  assert.equal(result.status, 124, result.stderr);
  const alerts = lockAlerts(env.HOME);
  assert.equal(alerts.length, 1, result.stderr);
  assert.equal(statSync(alerts[0]).mode & 0o777, 0o600);
  const alert = JSON.parse(readFileSync(alerts[0], 'utf8'));
  assert.equal(alert.kind, 'heavy-lock-budget-exceeded');
  assert.match(alert.id, /^[0-9a-f]{32}$/);
  assert.deepEqual(alert.command, command);
  assert.equal(alert.cwd, root);
  assert.equal(alert.budgetSeconds, 0.5);
  for (const field of ['startedAt', 'deadlineAt', 'exceededAt']) assert.match(alert[field], /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d/);
  assert.ok(Number.isInteger(alert.supervisor) && alert.supervisor > 0);
  assert.ok(Number.isInteger(alert.pid) && alert.pid > 0);
  assert.equal(alert.pgid, alert.pid, 'top-level job leads its own process group');
  assert.ok(alert.survivorsAtDeadline.length >= 2, 'leader and its sleeping child were still running');
  for (const row of alert.survivorsAtDeadline) {
    assert.equal(row.pgid, alert.pgid);
    assert.match(row.state, /^[A-Z]/);
    assert.ok(Number.isInteger(row.rssKiB) && row.rssKiB >= 0, JSON.stringify(row));
  }
  assert.equal(alert.phase, 'cleanup');
  assert.equal(alert.cleanup, 'complete');
  assert.deepEqual(alert.survivorsAfterCleanup, []);
  assert.deepEqual(alert.retainedLocks, [
    {kind: 'picsee-flock', path: env.MADO_HEAVY_LOCK, retained: false},
  ], 'the flock is the only heavy lock (#1260)');
  assert.equal(existsSync(env.MADO_MDPRO_LOCK), false, 'no mdpro directory was taken');
  const log = readFileSync(path.join(env.HOME, '.mado/herdr/delegator/attention.log'), 'utf8');
  assert.equal(log.split('\n').filter(Boolean).length, 1);
  assert.match(log, new RegExp(`heavy-lock holder exceeded its 0\\.5s budget; pid ${alert.pid} pgid ${alert.pgid}; alert ${alerts[0].replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  const status = spawnSync('python3', [listenNotify, 'status', '--state-root',
    path.join(env.HOME, '.mado/herdr/delegator/listeners')], {encoding: 'utf8', timeout: 10000});
  assert.equal(status.status, 3, status.stderr);
  assert.match(status.stdout, new RegExp(`^attention lock-alert ${alert.id} phase=cleanup cleanup=complete budget=0\\.5s pid=${alert.pid}`, 'm'));
});

// #705 T3: the supervisor's process queries must not depend on the job's PATH.
// A ps wrapper first on PATH (slow, failing or hostile) would otherwise decide
// whether owned members exist. Both queries run here: the membership snapshot
// and the survivor details of the deadline alert.
redTest('processQueryIgnoresPathPs', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS: '0.5', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0.2'};
  const bin = path.join(env.HOME, 'fake-bin'), sentinel = path.join(env.HOME, 'fake-ps-ran');
  mkdirSync(bin);
  writeFileSync(path.join(bin, 'ps'), `#!/bin/sh\necho "$@" >> '${sentinel}'\nexit 1\n`, {mode: 0o755});
  env.PATH = `${bin}:${process.env.PATH}`;
  // With PATH ps every query fails and the stop cannot finish; the cap ends that run.
  const result = spawnSync(lock, ['bash', '-c', 'sleep 30 & wait', 'path-ps-fixture'], {env, encoding: 'utf8', timeout: 10000, killSignal: 'SIGKILL'});
  assert.equal(existsSync(sentinel), false, `PATH ps ran: ${existsSync(sentinel) ? readFileSync(sentinel, 'utf8') : ''}`);
  assert.ifError(result.error);
  assert.equal(result.status, 124, result.stderr);
  assert.doesNotMatch(result.stderr, /unknown cleanup|incomplete cleanup/);
  const alerts = lockAlerts(env.HOME);
  assert.equal(alerts.length, 1, result.stderr);
  const alert = JSON.parse(readFileSync(alerts[0], 'utf8'));
  assert.ok(Array.isArray(alert.survivorsAtDeadline) && alert.survivorsAtDeadline.length >= 2, JSON.stringify(alert.survivorsAtDeadline));
});

redTest('lockAgeAlertKeepsRetainedLockPathsWhenCleanupIsUnknown', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS: '0.3', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0',
    MADO_HEAVY_FAULT_QUERY: '1'};
  const result = spawnSync(lock, ['sleep', '2'], {env, encoding: 'utf8', timeout: 20000});
  assert.equal(result.status, 70, result.stderr);
  const [file] = lockAlerts(env.HOME);
  assert.ok(file, result.stderr);
  const alert = JSON.parse(readFileSync(file, 'utf8'));
  assert.equal(alert.cleanup, 'incomplete');
  assert.equal(alert.survivorsAtDeadline, null, 'an unavailable process query is unknown, never empty');
  assert.equal(alert.survivorsAfterCleanup, null);
  assert.deepEqual(alert.retainedLocks.map(lock => [lock.kind, lock.retained]), [['picsee-flock', true]],
    'only the flock is listed, retained (#1260)');
  assert.equal(existsSync(env.MADO_MDPRO_LOCK), false, 'no mdpro directory was taken or kept');
});

redTest('lockAgeAlertStaysSilentWithinBudget', () => {
  const env = {...environment(), MADO_HEAVY_LOCK_EXEC_SECS: '5'};
  const result = spawnSync(lock, ['true'], {env, encoding: 'utf8', timeout: 10000});
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(lockAlerts(env.HOME), []);
  assert.equal(existsSync(path.join(env.HOME, '.mado/herdr/delegator/attention.log')), false);
});

redTest('lockAgeAlertIgnoresPrivateLocksUnlessAnAlertDirIsGiven', () => {
  // Test fixtures run heavy-lock on a private lock file; their deliberate timeouts must not
  // reach the delegator's real attention channel. The machine lock, or an explicit
  // MADO_HEAVY_ALERT_DIR, is what alerts.
  const base = environment();
  const env = {...base, MADO_HEAVY_LOCK: path.join(base.HOME, 'private', 'heavy.lock'),
    MADO_HEAVY_LOCK_EXEC_SECS: '0.3', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0'};
  const result = spawnSync(lock, ['sleep', '5'], {env, encoding: 'utf8', timeout: 20000});
  assert.equal(result.status, 124, result.stderr);
  assert.deepEqual(lockAlerts(env.HOME), []);
  assert.equal(existsSync(path.join(env.HOME, '.mado/herdr/delegator/attention.log')), false);
  const chosen = path.join(base.HOME, 'chosen-alerts');
  const explicit = spawnSync(lock, ['sleep', '5'], {env: {...env, MADO_HEAVY_ALERT_DIR: chosen}, encoding: 'utf8', timeout: 20000});
  assert.equal(explicit.status, 124, explicit.stderr);
  assert.equal(readdirSync(path.join(chosen, 'lock-alerts')).filter(name => name.endsWith('.json')).length, 1);
});

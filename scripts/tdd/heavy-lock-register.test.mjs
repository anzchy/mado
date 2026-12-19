// #1152: the persistent registration helper (heavy-lock.py --control-client) and supervisor control servicing.
import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdtempSync,readFileSync,existsSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
const parentFixture=fileURLToPath(new URL('./fixtures/control-parent.py',import.meta.url));

function cleanEnv(dir){
  const env={...process.env,MADO_HEAVY_LOCK:path.join(dir,'heavy.lock'),MADO_MDPRO_LOCK:'off'};
  for(const name of ['MADO_HEAVY_CONTROL_FD','MADO_HEAVY_FLOCK_FD','MADO_HEAVY_LOCK_HELD','MADO_HEAVY_CI_TOP_LEVEL',
    'MDPRO_HEAVY_LOCK_HELD','NODE_TEST_CONTEXT','MADO_HEAVY_STATUS_PATH'])delete env[name];
  return env;
}
/** Start the helper under the fake parent; lines() yields parsed stdout lines in order. */
function startHelper(t,plan,{args=['--control-client'],command=[lock]}={}){
  const dir=mkdtempSync(path.join(tmpdir(),'hl-register-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const log=path.join(dir,'parent.log');
  const child=spawn('python3',[parentFixture,plan,log,...command,...args],{env:cleanEnv(dir),stdio:['pipe','pipe','pipe']});
  t.after(()=>{try{child.kill('SIGKILL');}catch{}});
  let buffer='',stderr='';const queue=[],waiters=[];
  child.stdout.on('data',chunk=>{buffer+=chunk;let at;
    while((at=buffer.indexOf('\n'))>=0){const line=buffer.slice(0,at);buffer=buffer.slice(at+1);
      let value;try{value=JSON.parse(line);}catch{value={unparsed:line};}
      const waiter=waiters.shift();if(waiter)waiter(value);else queue.push(value);}});
  child.stderr.on('data',chunk=>{stderr+=chunk;});
  const exited=new Promise(resolve=>child.on('close',(code,signal)=>resolve({code,signal})));
  const next=(ms=6000)=>queue.length?Promise.resolve(queue.shift()):new Promise(resolve=>{
    const timer=setTimeout(()=>{const i=waiters.indexOf(done);if(i>=0)waiters.splice(i,1);resolve({missing:true});},ms);
    const done=value=>{clearTimeout(timer);resolve(value);};waiters.push(done);});
  const send=value=>child.stdin.write((typeof value==='string'?value:JSON.stringify(value))+'\n');
  const requests=()=>existsSync(log)?readFileSync(log,'utf8').trim().split('\n').filter(Boolean).map(line=>JSON.parse(line)):[];
  return {child,next,send,requests,exited,stderr:()=>stderr};
}

test('controlClientServesRequestsOverOneProcessWithUnchangedWire',async t=>{
  const helper=startHelper(t,'ok');
  const ready=await helper.next();
  assert.equal(ready.ready,true,`ready line expected first: ${JSON.stringify(ready)} ${helper.stderr()}`);
  assert.ok(Number.isInteger(ready.pid)&&ready.pid>0,'ready names the helper PID');
  const replies=[];
  for(const request of [{id:1,kind:'host',pid:4242},{id:2,kind:'host',pid:4343},{id:3,kind:'host-unknown'}]){
    helper.send(request);replies.push(await helper.next());
  }
  assert.deepEqual(replies.map(reply=>[reply.id,reply.ok,reply.reply]),[[1,true,'OK'],[2,true,'OK'],[3,true,'OK']],
    JSON.stringify(replies)+helper.stderr());
  for(const reply of replies){
    assert.equal(reply.pid,ready.pid,'every request is served by the one helper process');
    assert.ok(reply.receivedAt<=reply.sentAt&&reply.sentAt<=reply.ackAt,`ordered step times ${JSON.stringify(reply)}`);
  }
  assert.deepEqual(helper.requests().map(request=>[JSON.parse(request.data),request.fds]),
    [[{kind:'host',pid:4242},1],[{kind:'host',pid:4343},1],[{kind:'host-unknown'},1]],
    'the parent receives exactly today\'s wire messages, each with one private reply FD');
  helper.child.stdin.end();
  assert.deepEqual(await helper.exited,{code:0,signal:null},'stdin EOF ends the helper cleanly');
});

test('controlClientReportsRefusedAndDroppedRepliesAsNotOk',async t=>{
  const helper=startHelper(t,'no,drop,ok');
  assert.equal((await helper.next()).ready,true,helper.stderr());
  helper.send({id:7,kind:'host',pid:4242});const refused=await helper.next();
  helper.send({id:8,kind:'host',pid:4242});const dropped=await helper.next();
  helper.send({id:9,kind:'host',pid:4242});const accepted=await helper.next();
  assert.deepEqual([refused.id,refused.ok,refused.reply],[7,false,'NO'],JSON.stringify(refused));
  assert.deepEqual([dropped.id,dropped.ok],[8,false],JSON.stringify(dropped));
  assert.equal(typeof dropped.error,'string','a missing reply carries an error text');
  assert.deepEqual([accepted.id,accepted.ok],[9,true],'the helper keeps serving after a refusal');
  assert.equal(helper.requests().length,3,'one datagram per request: the helper never retries');
});

test('controlClientUnansweredRequestIsNotOkAndHelperStaysUsable',async t=>{
  const helper=startHelper(t,'hold,ok');
  assert.equal((await helper.next()).ready,true,helper.stderr());
  helper.send({id:1,kind:'host',pid:4242});
  const held=await helper.next(8000);
  assert.deepEqual([held.id,held.ok],[1,false],JSON.stringify(held));
  helper.send({id:2,kind:'host',pid:4242});
  const after=await helper.next();
  assert.deepEqual([after.id,after.ok],[2,true],JSON.stringify(after));
  assert.equal(helper.requests().length,2,'one datagram per request: the helper never retries');
});

test('controlClientRefusesAnythingButHostRequestsWithoutSending',async t=>{
  const helper=startHelper(t,'ok');
  assert.equal((await helper.next()).ready,true,helper.stderr());
  const bad=[{id:1,kind:'group',pid:4242},{id:2,kind:'host',pid:0},{id:3,kind:'host',pid:'12'},
    {kind:'host',pid:4242},{id:5,kind:'host',pid:-3},{id:6,kind:'complete'},'not json'];
  const replies=[];
  for(const request of bad){helper.send(request);replies.push(await helper.next());}
  assert.deepEqual(replies.map(reply=>reply.ok),bad.map(()=>false),JSON.stringify(replies));
  assert.deepEqual(replies.map(reply=>reply.id??null),[1,2,3,null,5,6,null]);
  helper.send({id:9,kind:'host',pid:4242});
  assert.equal((await helper.next()).ok,true);
  assert.deepEqual(helper.requests().map(request=>JSON.parse(request.data)),[{kind:'host',pid:4242}],
    'only the valid host request reached the parent');
});

test('controlClientWithoutControlSocketExitsBeforeReady',async t=>{
  const dir=mkdtempSync(path.join(tmpdir(),'hl-register-nofd-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  for(const control of [undefined,'0','9999']){
    const env=cleanEnv(dir);if(control!==undefined)env.MADO_HEAVY_CONTROL_FD=control;
    const child=spawn(lock,['--control-client'],{env,stdio:['pipe','pipe','pipe']});
    let out='';child.stdout.on('data',chunk=>{out+=chunk;});
    const result=await new Promise(resolve=>child.on('close',(code,signal)=>resolve({code,signal})));
    assert.deepEqual(result,{code:70,signal:null},`control=${control}`);
    assert.equal(out,'',`no ready line without a control socket (control=${control})`);
  }
  assert.equal(existsSync(path.join(dir,'heavy.lock')),false,'the helper never enters the lock queue');
});

// WI-2: a supervisor answers control requests while a process scan runs, without a stale snapshot.
const harness=fileURLToPath(new URL('./fixtures/scan-service.py',import.meta.url));
const heavyLockPy=fileURLToPath(new URL('./heavy-lock.py',import.meta.url));
function scanCase(name){
  return new Promise(resolve=>{
    const env={...process.env};delete env.MADO_HEAVY_FAULT_EXIT_QUERY_PLAN;delete env.MADO_HEAVY_FAULT_QUERY;
    const child=spawn('python3',[harness,heavyLockPy,name],{env,stdio:['ignore','pipe','pipe']});
    let out='',err='';child.stdout.on('data',c=>{out+=c;});child.stderr.on('data',c=>{err+=c;});
    child.on('close',code=>{let value;try{value=JSON.parse(out);}catch{value={unparsed:out};}resolve({code,value,err});});
  });
}
const order=events=>events.map(event=>event[0]==='ack'?`ack:${event[1]}`:event[0]);

test('supervisorScanAnswersControlBeforeTheScanEnds',async()=>{
  const {code,value,err}=await scanCase('scan-with-service');
  assert.equal(code,0,err);
  assert.deepEqual(order(value.events),['ack:OK','scan-done'],`a host request sent during a slow scan is ACKed before it ends ${err}`);
  assert.equal(value.hostRegistered,true);
});

test('supervisorScanWithoutServiceKeepsTodaysOrder',async()=>{
  const {code,value,err}=await scanCase('scan-without-service');
  assert.equal(code,0,err);
  assert.deepEqual(order(value.events),['scan-done','ack:OK'],err);
  assert.equal(value.hostRegistered,true);
});

test('supervisorRequeriesWhenMembershipGrowsDuringAScan',async()=>{
  const {code,value,err}=await scanCase('requery-after-growth');
  assert.equal(code,0,err);
  assert.equal(value.calls,2,'a snapshot that predates a new member is replaced by a new query');
  assert.equal(value.serviceForwarded,true,'owned_state passes its service to the query');
  assert.equal(value.hostKept,true,'a host registered during the scan is not pruned by the stale snapshot');
  assert.equal(value.rows.length,1,JSON.stringify(value.rows));
});

test('supervisorEndlessMembershipGrowthIsUnknownNotEmpty',async()=>{
  const {code,value,err}=await scanCase('endless-growth');
  assert.equal(code,0,err);
  assert.equal(value.rows,null,'never a stale [] while membership keeps changing');
  assert.ok(value.calls>=2&&value.calls<=5,`bounded re-queries, got ${value.calls}`);
});

test('supervisorScanTimeoutHoldsUnderSteadyControlTraffic',async()=>{
  const {code,value,err}=await scanCase('scan-timeout-under-traffic');
  assert.equal(code,0,err);
  assert.equal(value.rows,null,'a scan that outlives its timeout is unknown, never an empty snapshot');
  assert.equal(value.scanReturncode,-9,'the scan child is killed at the unchanged 1 s timeout');
  assert.ok(value.ackedDuringScan>=1,`requests are still served during the scan: ${JSON.stringify(value.events)}`);
});

test('supervisorExitQueryForwardsTheService',async()=>{
  const {code,value,err}=await scanCase('exit-query-service');
  assert.equal(code,0,err);
  assert.equal(value.rows,null,'the timeout substitute still fails the query');
  assert.deepEqual(order(value.events),['ack:OK','scan-done'],err);
});

test('supervisorRequeriesWhenAHostJoinsDuringTheAlternateScan',async()=>{
  const {code,value,err}=await scanCase('growth-during-alternate-scan');
  assert.equal(code,0,err);
  assert.equal(value.hostKept,true,'a host registered during the alternate scan is kept');
  assert.equal(value.calls,2,'the snapshot is re-taken after the membership change');
});

// WI-5: supervisors write one timing line per host registration, and none for group admissions.
test('supervisorLogsTimingForHostRequestsOnly',async t=>{
  const dir=mkdtempSync(path.join(tmpdir(),'hl-register-diag-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const job=path.join(dir,'job.mjs');
  const {writeFileSync}=await import('node:fs');
  writeFileSync(job,`import {spawn,spawnSync} from 'node:child_process';
const control=Number(process.env.MADO_HEAVY_CONTROL_FD);
const stdio=['pipe','pipe','inherit'];while(stdio.length<=control)stdio.push('ignore');stdio[control]=control;
const host=spawn('/bin/sleep',['30'],{detached:true,stdio:'ignore'});host.unref();
const nested=spawnSync(${JSON.stringify(lock)},['/usr/bin/true'],{env:process.env,stdio:stdio.map((v,i)=>i<3?'inherit':v)});
if(nested.status!==0){process.kill(host.pid,'SIGKILL');process.exit(71);}
const helper=spawn(${JSON.stringify(lock)},['--control-client'],{env:process.env,stdio});
let buffer='';const lines=[];
helper.stdout.on('data',chunk=>{buffer+=chunk;let at;while((at=buffer.indexOf('\\n'))>=0){lines.push(JSON.parse(buffer.slice(0,at)));buffer=buffer.slice(at+1);
  if(lines.length===1)helper.stdin.write(JSON.stringify({id:1,kind:'host',pid:host.pid})+'\\n');
  if(lines.length===2)helper.stdin.write(JSON.stringify({id:2,kind:'host-unknown'})+'\\n');
  if(lines.length===3){helper.stdin.end();process.kill(host.pid,'SIGKILL');
    process.stdout.write(JSON.stringify({host:host.pid,replies:lines.slice(1).map(line=>line.ok)})+'\\n');}}});
`);
  const env={...cleanEnv(dir),MADO_HEAVY_LOCK_HELD:'1',MADO_HEAVY_CI_TOP_LEVEL:'1',MADO_HEAVY_CI_TEST:'1',
    MADO_HEAVY_LOCK_EXEC_SECS:'20',MADO_HEAVY_STATUS_PATH:path.join(dir,'status.json')};
  const child=spawn(lock,[process.execPath,job],{env,stdio:['ignore','pipe','pipe']});
  let out='',err='';child.stdout.on('data',c=>{out+=c;});child.stderr.on('data',c=>{err+=c;});
  const code=await new Promise(resolve=>child.on('close',resolve));
  const result=JSON.parse(out.trim().split('\n').pop()||'{}');
  assert.deepEqual(result.replies,[true,true],out+err);
  const lines=err.split('\n').filter(line=>line.startsWith('[heavy-lock] control '));
  const fields='answer=OK receivedAt=\\d+(?:\\.\\d+)? forwardMs=\\d+(?:\\.\\d+)? replyMs=\\d+(?:\\.\\d+)?';
  assert.equal(lines.filter(line=>new RegExp(`^\\[heavy-lock\\] control host pid=${result.host} ${fields}$`).test(line)).length,1,err);
  assert.equal(lines.filter(line=>new RegExp(`^\\[heavy-lock\\] control host-unknown pid=0 ${fields}$`).test(line)).length,1,err);
  assert.equal(lines.filter(line=>/control group/.test(line)).length,0,'group admissions stay silent (RClick and mdpro see no change)');
  assert.equal(lines.length,2,err);
  assert.ok([0,70].includes(code),err);
});

// #1152 review L2: an error while serving a request during a scan never leaves the scan child running.
test('supervisorScanStopsItsChildWhenServiceFails',async()=>{
  const {code,value,err}=await scanCase('service-raises');
  assert.equal(code,0,err);
  assert.equal(value.rows,null,'a failed scan is unknown, never an empty snapshot');
  assert.equal(value.childRunning,false,`the scan child is stopped: ${JSON.stringify(value)}`);
  assert.equal(value.childReaped,true,'and reaped');
});

// #1152 review L1: a scan that finished is used even when serving one request ran past the 1 s deadline.
test('supervisorScanKeepsAFinishedScanAfterASlowService',async()=>{
  const {code,value,err}=await scanCase('slow-service-finished-scan');
  assert.equal(code,0,err);
  assert.ok(Array.isArray(value.rows)&&value.rows.length>0,`the finished ps output is kept: ${JSON.stringify(value)}`);
  assert.equal(value.childRunning,false);
});

// #1152 review: the supervisor loop passes its control servicing into the post-exit scan. The first
// exit query hangs for the whole 1 s scan (the existing exit-query plan seam); a grandchild sends
// `host-unknown` once that scan has started. Serviced, the ACK comes long before the scan ends;
// without servicing it waits for the scan's 1 s deadline. Monotonic times from both processes.
test('supervisorAnswersControlDuringThePostExitScan',async t=>{
  const dir=mkdtempSync(path.join(tmpdir(),'hl-register-loop-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const {writeFileSync,readFileSync,existsSync}=await import('node:fs');
  const plan=path.join(dir,'plan');writeFileSync(plan,'timeout real');
  const record=path.join(dir,'ack.json');
  const grandchild=path.join(dir,'grandchild.py');
  writeFileSync(grandchild,`import importlib.util, json, os, sys, time
spec = importlib.util.spec_from_file_location('hl', sys.argv[1]); hl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hl)
until = time.monotonic() + 10
while time.monotonic() < until:
    try:
        if 'timeout' in open(sys.argv[2]).read().split():
            break
    except OSError:
        pass
    time.sleep(0.01)
sent = time.monotonic()
reply = hl.send_control(int(os.environ['MADO_HEAVY_CONTROL_FD']), {'kind': 'host-unknown'})
with open(sys.argv[3], 'w') as out:
    json.dump({'sent': sent, 'ack': time.monotonic(), 'reply': (reply or b'').decode(errors='replace')}, out)
`);
  const leader=path.join(dir,'leader.py');
  writeFileSync(leader,`import os, subprocess, sys
fd = int(os.environ['MADO_HEAVY_CONTROL_FD'])
subprocess.Popen([sys.executable, sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]], pass_fds=(fd,))
`);
  const env={...cleanEnv(dir),MADO_HEAVY_LOCK_HELD:'1',MADO_HEAVY_CI_TOP_LEVEL:'1',MADO_HEAVY_CI_TEST:'1',
    MADO_HEAVY_LOCK_EXEC_SECS:'30',MADO_HEAVY_FAULT_EXIT_QUERY_PLAN:plan};
  const child=spawn(lock,['python3',leader,grandchild,heavyLockPy,`${plan}.log`,record],{env,stdio:['ignore','pipe','pipe']});
  let err='';child.stderr.on('data',c=>{err+=c;});child.stdout.resume();
  await new Promise(resolve=>child.on('close',resolve));
  assert.ok(existsSync(record),err);
  const ack=JSON.parse(readFileSync(record,'utf8'));
  assert.equal(ack.reply,'OK',err);
  const log=readFileSync(`${plan}.log`,'utf8').trim().split('\n').map(line=>line.split(' '));
  const scanStart=Number(log.find(([token])=>token==='timeout')?.[1]);
  assert.ok(Number.isFinite(scanStart),readFileSync(`${plan}.log`,'utf8'));
  assert.ok(ack.sent>=scanStart,'the request is sent after the hanging scan has started');
  assert.ok(ack.ack-scanStart<0.9,`answered during the 1 s scan, not after it: ${JSON.stringify({scanStart,...ack})}`);
});

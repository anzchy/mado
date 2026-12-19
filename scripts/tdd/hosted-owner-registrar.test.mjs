// #1152 WI-4: hosted-xcode-owner registers hosts through one persistent helper, with every guarantee kept.
import test from 'node:test';
import assert from 'node:assert/strict';
import {spawn,spawnSync} from 'node:child_process';
import {existsSync,mkdtempSync,readFileSync,readdirSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {randomUUID} from 'node:crypto';
import {fileURLToPath} from 'node:url';

const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
const owner=fileURLToPath(new URL('./hosted-xcode-owner.mjs',import.meta.url));
const parentFixture=fileURLToPath(new URL('./fixtures/control-parent.py',import.meta.url));
const registrarURL=new URL('./hosted-registrar.mjs',import.meta.url).href;
const ownershipURL=new URL('../ci/app-host-ownership.mjs',import.meta.url).href;
const {queryHostProcesses}=await import(ownershipURL);
const supported=['darwin','linux'].includes(process.platform);
const alive=pid=>{const probe=spawnSync('/bin/ps',['-p',String(pid),'-o','stat='],{encoding:'utf8'});
  return probe.status===0&&probe.stdout.trim()!==''&&!probe.stdout.trim().startsWith('Z');};
const ownerEvents=(stderr,kind)=>stderr.split('\n').filter(line=>line.startsWith(`hosted-owner: ${kind} `))
  .map(line=>JSON.parse(line.slice(`hosted-owner: ${kind} `.length)));
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));

/** A private directory with a python3 shim that logs every heavy-lock.py invocation's arguments. */
function workspace(t,{helper='real'}={}){
  const dir=mkdtempSync(path.join(tmpdir(),'owner-registrar-'));
  const pids=path.join(dir,'host-pids');
  t.after(()=>{
    if(existsSync(pids))for(const pid of readFileSync(pids,'utf8').split('\n').filter(Boolean).map(Number)){try{process.kill(pid,'SIGKILL');}catch{}}
    rmSync(dir,{recursive:true,force:true});
  });
  const bin=path.join(dir,'bin');spawnSync('mkdir',[bin]);
  const log=path.join(dir,'python.log');
  writeFileSync(path.join(bin,'python3'),'#!/bin/sh\n'+
    `case "$1" in *heavy-lock.py) shift; echo "$*" >> ${JSON.stringify(log)};`+
    (helper==='exit70'?` if [ "$1" = --control-client ]; then exit 70; fi;`:'')+
    ` exec /usr/bin/python3 ${JSON.stringify(fileURLToPath(new URL('./heavy-lock.py',import.meta.url)))} "$@";; esac\n`+
    'exec /usr/bin/python3 "$@"\n',{mode:0o755});
  const invocations=()=>existsSync(log)?readFileSync(log,'utf8').split('\n').filter(Boolean):[];
  return {dir,bin,pids,invocations,go:path.join(dir,'go'),marker:path.join(dir,'runner-ran'),
    foreignFlag:path.join(dir,'foreign-on'),foreignCount:path.join(dir,'foreign-injected')};
}
/** The xcodebuild stand-in: optionally waits for a go file, then starts detached token-marked hosts in turn. */
function runner(w,{hosts=[700],waitForGo=false}={}){
  const file=path.join(w.dir,'runner.mjs');
  writeFileSync(file,`import {spawn} from 'node:child_process';import {appendFileSync,existsSync,writeFileSync} from 'node:fs';
writeFileSync(${JSON.stringify(w.marker)},'ran');
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
if(${waitForGo}){const until=Date.now()+15000;while(!existsSync(${JSON.stringify(w.go)})&&Date.now()<until)await sleep(20);}
for(const life of ${JSON.stringify(hosts)}){
  const host=spawn(process.execPath,['-e','setTimeout(()=>{},'+life+')'],{detached:true,stdio:'ignore',
    env:{...process.env,MADO_TEST_RUN_TOKEN:process.env.MADO_TEST_RUN_TOKEN}});
  appendFileSync(${JSON.stringify(w.pids)},host.pid+'\\n');
  await new Promise(resolve=>host.on('exit',resolve));
}
await sleep(150);\n`);
  return file;
}
function baseEnv(w){
  const env={...process.env,PATH:w.bin+path.delimiter+process.env.PATH,
    MADO_TEST_RUN_TOKEN:randomUUID(),MADO_HOST_EXECUTABLE:process.execPath,MADO_MDPRO_LOCK:'off',
    MADO_HEAVY_LOCK:path.join(w.dir,'heavy.lock')};
  for(const name of ['MADO_HEAVY_CONTROL_FD','MADO_HEAVY_FLOCK_FD','NODE_TEST_CONTEXT','MDPRO_HEAVY_LOCK_HELD',
    'MADO_HEAVY_LOCK_HELD','MADO_HEAVY_CI_TOP_LEVEL','MADO_HEAVY_STATUS_PATH','MADO_HOST_QUERY_DIAGNOSTICS'])delete env[name];
  return env;
}
/** Run the owner under a real CI top-level supervisor (or the fake control parent); onLine sees each stderr line. */
function runOwner(w,runnerFile,{loader,parentPlan,onLine=()=>{},timeout=40000}={}){
  loader??=loaderFile(w,{});
  const env=baseEnv(w);
  const ownerArgs=[...(loader?['--loader',loader]:[]),owner,process.execPath,runnerFile];
  let command,args;
  if(parentPlan){command='/usr/bin/python3';args=[parentFixture,parentPlan,path.join(w.dir,'parent.log'),process.execPath,...ownerArgs];}
  else{
    Object.assign(env,{MADO_HEAVY_LOCK_HELD:'1',MADO_HEAVY_CI_TOP_LEVEL:'1',MADO_HEAVY_CI_TEST:'1',
      MADO_HEAVY_LOCK_EXEC_SECS:'30',MADO_HEAVY_LOCK_DRAIN_SECS:'5',MADO_HEAVY_STATUS_PATH:path.join(w.dir,'status.json')});
    command=lock;args=[process.execPath,...ownerArgs];
  }
  const child=spawn(command,args,{env,stdio:['ignore','pipe','pipe']});
  let stderr='',stdout='',partial='';
  child.stdout.on('data',chunk=>{stdout+=chunk;});
  child.stderr.on('data',chunk=>{stderr+=chunk;partial+=chunk;let at;
    while((at=partial.indexOf('\n'))>=0){const line=partial.slice(0,at);partial=partial.slice(at+1);onLine(line);}});
  const timer=setTimeout(()=>{try{child.kill('SIGKILL');}catch{}},timeout);
  return new Promise(resolve=>child.on('close',(status,signal)=>{clearTimeout(timer);
    const parentLog=path.join(w.dir,'parent.log');
    resolve({status,signal,stderr,stdout,env,parentRequests:existsSync(parentLog)?readFileSync(parentLog,'utf8').split('\n')
      .filter(Boolean).map(line=>JSON.parse(line).data):[]});}));
}
const hostPids=w=>existsSync(w.pids)?readFileSync(w.pids,'utf8').split('\n').filter(Boolean).map(Number):[];
const count=(lines,flag)=>lines.filter(line=>line.split(' ')[0]===flag).length;
/** #1152 fix1: the test runs in a shared OS, so the real inspector can list unknown entries for processes of this
 *  user that have nothing to do with the run (GitHub's ubuntu runner: /proc/<pid>/exe of its own agents is
 *  unreadable). Every owner test sees snapshots through this scope: it removes only entries that were already listed,
 *  with the same PID and reason, in a snapshot taken before the run started. An entry that appears during the run, a
 *  known PID with a new reason and every PID-less entry still count; an incomplete snapshot is never changed. */
function scopeToRun(baseline,snapshot){
  if(snapshot?.complete!==true||!Array.isArray(snapshot.unknown)||baseline.length===0)return snapshot;
  const before=new Set(baseline.map(entry=>entry.pid+'|'+entry.reason));
  return {...snapshot,unknown:snapshot.unknown.filter(entry=>!(Number.isInteger(entry?.pid)&&before.has(entry.pid+'|'+entry.reason)))};
}
/** The unknown entries with a PID in a real snapshot taken now (plus the simulated foreign ones while they are on).
 *  A baseline query that is not complete scopes nothing, so the owner sees every unknown entry. */
function unknownBeforeTheRun(w,foreign){
  const snapshot=queryHostProcesses({token:randomUUID(),executable:process.execPath});
  if(snapshot.complete!==true||!Array.isArray(snapshot.unknown))return [];
  const simulated=foreign.length&&existsSync(w.foreignFlag)?foreign:[];
  return [...snapshot.unknown,...simulated].filter(entry=>Number.isInteger(entry?.pid));
}
/** Write a loader that replaces the registrar and/or the ownership query with a wrapper around the real module.
 *  `foreign` adds unknown entries to every complete snapshot while the file `w.foreignFlag` exists: what GitHub's
 *  Linux runner reports for processes of its own user whose /proc/<pid>/exe it cannot read (#1152 fix1). */
function loaderFile(w,{registrar,query,foreign}){
  const file=path.join(w.dir,'loader.mjs');
  foreign??=[];
  const baseline=unknownBeforeTheRun(w,foreign);
  const wrapQuery=Boolean(query)||Boolean(foreign);
  writeFileSync(file,`export async function load(url,context,nextLoad){
  if(url===${JSON.stringify(registrarURL)}&&${JSON.stringify(Boolean(registrar))})return {format:'module',shortCircuit:true,source:
    'import {startRegistrar as real,REGISTRATION_TIMEOUT_MILLISECONDS} from '+JSON.stringify(url+'?real')+';'+
    'export {REGISTRATION_TIMEOUT_MILLISECONDS};'+
    'export function startRegistrar(options){const registrar=real(options);const request=registrar.request;'+
    'registrar.request=async(kind,pid,opts)=>{'+${JSON.stringify(registrar?.before??'')}+
    'const result=await request(kind,pid,opts);'+${JSON.stringify(registrar?.after??'')}+'return result;};return registrar;}'};
  if(url===${JSON.stringify(ownershipURL)}&&${JSON.stringify(wrapQuery)})return {format:'module',shortCircuit:true,source:
    'export * from '+JSON.stringify(url+'?real')+';import {queryHostProcesses as real} from '+JSON.stringify(url+'?real')+';'+
    'import {appendFileSync as __madoAppend,existsSync as __madoExists} from "node:fs";'+
    'export function queryHostProcesses(options){let snapshot=real(options);'+
    ${JSON.stringify(foreign?`if(snapshot.complete&&__madoExists(${JSON.stringify(w.foreignFlag)})){`+
      `__madoAppend(${JSON.stringify(w.foreignCount)},".");snapshot={...snapshot,unknown:[...snapshot.unknown,...${JSON.stringify(foreign)}]};}`:'')}+
    ${JSON.stringify(`snapshot=(${scopeToRun.toString()})(${JSON.stringify(baseline)},snapshot);`)}+
    ${JSON.stringify(query??'')}+'return snapshot;}'};
  return nextLoad(url,context);
}\n`);
  return file;
}

test('ownerRegistersEveryHostThroughOneHelper',{skip:!supported},async t=>{
  const w=workspace(t);
  const run=await runOwner(w,runner(w,{hosts:[700,700]}));
  assert.equal(run.status,0,run.stderr);
  const pids=hostPids(w);
  assert.equal(pids.length,2);
  const registered=ownerEvents(run.stderr,'registration').filter(event=>event.result==='registered');
  assert.deepEqual(registered.map(event=>event.pid).sort(),[...pids].sort(),run.stderr);
  const lines=w.invocations();
  assert.equal(count(lines,'--control-client'),1,`one helper start for every registration: ${lines.join(' | ')}`);
  assert.equal(count(lines,'--register-host'),0,'no process start per registration');
  assert.equal(count(lines,'--mark-host-unknown'),0);
  for(const event of registered){
    assert.equal(event.timeoutMilliseconds,2000,JSON.stringify(event));
    assert.ok(Number.isFinite(event.dispatchAt)&&Number.isFinite(event.elapsedMilliseconds),JSON.stringify(event));
    for(const key of ['receivedAt','sentAt','ackAt'])assert.ok(Number.isFinite(event.helper?.[key]),`${key} ${JSON.stringify(event)}`);
  }
  const [decision]=ownerEvents(run.stderr,'decision');
  assert.equal(decision?.result,'complete');
  assert.deepEqual([...decision.registeredPids].sort(),[...pids].sort());
  assert.equal(JSON.parse(readFileSync(run.env.MADO_HEAVY_STATUS_PATH,'utf8')).cleanup,'complete');
});

test('ownerRefusesWhenTheAckIsLost',{skip:!supported},async t=>{
  const w=workspace(t);
  const run=await runOwner(w,runner(w,{hosts:[1500]}),{parentPlan:'hold,ok'});
  assert.equal(run.status,70,run.stderr);
  const [first]=ownerEvents(run.stderr,'registration');
  assert.deepEqual([first?.result,first?.reason,first?.timeoutMilliseconds],['failed','timeout',2000],run.stderr);
  assert.ok(ownerEvents(run.stderr,'decision')[0]?.refusedBy.includes('host-registration-failed'));
});

test('ownerRefusesAnAckAfterTheLimit',{skip:!supported},async t=>{
  const w=workspace(t);
  const run=await runOwner(w,runner(w,{hosts:[1500]}),{parentPlan:'late:2.5,ok'});
  assert.equal(run.status,70,run.stderr);
  const [first]=ownerEvents(run.stderr,'registration');
  assert.equal(first?.result,'failed',run.stderr);
  assert.ok(['timeout','refused'].includes(first.reason),JSON.stringify(first));
  assert.ok(ownerEvents(run.stderr,'decision')[0]?.refusedBy.includes('host-registration-failed'));
});

test('ownerRefusesWhenTheHostExitsBeforeTheAck',{skip:!supported},async t=>{
  const w=workspace(t);
  const run=await runOwner(w,runner(w,{hosts:[5000]}),{parentPlan:'kill-then-ok,ok'});
  assert.equal(run.status,70,run.stderr);
  const [decision]=ownerEvents(run.stderr,'decision');
  assert.ok(decision?.refusedBy.includes('host-identity-unconfirmed'),run.stderr);
  assert.deepEqual(decision.registeredPids,[],'an ACK for a host that is gone by the next snapshot never counts');
  assert.ok(run.parentRequests.some(data=>data==='{"kind": "host-unknown"}'||JSON.stringify(JSON.parse(data))==='{"kind":"host-unknown"}'),
    `the unknown mark goes through the live helper: ${run.parentRequests.join(' | ')}`);
  const lines=w.invocations();
  assert.equal(count(lines,'--mark-host-unknown'),0,lines.join(' | '));
  assert.equal(count(lines,'--control-client'),1);
});

for(const change of [
  {name:'Birth',fields:'{birth:"1:1"}',reasons:['host-identity-unconfirmed','host-identity-changed']},
  {name:'Executable',fields:'{executable:"/nonexistent/other-host"}',reasons:['host-identity-unconfirmed']},
  {name:'Marker',fields:'{marker:null}',reasons:['host-identity-unconfirmed']},
])test(`ownerRefusesWhenTheConfirmingSnapshotChanges${change.name}`,{skip:!supported},async t=>{
  const w=workspace(t);
  const loader=loaderFile(w,{
    registrar:{after:'if(kind==="host"&&result.ok&&globalThis.__madoAcked===undefined)globalThis.__madoAcked=pid;'},
    query:'if(globalThis.__madoAcked!==undefined&&!globalThis.__madoChanged&&snapshot.complete){'+
      'const row=snapshot.processes.find(p=>p.pid===globalThis.__madoAcked);'+
      `if(row){globalThis.__madoChanged=true;return {...snapshot,processes:snapshot.processes.map(p=>p===row?{...p,...${change.fields}}:p)};}}`});
  const run=await runOwner(w,runner(w,{hosts:[1500]}),{loader});
  assert.equal(run.status,70,run.stderr);
  const [decision]=ownerEvents(run.stderr,'decision');
  assert.ok(change.reasons.some(reason=>decision?.refusedBy.includes(reason)),JSON.stringify(decision)+run.stderr);
});

test('ownerCancellationDuringRegistrationStillCleansUp',{skip:!supported},async t=>{
  const w=workspace(t);
  const loader=loaderFile(w,{registrar:{before:'if(kind==="host"&&!globalThis.__madoCancelled){globalThis.__madoCancelled=true;process.kill(process.pid,"SIGTERM");}'}});
  let helperPid=null;
  const run=await runOwner(w,runner(w,{hosts:[1500]}),{loader,onLine:line=>{
    if(line.startsWith('hosted-owner: registrar-ready '))helperPid=JSON.parse(line.slice('hosted-owner: registrar-ready '.length)).pid;}});
  assert.equal(run.status,70,run.stderr);
  const [host]=hostPids(w);
  const registration=ownerEvents(run.stderr,'registration').find(event=>event.pid===host);
  assert.equal(registration?.result,'registered','the registration in flight at cancellation still completes');
  const [decision]=ownerEvents(run.stderr,'decision');
  assert.equal(decision?.result,'refused');
  assert.ok(decision.refusedBy.includes('owner-stopping'));
  const [mark]=ownerEvents(run.stderr,'unknown-cleanup-mark');
  assert.equal(mark?.status,0,'the supervisor learns the cleanup is unknown');
  assert.equal(alive(host),false,'the host is gone');
  assert.ok(Number.isInteger(helperPid),run.stderr);
  assert.equal(alive(helperPid),false,'the helper is gone');
  for(const name of readdirSync(w.dir).filter(name=>name.includes('.guardian-')&&name.endsWith('.owner'))){
    const pid=Number(/^pid=(\d+)$/m.exec(readFileSync(path.join(w.dir,name),'utf8'))?.[1]);
    for(let attempt=0;attempt<150&&alive(pid);attempt++)await sleep(20);
    assert.equal(alive(pid),false,`guardian ${pid} released`);
  }
});

test('ownerRefusesBeforeLaunchWhenTheHelperIsNotReady',{skip:!supported},async t=>{
  const w=workspace(t,{helper:'exit70'});
  const run=await runOwner(w,runner(w,{hosts:[700]}));
  assert.equal(run.status,70,run.stderr);
  assert.equal(existsSync(w.marker),false,'xcodebuild never starts without a ready helper');
  assert.match(run.stderr,/hosted-owner: registration helper not ready/);
});

for(const fault of [
  {name:'DiesAfterReady',signal:'SIGKILL',reasons:['helper-exited','helper-unavailable'],fallback:1},
  {name:'StallsAfterReady',signal:'SIGSTOP',reasons:['timeout'],fallback:1},
])test(`ownerFailsClosedWhenTheHelper${fault.name}`,{skip:!supported},async t=>{
  const w=workspace(t);
  let helperPid=null;
  t.after(()=>{if(helperPid){try{process.kill(helperPid,'SIGKILL');}catch{}}});
  const started=Date.now();
  const watchdog=setTimeout(()=>writeFileSync(w.go,'go'),8000);
  const run=await runOwner(w,runner(w,{hosts:[1000],waitForGo:true}),{onLine:line=>{
    if(!line.startsWith('hosted-owner: registrar-ready '))return;
    helperPid=JSON.parse(line.slice('hosted-owner: registrar-ready '.length)).pid;
    try{process.kill(helperPid,fault.signal);}catch{}
    clearTimeout(watchdog);writeFileSync(w.go,'go');
  }});
  clearTimeout(watchdog);
  assert.ok(Number.isInteger(helperPid),`registrar-ready names the helper PID ${run.stderr}`);
  assert.equal(run.status,70,run.stderr);
  const failures=ownerEvents(run.stderr,'registration').filter(event=>event.result==='failed');
  assert.ok(failures.length>=1,run.stderr);
  assert.ok(fault.reasons.includes(failures[0].reason),JSON.stringify(failures[0]));
  assert.equal(failures[0].timeoutMilliseconds,2000);
  assert.ok(ownerEvents(run.stderr,'decision')[0]?.refusedBy.includes('host-registration-failed'));
  const lines=w.invocations();
  assert.equal(count(lines,'--control-client'),1,'a dead or stalled helper is never replaced');
  assert.equal(count(lines,'--mark-host-unknown'),fault.fallback,'the unknown mark falls back to the one-shot command');
  assert.ok(Date.now()-started<35000,'the owner reaches its decision instead of waiting for the run deadline');
});

// OQ-3 (#1152): one ownership query timeout after the host was registered does not refuse the run by itself.
test('ownerQueryTimeoutAfterRegistrationDoesNotRefuse',{skip:!supported},async t=>{
  const w=workspace(t);
  const loader=loaderFile(w,{query:'globalThis.__madoSeen=(globalThis.__madoSeen??0)+'+
    '(snapshot.processes.some(p=>p.marker===options.token&&p.executable===options.executable)?1:0);'+
    'if(globalThis.__madoSeen===4&&!globalThis.__madoTimedOut){globalThis.__madoTimedOut=true;'+
    'return {complete:false,processes:[],unknown:[{reason:"OS ownership inspection failed"}],'+
    'transport:{stage:"process",status:null,signal:"SIGTERM",errorCode:"ETIMEDOUT",elapsedMilliseconds:5039,timeoutMilliseconds:5000}};}'});
  const run=await runOwner(w,runner(w,{hosts:[1500]}),{loader});
  const queries=ownerEvents(run.stderr,'query');
  assert.ok(queries.some(event=>event.snapshot.transport?.errorCode==='ETIMEDOUT'),'the timeout was injected while the host lived');
  assert.equal(run.status,0,run.stderr);
  assert.equal(ownerEvents(run.stderr,'decision')[0]?.result,'complete');
});

// #1152 fix1: GitHub's ubuntu runner owns processes whose /proc/<pid>/exe its user cannot read, so the real inspector
// lists them as unknown in every snapshot. They predate the run and are not part of it; a host must still be
// observed and registered beside them. This simulates that runner on any OS. If the run cannot register the host, a
// valve removes the foreign entries after 10 s so the failing run ends quickly instead of at the 30 s drain deadline.
test('ownerRegistersHostsBesideAnUnreadableProcessThatPredatesTheRun',{skip:!supported},async t=>{
  const w=workspace(t);
  writeFileSync(w.foreignFlag,'on');
  const loader=loaderFile(w,{foreign:[{pid:1,reason:"[Errno 13] Permission denied: '/proc/1/exe'"}]});
  let valveAt=null;
  const valve=setTimeout(()=>{valveAt=Date.now();rmSync(w.foreignFlag,{force:true});},10000);
  const run=await runOwner(w,runner(w,{hosts:[700]}),{loader});
  clearTimeout(valve);
  const [host]=hostPids(w);
  const registered=ownerEvents(run.stderr,'registration').find(event=>event.pid===host&&event.result==='registered');
  assert.ok(registered,`the host is registered while the foreign entry is listed: ${run.stderr}`);
  assert.ok(valveAt===null||registered.at<valveAt,'registered before the valve removed the foreign entry');
  assert.ok(existsSync(w.foreignCount)&&readFileSync(w.foreignCount,'utf8').length>0,'the foreign entry was injected');
  assert.equal(run.status,0,run.stderr);
  assert.equal(ownerEvents(run.stderr,'decision')[0]?.result,'complete');
});

test('ownerTestScopeHidesOnlyEntriesListedBeforeTheRun',()=>{
  const before=[{pid:1217,reason:"[Errno 13] Permission denied: '/proc/1217/exe'"}];
  const snapshot=unknown=>({complete:true,processes:[{pid:9}],unknown});
  const scoped=scopeToRun(before,snapshot([...before,{pid:1217,reason:'unreadable process marker'},
    {pid:31337,reason:"[Errno 13] Permission denied: '/proc/31337/exe'"},{reason:'OS ownership inspection failed'}]));
  assert.deepEqual(scoped.unknown,[{pid:1217,reason:'unreadable process marker'},
    {pid:31337,reason:"[Errno 13] Permission denied: '/proc/31337/exe'"},{reason:'OS ownership inspection failed'}]);
  assert.deepEqual(scoped.processes,[{pid:9}]);
  const incomplete={complete:false,processes:[],unknown:[...before]};
  assert.equal(scopeToRun(before,incomplete),incomplete,'an incomplete snapshot is never changed');
  const plain=snapshot([...before]);
  assert.equal(scopeToRun([],plain),plain,'no baseline, no change');
});

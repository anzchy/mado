import test from 'node:test';
import { spawn, spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { fixtureEnv } from './fixture-env.mjs';
import { publishedPID, publishedPIDList, publishedPIDLines, publishSource, publishListSource, safeKill, pidAlive } from './fixture-pid.mjs';
import { runEscalating, withinBound, attemptFacts } from './escalation.mjs';
import { selected, inventory, quarantine, result, harness } from './app-lane.helpers.mjs';

// #1172: moved unchanged from app-lane.test.mjs (the family and its shared fixtures: app-lane.helpers.mjs).

// Audit regression: safely cap the caller, then inspect live processes before
// fallback teardown. RED must not leak a TERM-ignoring process into later tests.
const pause = ms => new Promise(resolve=>setTimeout(resolve,ms));
const processExists = pidAlive;
// #705: the discovery budget is both the timeout under test and a wait for node,
// python3 and ps to start. Each case starts with its short budget and repeats at
// 4×/16×/64× only when the attempt proved nothing (escalation.mjs); a wrong
// status, a survivor or a late stop still fails at first sight. Stop bounds run
// from the event that starts the stop, never from this process's spawn call.
// TERM probe (≤ 250 ms) + KILL drain (750 ms) + 450 ms to exit.
const stopBoundMs=1450;
async function expectEscalated(baseMs, attempt) {
 const result=await runEscalating(attempt,{baseMs});
 assert.equal(result.verdict,'pass',result.reason??`attempt failed without evidence (budgets ${result.budgets})`);
}
const notStarted=(facts)=>({verdict:'fail',...facts});
function discoveryProcessCase(kind, cancellation = null) {
 return cancellation?expectEscalated(10000,(budget,{last})=>discoveryProcessAttempt(kind,cancellation,budget,last))
  :expectEscalated(350,(budget,{last})=>discoveryProcessAttempt(kind,null,budget,last));
}
async function discoveryProcessAttempt(kind, cancellation, budget) {
 const h=harness(quarantine),marker=path.join(h.dir,'native-pids.json'),clock=path.join(h.dir,'runner-clock.json');
 // The runner records its own admission and exit times for the stop bound
 // (published by rename; epoch milliseconds, so not read as PIDs).
 const code=`const fixtureAdmittedAt=Date.now();process.on('exit',()=>{${publishListSource(clock,'[fixtureAdmittedAt,Date.now()]')}});\n`+
  h.calls.find(c=>c.cmd.endsWith('heavy-lock.sh')&&c.args[0]===process.execPath).args[2];
 const childCode=`process.on('SIGTERM',()=>{});setInterval(()=>{},1000);`;
 const command=kind.startsWith('descendant')
  ? `const {spawn}=require('node:child_process');const child=spawn(process.execPath,['-e',${JSON.stringify(childCode)}],{stdio:${JSON.stringify(kind==='descendant-no-pipes'?'ignore':'inherit')}});${publishListSource(marker,'[process.pid,child.pid]')}process.exit(0);`
  : `process.on('SIGTERM',()=>{});${publishListSource(marker,'[process.pid]')}setInterval(()=>{},1000);`;
 const runner=spawn(process.execPath,['-e',code,String(budget),process.execPath,'-e',command],{
  detached:true,stdio:['ignore','pipe','pipe'],
 });
 let stdout='',stderr='',capped=false,closed=false;
 runner.stdout.on('data',s=>stdout+=s);runner.stderr.on('data',s=>stderr+=s);
 const pids=()=>publishedPIDList(marker)??[];
 const killOwned=()=>{
  for(const pid of [...pids(),runner.pid]) {safeKill(pid,'SIGKILL',{group:true});safeKill(pid,'SIGKILL');}
 };
 // Only a hung runner reaches this cap; it is generous because startup under
 // load is slow, and the stop bound below is asserted on its own clock.
 const safety=setTimeout(()=>{capped=true;killOwned();},budget+15000);
 const completion=new Promise((resolve,reject)=>{runner.once('error',reject);runner.once('close',(status,signal)=>{closed=true;resolve({status,signal,at:Date.now()});});});
 try {
  let signalledAt=0;
  if(cancellation) {
   while(publishedPIDList(marker)===null&&!closed) await pause(10);
   assert.ok(publishedPIDList(marker)!==null,'native command must start before cancellation');
   signalledAt=Date.now();process.kill(runner.pid,cancellation);
  }
  const outcome=await completion;
  assert.equal(capped,false,'caller safety cap must not supply discovery termination');
  assert.equal(outcome.status,70,stderr);assert.equal(outcome.signal,null);
  const facts=attemptFacts({listFiles:[marker],stderr});
  if(!facts.evidence)return notStarted(facts);
  const owned=pids();
  if(cancellation)assert.ok(withinBound(signalledAt,outcome.at,stopBoundMs),`cancelled discovery must stop within ${stopBoundMs} ms of the signal`);
  else {
   let admittedAt=NaN,exitedAt=NaN;try{[admittedAt,exitedAt]=JSON.parse(readFileSync(clock,'utf8'));}catch{}
   assert.ok(withinBound(admittedAt+budget,exitedAt,stopBoundMs),`admitted discovery must stop within ${stopBoundMs} ms of its ${budget} ms budget (${exitedAt-admittedAt} ms)`);
  }
  for(let retry=0;retry<50&&owned.some(processExists);retry++) await pause(10);
  assert.deepEqual(owned.filter(processExists),[],'completed discovery must leave no live owned process');
  for(const pid of owned)
   assert.equal(safeKill(pid,0,{group:true}),false,`native process group ${pid} must be gone`);
  assert.match(stderr,/inventory|timeout|cancel/i);
  return {verdict:'pass',evidence:true,stdout};
 } finally {
  clearTimeout(safety);killOwned();runner.stdout.destroy();runner.stderr.destroy();
 }
}
test('discovery timeout escalates for a real TERM-ignoring command and leaves no live group',async()=>{
 await discoveryProcessCase('direct');
});
test('discovery bounds a successful child with a TERM-ignoring descendant holding output pipes',async()=>{
 await discoveryProcessCase('descendant');
});
for(const signal of ['SIGTERM','SIGINT']) test(`discovery ${signal} cancellation terminates its native process group`,async()=>{
 await discoveryProcessCase('direct',signal);
});
test('discovery does not accept successful root exit while a pipe-less descendant remains alive',async()=>{
 await discoveryProcessCase('descendant-no-pipes');
});

// Only the caller-death case depends on the discovery budget expiring (nothing
// else stops discovery once its caller is gone), so only it escalates; the
// wrapper cases are stopped by the kill and use a budget that cannot expire.
for(const mode of ['managed-wrapper','nested-wrapper','managed-caller']) test(`actual checked discovery preserves native ownership after hard death (${mode})`,async()=>{
 await expectEscalated(mode==='managed-caller'?350:10000,budget=>hardDeathAttempt(mode,budget));
});
async function hardDeathAttempt(mode,budget) {
 const nested=mode==='nested-wrapper',callerDeath=mode==='managed-caller';
 const h=harness(),script=path.join(h.dir,'checked.mjs'),supervisorFile=path.join(h.dir,'supervisor-pid'),nativeFile=path.join(h.dir,'native-pid'),callerFile=path.join(h.dir,'caller-pid');
 writeFileSync(h.quarantinePath,JSON.stringify(quarantine));
 const nativeCode=`process.on('SIGTERM',()=>{});${publishSource(nativeFile)}setInterval(()=>{},1000);`;
 writeFileSync(script,`
import {spawnSync} from 'node:child_process';
import {writeFileSync,renameSync} from 'node:fs';
import {runAppLane} from ${JSON.stringify(new URL('./app-lane.mjs',import.meta.url).href)};
writeFileSync(${JSON.stringify(callerFile+'.tmp')},String(process.pid));renameSync(${JSON.stringify(callerFile+'.tmp')},${JSON.stringify(callerFile)});
const status=runAppLane({quarantinePath:${JSON.stringify(h.quarantinePath)},env:process.env,spawn:(cmd,args,opts)=>{
 if(cmd==='xcrun') return {status:0,stdout:'/platform\\n',stderr:''};
 const source=${JSON.stringify(publishSource(supervisorFile))}+"\\n"+args[2];
 return spawnSync(cmd,[args[0],'-e',source,${JSON.stringify(String(budget))},process.execPath,'-e',${JSON.stringify(nativeCode)}],opts);
}});
process.exitCode=status;
`);
 const lockEnv={...fixtureEnv(),MADO_HEAVY_LOCK:path.join(h.dir,'heavy.lock'),MADO_MDPRO_LOCK:path.join(h.dir,'shared.lock'),MADO_HEAVY_LOCK_WAIT_SECS:'5'};
 if(nested){lockEnv.MADO_HEAVY_LOCK_HELD='1';lockEnv.MADO_HEAVY_CI_TOP_LEVEL='1';lockEnv.GITHUB_ACTIONS='true';}
 else delete lockEnv.MADO_HEAVY_LOCK_HELD;
 delete lockEnv.MDPRO_HEAVY_LOCK_HELD;delete lockEnv.NODE_TEST_CONTEXT;
 const realLock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
 const runner=spawn(callerDeath||nested?realLock:process.execPath,callerDeath||nested?[process.execPath,script]:[script],{env:lockEnv,detached:true,stdio:['ignore','pipe','pipe']});
 let stderr='',closed=false;runner.stdout.resume();runner.stderr.on('data',s=>stderr+=s);
 const known=()=>[supervisorFile,nativeFile,callerFile].map(publishedPID).filter(Boolean);
 const cleanup=()=>{for(const pid of [...known(),runner.pid]){safeKill(pid,'SIGKILL',{group:true});safeKill(pid,'SIGKILL');}};
 // Only a hung run reaches this cap; the drain bound below is asserted from the kill.
 let capped=false;const cap=setTimeout(()=>{capped=true;cleanup();},budget+15000);
 const completion=new Promise((resolve,reject)=>{runner.once('error',reject);runner.once('close',(status,signal)=>{closed=true;resolve({status,signal,at:Date.now()});});});
 try {
  // The native task publishes its PID once it ignores TERM. The run ends without
  // one only when the discovery budget expired before the task started.
  while(publishedPID(nativeFile)===null&&!closed)await pause(10);
  const facts=attemptFacts({pidFiles:[nativeFile],stderr});
  if(!facts.evidence){await completion;return notStarted(attemptFacts({pidFiles:[nativeFile],stderr}));}
  const supervisor=publishedPID(supervisorFile),native=publishedPID(nativeFile),caller=publishedPID(callerFile);
  assert.ok(supervisor&&native&&caller,stderr);
  const killedAt=Date.now();
  if(!safeKill(callerDeath?caller:supervisor,'SIGKILL')) {
   // Only the caller-death budget can end the run by itself before this kill;
   // then the kill tested nothing.
   assert.ok(callerDeath,`the ${mode} victim must be alive at the kill: ${stderr}`);
   await completion;
   return notStarted({evidence:false,executionTimeout:/execution timeout/.test(stderr)});
  }
  let competitor;
  if(!nested) {
   const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
   competitor=spawn(lock,[process.execPath,'-e',`let live=false;try{live=process.kill(${native},0);}catch(e){if(e.code!=='ESRCH')throw e;}console.log(JSON.stringify({live}));`],{env:lockEnv,stdio:['ignore','pipe','pipe']});
  }
  const competitorResult=competitor?new Promise((resolve,reject)=>{let out='',err='';competitor.stdout.on('data',s=>out+=s);competitor.stderr.on('data',s=>err+=s);competitor.once('error',reject);competitor.once('close',status=>resolve({status,out,err}));}):null;
  const outcome=await completion;assert.equal(capped,false,stderr);
  if(callerDeath)assert.notEqual(outcome.status,0,stderr);else assert.equal(outcome.status,70,stderr);
  assert.equal(outcome.signal,null);
  if(competitorResult) {const acquired=await competitorResult;assert.equal(acquired.status,0,acquired.err);assert.equal(JSON.parse(acquired.out).live,false,'heavy-lock must retain ownership until native tasks are gone');}
  for(let retry=0;retry<50&&processExists(native);retry++)await pause(10);
  assert.equal(processExists(native),false,'checked discovery must clean native task after supervisor hard death');
  // Discovery stops about a second after the kill (after its own budget in the
  // caller-death case); this rules out the top-level supervisor's 30 s drain.
  assert.ok(withinBound(killedAt,outcome.at,(callerDeath?budget:0)+3150),'hard-death cleanup must use bounded discovery drain');
  return {verdict:'pass',evidence:true};
 } finally {clearTimeout(cap);cleanup();runner.stdout.destroy();runner.stderr.destroy();}
}

// The outer budget of the timeout case is the timeout under test and must also
// outlast the startup of the registered discovery, so it escalates from 0.5 s.
// The cancel case only needs a budget that cannot expire.
test('discoveryOuterCancelAndTimeoutDrainRegisteredGroup', {timeout:120000}, async t=>{
 await expectEscalated(500,budget=>outerBoundaryAttempt(t,'timeout',budget));
 await expectEscalated(30000,budget=>outerBoundaryAttempt(t,'cancel',budget));
});
async function outerBoundaryAttempt(t,action,budget) {
  const dir=mkdtempSync(path.join(tmpdir(),'i657-discovery-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const pidPath=path.join(dir,'native-pid'),quarantinePath=path.join(dir,'quarantine.json'),script=path.join(dir,'run.mjs');
  writeFileSync(quarantinePath,JSON.stringify(quarantine));
  const native=`process.on('SIGTERM',()=>{});${publishSource(pidPath)}setInterval(()=>{},1000);`;
  writeFileSync(script,`
import {spawnSync} from 'node:child_process';
import {runAppLane} from ${JSON.stringify(new URL('./app-lane.mjs',import.meta.url).href)};
const env={...process.env,MADO_HEAVY_LOCK_EXEC_SECS:'5'}; /* fixture-env: sanitized — this job's handoff is the fixture supervisor's own */
process.exitCode=runAppLane({quarantinePath:${JSON.stringify(quarantinePath)},env,
 spawn:(cmd,args,opts)=>cmd==='xcrun'?{status:0,stdout:'/platform\\n',stderr:''}:
 spawnSync(cmd,[args[0],'-e',args[2],args[3],process.execPath,'-e',${JSON.stringify(native)}],opts)});
`);
  const env={...fixtureEnv(),MADO_HEAVY_LOCK_HELD:'1',MADO_HEAVY_CI_TOP_LEVEL:'1',GITHUB_ACTIONS:'true',
    MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_EXEC_SECS:String(budget/1000),
    MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.1'};
  delete env.NODE_TEST_CONTEXT;
  const wrapper=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
  const outer=spawn(wrapper,[process.execPath,script],{env,stdio:['ignore','ignore','pipe']});
  let stderr='';outer.stderr.on('data',s=>stderr+=s);
  let ended=false;
  const exited=new Promise(resolve=>outer.once('exit',(code,signal)=>{ended=true;resolve({code,signal});}));
  let pid=0;
  try{
   while(publishedPID(pidPath)===null&&!ended)await pause(10);
   pid=publishedPID(pidPath)??0;
   if(!pid){await exited;return notStarted(attemptFacts({pidFiles:[pidPath],stderr}));}
   if(action==='cancel')outer.kill('SIGTERM');
   const outcome=await exited;
   assert.equal(action==='timeout'?outcome.code:outcome.signal,action==='timeout'?124:'SIGTERM',stderr);
   for(let retry=0;retry<50&&processExists(pid);retry++)await pause(10);
   assert.equal(processExists(pid),false,`${action}: outer boundary drained discovery PID ${pid}`);
   return {verdict:'pass',evidence:true};
  } finally {
   safeKill(pid,'SIGKILL');
   if(outer.exitCode===null&&outer.signalCode===null)outer.kill('SIGKILL');
  }
}

// Real inherited-lock jobs must preserve processes discovery did not start.
const shellQuote = value => `'${value.replaceAll("'", "'\\''")}'`;
for(const shape of ['pipeline','background']) for(const nativeExit of [0,3])
test(`inherited discovery preserves ${shape} sibling on native exit ${nativeExit}`,async()=>{
 const h=harness(),lane=path.join(h.dir,'lane.mjs'),shell=path.join(h.dir,'job.sh');
 const laneStatus=path.join(h.dir,'lane-status'),siblingState=path.join(h.dir,'sibling-state');
 const siblingPid=path.join(h.dir,'sibling-pid'),siblingSignal=path.join(h.dir,'sibling-signaled');
 const supervisors=path.join(h.dir,'supervisors'),nativePids=path.join(h.dir,'native-pids');
 writeFileSync(h.quarantinePath,JSON.stringify(quarantine));
 const nativePrefix=`require('node:fs').appendFileSync(${JSON.stringify(nativePids)},String(process.pid)+'\\n');`;
 writeFileSync(lane,`
import {spawnSync} from 'node:child_process';
import {writeFileSync} from 'node:fs';
import {runAppLane} from ${JSON.stringify(new URL('./app-lane.mjs',import.meta.url).href)};
let stage=0;
const status=runAppLane({env:process.env,quarantinePath:${JSON.stringify(h.quarantinePath)},evidencePath:${JSON.stringify(path.join(h.dir,'evidence.log'))},spawn:(cmd,args,opts)=>{
 if(cmd==='xcrun')return {status:0,stdout:'/platform\\n',stderr:''};
 if(args[0]===process.execPath){
  const prefix="require('node:fs').appendFileSync("+${JSON.stringify(JSON.stringify(supervisors))}+",String(process.pid)+'\\\\n');\\n";
  const native=++stage===1?${JSON.stringify(nativePrefix+`process.exit(${nativeExit});`)}:${JSON.stringify(nativePrefix+`process.stdout.write(${JSON.stringify(inventory)});`)};
  return spawnSync(cmd,[args[0],'-e',prefix+args[2],'20000',process.execPath,'-e',native],opts);
 }
 return {status:0,stdout:${JSON.stringify(selected)},stderr:'',signal:null};
}});
writeFileSync(${JSON.stringify(laneStatus)},String(status));process.exitCode=status;
`);
 const sibling=path.join(h.dir,'sibling.cjs');
 writeFileSync(sibling,`process.on('SIGTERM',()=>{require('node:fs').writeFileSync(${JSON.stringify(siblingSignal)},'TERM');process.exit(19);});${publishSource(siblingPid)}setInterval(()=>{},1000);`);
 const node=shellQuote(process.execPath),quotedLane=shellQuote(lane);
 writeFileSync(shell,shape==='pipeline'
  ? `${node} ${quotedLane} | /bin/cat\nstatus=$?\nprintf '%s' "$status" > ${shellQuote(siblingState)}\nexit "$status"\n`
  : `${node} ${shellQuote(sibling)} >/dev/null 2>&1 &\nsibling=$!\nwhile [ ! -s ${shellQuote(siblingPid)} ]; do sleep 0.01; done\n${node} ${quotedLane}\nif kill -0 "$sibling" 2>/dev/null; then printf alive; else printf dead; fi > ${shellQuote(siblingState)}\nkill -KILL "$sibling" 2>/dev/null\nwait "$sibling" 2>/dev/null\nexit 0\n`);
 const env={...fixtureEnv(),MADO_HEAVY_LOCK:path.join(h.dir,'heavy.lock'),MADO_MDPRO_LOCK:path.join(h.dir,'shared.lock'),MADO_HEAVY_LOCK_WAIT_SECS:'5'};
 delete env.MADO_HEAVY_LOCK_HELD;delete env.MDPRO_HEAVY_LOCK_HELD;delete env.NODE_TEST_CONTEXT;
 const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
 const runner=spawn(lock,['/bin/sh',shell],{env,detached:true,stdio:['ignore','pipe','pipe']});
 let stdout='',stderr='',capped=false;runner.stdout.on('data',s=>stdout+=s);runner.stderr.on('data',s=>stderr+=s);
 const owned=()=>[...(publishedPIDLines(supervisors)??[]),...(publishedPIDLines(nativePids)??[]),publishedPID(siblingPid)].filter(Boolean);
 const cleanup=()=>{for(const pid of [...owned(),runner.pid]){safeKill(pid,'SIGKILL',{group:true});safeKill(pid,'SIGKILL');}};
 // 20 s discovery budget: the bound below, not the budget, is what a wait for
 // unrelated siblings would break. The cap only ends a hung run.
 const start=Date.now(),cap=setTimeout(()=>{capped=true;cleanup();},40000);
 try {
  const outcome=await new Promise((resolve,reject)=>{runner.once('error',reject);runner.once('close',(status,signal)=>resolve({status,signal}));});
  assert.equal(capped,false,stderr);assert.equal(outcome.status,0,stderr);assert.equal(outcome.signal,null);
  assert.equal(readFileSync(laneStatus,'utf8'),nativeExit===0?'0':'70',stderr);
  assert.equal(readFileSync(siblingState,'utf8'),shape==='pipeline'?'0':'alive','unrelated sibling must survive discovery');
  assert.equal(existsSync(siblingSignal),false,'discovery must not signal its background sibling');
  assert.ok(withinBound(start,Date.now(),10000),'discovery must not wait for unrelated siblings');
  if(nativeExit===0)assert.match(stdout,/Tests run: 5, Failures: 0/);
 } finally {clearTimeout(cap);cleanup();runner.stdout.destroy();runner.stderr.destroy();}
});

// Startup metadata failures are environment results; the native command must
// never start after either a failed ps invocation or unusable process identity.
for(const fault of ['snapshot timeout','missing supervisor identity'])
test(`discovery startup ${fault} returns 70 before native launch`,()=>{
 const h=harness(quarantine),marker=path.join(h.dir,'native-started');
 const code=h.calls.find(c=>c.cmd.endsWith('heavy-lock.sh')&&c.args[0]===process.execPath).args[2];
 const setup=fault==='snapshot timeout'
  ? "require('node:child_process').spawnSync=()=>({status:null,error:Object.assign(new Error('forced ps timeout'),{code:'ETIMEDOUT'}),stdout:'',stderr:''});\n"
  : "require('node:child_process').spawnSync=()=>({status:0,stdout:'',stderr:''});\n";
 const native=`require('node:fs').writeFileSync(${JSON.stringify(marker)},'started');`;
 const run=spawnSync(process.execPath,['-e',setup+code,'1000',process.execPath,'-e',native],{
  encoding:'utf8',timeout:5000,detached:true,
 });
 assert.equal(run.status,70,run.stderr);assert.equal(run.signal,null);
 assert.match(run.stderr,/app-lane inventory.*cannot (inspect|identify) discovery process group/);
 assert.equal(existsSync(marker),false,'failed startup metadata must prevent native launch');
});

// #705 T4: the startup snapshot runs once, before the native command, while
// node, python3 and the lock are still starting; a busy machine can take
// longer than the 250 ms polling limit to answer one ps. A slow first snapshot
// must not fail discovery. The real /bin/ps answers after a 0.4 s delay.
test('discovery startup tolerates one slow process snapshot',()=>{
 const runOnce=delayFirst=>{
  const h=harness(quarantine),log=path.join(h.dir,'slow-ps');
  const code=h.calls.find(c=>c.cmd.endsWith('heavy-lock.sh')&&c.args[0]===process.execPath).args[2];
  const setup=delayFirst?`{const cp=require('node:child_process'),real=cp.spawnSync;let first=true;
cp.spawnSync=(cmd,args,opts)=>{if(first&&cmd==='/bin/ps'){first=false;require('node:fs').appendFileSync(${JSON.stringify(log)},'delayed\\n');
return real('/bin/sh',['-c','sleep 0.4; exec /bin/ps "$@"','ps',...args],opts);}return real(cmd,args,opts);};}
`:'';
  const native=`process.stdout.write('inventory-ok\\n');`;
  const run=spawnSync(process.execPath,['-e',setup+code,'5000',process.execPath,'-e',native],{encoding:'utf8',timeout:20000,detached:true});
  return {run,delayed:existsSync(log)?readFileSync(log,'utf8'):''};
 };
 const plain=runOnce(false),slow=runOnce(true);
 assert.equal(plain.run.status,0,plain.run.stderr);
 assert.equal(slow.delayed,'delayed\n','the startup snapshot was the delayed one');
 assert.equal(slow.run.status,0,slow.run.stderr);assert.equal(slow.run.signal,null);
 assert.doesNotMatch(slow.run.stderr,/startup failed/);
 assert.equal(slow.run.stdout,plain.run.stdout);
 assert.match(slow.run.stdout,/inventory-ok/);
});

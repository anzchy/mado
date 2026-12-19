#!/usr/bin/env node
/** Observe the LaunchServices App host while xcodebuild runs, and register it with the owner. */
import {spawn,spawnSync} from 'node:child_process';
import {realpathSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {queryHostProcesses} from '../ci/app-host-ownership.mjs';
import {createHostedOwnerCertainty} from './hosted-owner-certainty.mjs';
import {startRegistrar} from './hosted-registrar.mjs';

const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
const [command,...args]=process.argv.slice(2);
const token=process.env.MADO_TEST_RUN_TOKEN;
const executable=process.env.MADO_HOST_EXECUTABLE;
const control=Number(process.env.MADO_HEAVY_CONTROL_FD);
if(!command||!token||!executable||!Number.isInteger(control)||control<3||control>64){
  process.stderr.write('hosted-owner: missing host identity or parent registration channel; cleanup incomplete\n');
  process.exit(70);
}
let canonical;
try{canonical=realpathSync(executable);}catch{
  process.stderr.write('hosted-owner: App executable unavailable; cleanup incomplete\n');
  process.exit(70);
}
const stdio=['ignore','ignore','ignore'];
while(stdio.length<=control)stdio.push('ignore');
stdio[control]=control;
const flock=Number(process.env.MADO_HEAVY_FLOCK_FD);
if(Number.isInteger(flock)&&flock>=3&&flock<=64){while(stdio.length<=flock)stdio.push('ignore');stdio[flock]=flock;}
const identities=new Map();
// #1152: ACKed by both supervisors but not yet seen again. The next clean snapshot must show the same
// (pid, birth) with this run's marker and executable, or the run is refused: the ACK alone cannot prove the
// supervisors registered this host rather than a process that reused its PID.
const pending=new Map();
const certainty=createHostedOwnerCertainty();
let observed=false,childExited=false,childCode=null,childSignal=null,stopping=false,hostPresent=false;
let lastSnapshot=null;
const blockingReasons=new Set();
const emit=(event,details)=>process.stderr.write(`hosted-owner: ${event} ${JSON.stringify({at:Date.now(),...details})}\n`);
const block=reason=>{certainty.block();blockingReasons.add(reason);};
// #1152: one registration helper for the whole run, ready before xcodebuild starts. Registration used to start
// env, bash and python per call inside its 2000 ms limit.
const registrar=startRegistrar({command:lock,args:['--control-client'],env:process.env,fds:[control],
  onEvent:event=>emit(event.kind==='late'?'registration-late':'registrar',event)});
try{
  const ready=await registrar.ready;
  emit('registrar-ready',{pid:ready.pid,helperAt:ready.at??null});
}catch(error){
  emit('registrar',{kind:'not-ready',message:error.message});
  await registrar.close();
  process.stderr.write('hosted-owner: registration helper not ready; cleanup incomplete\n');
  process.exit(70);
}
const timing=result=>({id:result.id,reason:result.reason,dispatchAt:result.dispatchAt,
  elapsedMilliseconds:result.elapsedMilliseconds,timeoutMilliseconds:result.timeoutMilliseconds,helper:result.helper});
const child=spawn(command,args,{env:process.env,stdio:['ignore','pipe','pipe']});
child.stdout.pipe(process.stdout);child.stderr.pipe(process.stderr);
child.on('error',error=>{block('native-launch-failed');childExited=true;
  emit('child-error',{message:error.message});});
child.on('close',(code,signal)=>{childExited=true;childCode=code;childSignal=signal;});
for(const name of ['SIGINT','SIGTERM'])process.on(name,()=>{
  stopping=true;try{child.kill(name);}catch{};
});
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const settledAt=()=>Date.now()+30000;
let drainDeadline=null;
while(true){
  let confirmNow=false;
  const snapshot=queryHostProcesses({token,executable:canonical});
  const matching=snapshot.processes.filter(row=>row.marker===token);
  lastSnapshot={complete:snapshot.complete,unknown:snapshot.unknown,
    transport:{stage:snapshot.transport?.stage,status:snapshot.transport?.status,
      signal:snapshot.transport?.signal,errorCode:snapshot.transport?.errorCode,
      elapsedMilliseconds:snapshot.transport?.elapsedMilliseconds,
      timeoutMilliseconds:snapshot.transport?.timeoutMilliseconds}};
  emit('query',{child:{pid:child.pid,exited:childExited,code:childCode,signal:childSignal},
    drainDeadline,stopping,snapshot:lastSnapshot,candidateCount:snapshot.processes.length,
    matching:matching.map(row=>({pid:row.pid,ppid:row.ppid,pgid:row.pgid,birth:row.birth,
      executableMatches:row.executable===canonical}))});
  if(certainty.observe(snapshot)){
    const current=snapshot.processes.filter(p=>p.marker===token&&p.executable===canonical&&
      p.pid!==process.pid&&p.pid!==child.pid);
    hostPresent=current.length>0;
    for(const [pid,acked] of pending){
      pending.delete(pid);
      const seen=current.find(row=>row.pid===pid);
      if(seen&&seen.birth===acked.identity.birth){
        identities.set(pid,acked.identity);
        emit('registration',{pid,result:'registered',birth:acked.identity.birth,...timing(acked.result)});
      }else{
        block('host-identity-unconfirmed');
        emit('registration',{pid,result:'unconfirmed',birth:acked.identity.birth,seenBirth:seen?.birth??null,
          ...timing(acked.result)});
      }
    }
    for(const identity of current){
      observed=true;
      const prior=identities.get(identity.pid);
      if(prior&&prior.birth!==identity.birth){block('host-identity-changed');
        emit('registration',{pid:identity.pid,result:'identity-changed',birth:identity.birth,registeredBirth:prior.birth});
        continue;}
      if(!prior&&!pending.has(identity.pid)){
        const result=await registrar.request('host',identity.pid);
        if(!result.ok){
          block('host-registration-failed');
          emit('registration',{pid:identity.pid,result:'failed',birth:identity.birth,...timing(result)});
        }else{
          pending.set(identity.pid,{identity,result});confirmNow=true;
          emit('registration-acked',{pid:identity.pid,birth:identity.birth,...timing(result)});
        }
      }
    }
    if(childExited&&current.length===0)break;
  }
  if(childExited&&drainDeadline===null)drainDeadline=settledAt();
  if(drainDeadline!==null&&Date.now()>=drainDeadline){block('drain-deadline-expired');break;}
  if(!confirmNow)await sleep(100);
}
if(pending.size){block('host-identity-unconfirmed');
  for(const pid of pending.keys())emit('registration',{pid,result:'unconfirmed',seenBirth:null});}
const complete=certainty.canComplete({observed,hostPresent,childExited,childSignal,stopping});
const lastClean=lastSnapshot?.complete===true&&Array.isArray(lastSnapshot.unknown)&&lastSnapshot.unknown.length===0;
const refusedBy=[...blockingReasons];
if(!lastSnapshot?.complete)refusedBy.push('query-incomplete');
if(!Array.isArray(lastSnapshot?.unknown)||lastSnapshot.unknown.length)refusedBy.push('unknown-pid');
if(!observed)refusedBy.push('host-never-observed');
if(identities.size===0)refusedBy.push('host-never-registered');
if(lastClean&&hostPresent)refusedBy.push('host-alive');
if(!childExited)refusedBy.push('child-still-running');
if(childSignal)refusedBy.push('child-signaled');
if(stopping)refusedBy.push('owner-stopping');
if(!complete&&refusedBy.length===0)refusedBy.push('certainty-blocked');
emit('decision',{result:complete?'complete':'refused',observed,registeredPids:[...identities.keys()],
  lastSnapshot,hostAlive:lastClean?hostPresent:null,child:{pid:child.pid,exited:childExited,code:childCode,
    signal:childSignal},stopping,refusedBy});
if(!complete){
  const result=await registrar.request('host-unknown');
  let marked=result.ok;
  emit('unknown-cleanup-mark',{via:'helper',status:result.ok?0:70,...timing(result)});
  if(!marked){
    // The helper is dead or stalled: one one-shot command, as before #1152, so the supervisor still learns it.
    const mark=spawnSync(lock,['--mark-host-unknown'],{env:process.env,stdio,timeout:2000});
    marked=mark.status===0&&!mark.error;
    emit('unknown-cleanup-mark',{via:'command',status:mark.status,signal:mark.signal,error:mark.error?.message??null});
  }
  if(!marked)process.stderr.write('hosted-owner: supervisor could not record unknown host cleanup\n');
}
await registrar.close();
if(!complete){
  process.stderr.write('hosted-owner: host cleanup incomplete or unregistered; refusing result\n');
  process.exitCode=70;
}else process.exitCode=childCode??70;

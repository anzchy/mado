/** One persistent heavy-lock control client for hosted host registration (#1152).
 *
 * Registration used to start env → bash → python per call under a 2000 ms limit; under runner load the start
 * alone could use the whole limit. The owner now starts `heavy-lock.sh --control-client` once, before xcodebuild,
 * and sends each `host` / `host-unknown` request over the helper's stdin. The helper forwards it through the
 * unchanged send_control (private reply socket) and answers one JSON line.
 *
 * Guarantees: each request's limit runs from the moment it is written (helper-reported times never shorten
 * it); a reply after the limit, or for another id, is never counted (a late reply is reported through onEvent);
 * a helper that exits or never becomes ready fails every request closed, and no second helper is started. */
import {spawn} from 'node:child_process';
import {performance} from 'node:perf_hooks';

/** Default registration limit, measured from the moment a request is written to the helper. */
export const REGISTRATION_TIMEOUT_MILLISECONDS=2000;
const DEFAULT_READY_TIMEOUT_MILLISECONDS=20000;

/** Start the helper; returns {pid, ready, request(kind,pid,{timeoutMs}), close()}.
 * `fds` lists inherited descriptors passed at the same number (the heavy-lock control socket).
 * `now` is the monotonic clock in ms (tests inject it); the limit is checked at the timer and when a reply is handled. */
export function startRegistrar({command,args=[],env=process.env,fds=[],
  readyTimeoutMs=DEFAULT_READY_TIMEOUT_MILLISECONDS,onEvent=()=>{},now=()=>performance.now()}={}){
  const stdio=['pipe','pipe','pipe'];
  for(const fd of fds){while(stdio.length<=fd)stdio.push('ignore');stdio[fd]=fd;}
  const child=spawn(command,args,{env,stdio});
  const pending=new Map();
  let nextId=1,state='starting',buffer='',errorText='',readyTimer=null;
  let settleReady;
  const ready=new Promise((resolve,reject)=>{settleReady={resolve,reject};});
  ready.catch(()=>{});
  const fail=reason=>{
    if(state==='starting'){clearTimeout(readyTimer);settleReady.reject(new Error(`registration helper ${reason}`));}
    state='dead';
    for(const [id,entry] of pending){pending.delete(id);entry.finish(false,'helper-exited',null);}
  };
  readyTimer=setTimeout(()=>{
    if(state!=='starting')return;
    fail(`not ready within ${readyTimeoutMs} ms`);
    try{child.kill('SIGKILL');}catch{}
  },readyTimeoutMs);
  child.on('error',error=>{onEvent({kind:'helper-error',message:error.message});fail('could not start');});
  child.on('exit',(code,signal)=>{onEvent({kind:'helper-exit',code,signal,stderr:errorText.slice(-2000)});fail('exited');});
  child.stdin.on('error',()=>{});
  child.stderr.setEncoding('utf8');
  child.stderr.on('data',chunk=>{errorText+=chunk;onEvent({kind:'helper-stderr',text:chunk});});
  child.stdout.setEncoding('utf8');
  child.stdout.on('data',chunk=>{
    buffer+=chunk;let at;
    while((at=buffer.indexOf('\n'))>=0){
      const line=buffer.slice(0,at);buffer=buffer.slice(at+1);
      let message;try{message=JSON.parse(line);}catch{onEvent({kind:'helper-garbage',line:line.slice(0,500)});continue;}
      if(state==='starting'){
        if(message?.ready===true){state='ready';clearTimeout(readyTimer);settleReady.resolve({pid:child.pid,at:message.at});}
        else onEvent({kind:'helper-garbage',line:line.slice(0,500)});
        continue;
      }
      const entry=Number.isInteger(message?.id)?pending.get(message.id):undefined;
      if(!entry){onEvent({kind:'late',id:message?.id??null,ok:message?.ok===true,reply:message?.reply??null});continue;}
      pending.delete(message.id);
      // The limit is checked where the reply is handled too: a reply and the timer can fall due in the same
      // loop turn, and libuv may run the read first. A reply after the limit is late, never credited.
      if(now()-entry.started>=entry.timeoutMs){
        entry.finish(false,'timeout',null);
        onEvent({kind:'late',id:message.id,ok:message.ok===true,reply:message.reply??null});
        continue;
      }
      const accepted=message.ok===true&&message.reply==='OK';
      entry.finish(accepted,accepted?'registered':'refused',{pid:message.pid,reply:message.reply??null,
        error:message.error??null,receivedAt:message.receivedAt??null,sentAt:message.sentAt??null,ackAt:message.ackAt??null});
    }
  });
  function request(kind,pid,{timeoutMs=REGISTRATION_TIMEOUT_MILLISECONDS}={}){
    const id=nextId++;
    const dispatchAt=Date.now(),started=now();
    const base={id,kind,pid:pid??null,dispatchAt,timeoutMilliseconds:timeoutMs};
    const done=(ok,reason,helper)=>({...base,ok,reason,helper,elapsedMilliseconds:+(now()-started).toFixed(1)});
    if(state==='starting')return Promise.resolve(done(false,'not-ready',null));
    if(state!=='ready')return Promise.resolve(done(false,'helper-unavailable',null));
    return new Promise(resolve=>{
      let timer;
      pending.set(id,{started,timeoutMs,finish:(ok,reason,helper)=>{clearTimeout(timer);resolve(done(ok,reason,helper));}});
      timer=setTimeout(()=>{if(pending.delete(id))resolve(done(false,'timeout',null));},timeoutMs);
      child.stdin.write(JSON.stringify(kind==='host'?{id,kind,pid}:{id,kind})+'\n');
    });
  }
  /** End the helper (stdin EOF); SIGKILL if it has not exited within graceMs. Resolves when it is gone. */
  function close({graceMs=3000}={}){
    if(child.exitCode!==null||child.signalCode!==null)return Promise.resolve();
    return new Promise(resolve=>{
      const timer=setTimeout(()=>{try{child.kill('SIGKILL');}catch{}},graceMs);
      child.once('exit',()=>{clearTimeout(timer);resolve();});
      try{child.stdin.end();}catch{}
      if(state==='starting'){try{child.kill('SIGKILL');}catch{}}
    });
  }
  return {pid:child.pid,ready,request,close};
}

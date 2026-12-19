// #1152 WI-3: the owner's client for the persistent registration helper, driven by fake helpers.
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {startRegistrar,REGISTRATION_TIMEOUT_MILLISECONDS} from './hosted-registrar.mjs';

// One fake helper; FAKE_MODE picks its behaviour. It speaks the --control-client line protocol.
const fake=`
const mode=process.env.FAKE_MODE;let buffer='',count=0;const held=[];
const now=()=>Date.now();
const write=value=>process.stdout.write(JSON.stringify({...value,pid:process.pid})+'\\n');
const reply=(request,extra={})=>write({id:request.id,ok:true,reply:'OK',error:null,receivedAt:now(),sentAt:now(),ackAt:now(),...extra});
if(mode==='exit-before-ready')process.exit(3);
if(mode!=='never-ready')write({ready:true,at:now()});
setInterval(()=>{},1000);
process.stdin.on('data',chunk=>{buffer+=chunk;let at;while((at=buffer.indexOf('\\n'))>=0){
  const request=JSON.parse(buffer.slice(0,at));buffer=buffer.slice(at+1);count++;
  if(mode==='ok')reply(request);
  else if(mode==='refuse')write({id:request.id,ok:false,reply:'NO',error:null,receivedAt:now(),sentAt:now(),ackAt:now()});
  else if(mode==='late')setTimeout(()=>reply(request),2300);
  else if(mode==='never')held.push(request);
  else if(mode==='exit-during')process.exit(4);
  else if(mode==='wrong-id')reply({id:request.id+100});
  else if(mode==='late-first-hold-second'){if(count===1)held.push(request);else{reply(held[0]);held.push(request);}}
  else if(mode==='delay100')setTimeout(()=>reply(request),100);
  else if(mode==='forged'){const sent=now();setTimeout(()=>{const t=now();
    reply(request,{receivedAt:t-50,sentAt:t-50,ackAt:t});},2300);}
}});`;

function setup(t){
  const dir=mkdtempSync(path.join(tmpdir(),'registrar-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const script=path.join(dir,'helper.cjs');writeFileSync(script,fake);
  return script;
}
/** Start a registrar on a fake helper; a missing or throwing implementation fails by assertion. */
function start(t,mode,options={}){
  const script=setup(t);const events=[];let registrar;
  assert.doesNotThrow(()=>{registrar=startRegistrar({command:process.execPath,args:[script],
    env:{...process.env,FAKE_MODE:mode},onEvent:event=>events.push(event),...options});});
  assert.ok(registrar&&typeof registrar.request==='function','startRegistrar returns a registrar');
  t.after(()=>registrar.close());
  return {registrar,events};
}
const sleep=ms=>new Promise(resolve=>setTimeout(resolve,ms));

test('registrarRegistersOverOneHelperWithStepTimes',async t=>{
  const {registrar}=start(t,'ok');
  const ready=await registrar.ready;
  assert.equal(ready.pid,registrar.pid);
  const first=await registrar.request('host',4242);
  const second=await registrar.request('host-unknown');
  for(const result of [first,second]){
    assert.equal(result.ok,true,JSON.stringify(result));
    assert.equal(result.reason,'registered');
    assert.equal(result.helper.pid,registrar.pid,'served by the one helper');
    assert.ok(Number.isFinite(result.dispatchAt)&&Number.isFinite(result.elapsedMilliseconds));
    for(const key of ['receivedAt','sentAt','ackAt'])assert.ok(Number.isFinite(result.helper[key]),key);
    assert.equal(result.timeoutMilliseconds,2000);
  }
  assert.notEqual(first.id,second.id,'each request has its own id');
});

test('registrarDefaultLimitIsTwoSeconds',()=>{
  assert.equal(REGISTRATION_TIMEOUT_MILLISECONDS,2000);
});

test('registrarRefusesAnAckAfterTheLimitAndReportsItLate',async t=>{
  const {registrar,events}=start(t,'late');
  await registrar.ready;
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason,result.timeoutMilliseconds],[false,'timeout',2000],JSON.stringify(result));
  await sleep(600);
  const late=events.filter(event=>event.kind==='late');
  assert.equal(late.length,1,JSON.stringify(events));
  assert.equal(late[0].id,result.id,'the late ACK is reported for its own request and never counted');
});

test('registrarUnansweredRequestTimesOut',async t=>{
  const {registrar}=start(t,'never');
  await registrar.ready;
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason],[false,'timeout']);
});

test('registrarReportsAHelperRefusal',async t=>{
  const {registrar}=start(t,'refuse');
  await registrar.ready;
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason,result.helper?.reply],[false,'refused','NO'],JSON.stringify(result));
});

test('registrarFailsClosedWhenTheHelperDies',async t=>{
  const {registrar}=start(t,'exit-during');
  await registrar.ready;
  const during=await registrar.request('host',4242);
  assert.deepEqual([during.ok,during.reason],[false,'helper-exited'],JSON.stringify(during));
  const after=await registrar.request('host',4343);
  assert.deepEqual([after.ok,after.reason],[false,'helper-unavailable'],JSON.stringify(after));
  assert.equal(after.helper,null,'no new helper is started');
});

test('registrarReadyRejectsWhenTheHelperExitsFirst',async t=>{
  const {registrar}=start(t,'exit-before-ready');
  await assert.rejects(registrar.ready);
  const result=await registrar.request('host',4242);
  assert.equal(result.ok,false);
});

test('registrarReadyRejectsAfterItsTimeoutAndStopsTheHelper',async t=>{
  const {registrar}=start(t,'never-ready',{readyTimeoutMs:300});
  await assert.rejects(registrar.ready);
  await sleep(200);
  assert.throws(()=>process.kill(registrar.pid,0),'the never-ready helper is stopped');
});

test('registrarNeverAcceptsAReplyForAnotherId',async t=>{
  const {registrar}=start(t,'wrong-id');
  await registrar.ready;
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason],[false,'timeout']);
});

test('registrarRefusesARequestBeforeReady',async t=>{
  const {registrar}=start(t,'ok');
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason],[false,'not-ready']);
  await registrar.ready;
});

test('registrarLateAckIsNotCreditedToTheNextRequest',async t=>{
  const {registrar,events}=start(t,'late-first-hold-second');
  await registrar.ready;
  const first=await registrar.request('host',4242);
  assert.equal(first.reason,'timeout');
  const second=await registrar.request('host',4343);
  assert.deepEqual([second.ok,second.reason],[false,'timeout'],'the late ACK for request 1 never answers request 2');
  const late=events.filter(event=>event.kind==='late');
  assert.deepEqual(late.map(event=>event.id),[first.id]);
});

test('registrarLimitRunsFromTheRequestNotFromReady',async t=>{
  const {registrar}=start(t,'delay100');
  await registrar.ready;
  await sleep(2500);
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason],[true,'registered'],JSON.stringify(result));
});

test('registrarLimitIgnoresHelperReportedTimes',async t=>{
  const {registrar}=start(t,'forged');
  await registrar.ready;
  const result=await registrar.request('host',4242);
  assert.deepEqual([result.ok,result.reason],[false,'timeout'],'helper timestamps never shorten the measured wait');
});

// #1152 review M1: a reply handled after the limit has passed is refused even when its timer has not
// run yet (under load, libuv can deliver the reply in the same loop turn the timer falls due). The
// injected clock jumps past the limit right after the write; the real timer is far away.
test('registrarRefusesAReplyHandledAfterTheLimit',async t=>{
  let offset=0;
  const {registrar,events}=start(t,'delay100',{now:()=>performance.now()+offset});
  await registrar.ready;
  const pending=registrar.request('host',4242);
  offset=REGISTRATION_TIMEOUT_MILLISECONDS+1;
  const result=await pending;
  assert.deepEqual([result.ok,result.reason,result.timeoutMilliseconds],[false,'timeout',2000],JSON.stringify(result));
  assert.ok(result.elapsedMilliseconds>2000,JSON.stringify(result));
  assert.deepEqual(events.filter(event=>event.kind==='late').map(event=>event.id),[result.id],JSON.stringify(events));
});

test('registrarAcceptsAReplyHandledJustInsideTheLimit',async t=>{
  let offset=0;
  const {registrar}=start(t,'ok',{now:()=>performance.now()+offset});
  await registrar.ready;
  const pending=registrar.request('host',4242);
  offset=REGISTRATION_TIMEOUT_MILLISECONDS-500;
  const result=await pending;
  assert.deepEqual([result.ok,result.reason],[true,'registered'],JSON.stringify(result));
});

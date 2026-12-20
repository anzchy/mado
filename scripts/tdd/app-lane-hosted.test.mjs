import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { baseline, selected, inventory, quarantine, result, assertInvalidRed, temporaryDirectories, nativeCalls, assertPublishedGone, hostedNativeHarness } from './app-lane.helpers.mjs';

// #1172: moved unchanged from app-lane.test.mjs (the family and its shared fixtures: app-lane.helpers.mjs).

// #393: the hosted result must prove every selected identity completed exactly once.
const { parseHostedResult } = await import('./hosted-app-lane.mjs');
const hostedExpected = ['hostProof()', 'pan(tabCount:)'];
function hostedFixture() {
 return {
  run: {status:0,signal:null,stdout:'** TEST EXECUTE SUCCEEDED **\n',stderr:''},
  summary: {totalTestCount:2,passedTests:2,failedTests:0,skippedTests:0,testFailures:[],result:'Passed'},
  tree: {testNodes:[{nodeType:'Test Plan',children:[
   {nodeType:'Test Case',nodeIdentifier:'hostProof()',result:'Passed'},
   {nodeType:'Test Case',nodeIdentifier:'pan(tabCount:)',result:'Passed'}]}]},
 };
}
test('hosted successful results require the selected identities and complete artifact totals',()=>{
 const f=hostedFixture();const r=parseHostedResult(f.run,f.summary,f.tree,hostedExpected);
 assert.equal(r.status,0);assert.equal(r.reliable,true);assert.equal(r.count,2);assert.equal(r.failed,0);
});
test('hosted assertion failure remains a completed failure with names',()=>{
 const f=hostedFixture();f.run.status=65;f.run.stdout='** TEST EXECUTE FAILED **\n';
 f.summary.passedTests=1;f.summary.failedTests=1;f.summary.result='Failed';
 f.summary.testFailures=[{testName:'pan(tabCount:)'}];f.tree.testNodes[0].children[1].result='Failed';
 const r=parseHostedResult(f.run,f.summary,f.tree,hostedExpected);
 assert.equal(r.status,1);assert.equal(r.reliable,true);assert.equal(r.failed,1);assert.deepEqual(r.failureNames,['pan(tabCount:)']);
});
for (const [name,corrupt] of [
 ['missing summary',f=>f.summary=null], ['missing tree',f=>f.tree=null],
 ['missing test',f=>f.tree.testNodes[0].children.pop()],
 ['duplicate test',f=>f.tree.testNodes[0].children.push(f.tree.testNodes[0].children[0])],
 ['wrong identity',f=>f.tree.testNodes[0].children[0].nodeIdentifier='unrelated()'],
 ['zero tests',f=>{f.summary.totalTestCount=0;f.summary.passedTests=0;f.tree.testNodes=[];}],
 ['skipped only',f=>{f.summary.passedTests=0;f.summary.skippedTests=2;f.tree.testNodes[0].children.forEach(n=>n.result='Skipped');}],
 ['cancelled',f=>{f.run.status=null;f.run.signal='SIGTERM';}],
 ['crash',f=>{f.run.status=65;f.run.stderr='error: Process exited with signal 11';}],
 ['spawn error',f=>f.run.error=new Error('test launch unavailable')],
 ['contradictory exit',f=>f.run.status=65],
 ['contradictory total',f=>f.summary.totalTestCount=3],
 ['missing completion',f=>f.run.stdout='partial output'],
]) test(`hosted corrupt ${name} never authorizes completed counts`,()=>{
 const f=hostedFixture();corrupt(f);const r=parseHostedResult(f.run,f.summary,f.tree,hostedExpected);
 assert.equal(r.status,70);assert.equal(r.reliable,false);assert.equal(r.count,0);
});

const { runCompleteAppLane } = await import('./app-lane.mjs');
const { hostedTestNames } = await import('./hosted-app-lane.mjs');
function combinedHarness({filter,unhostedStatus=0,hostedStatus=0,missingResult=false}={}) {
 const dir=mkdtempSync(path.join(tmpdir(),'i393-combined-'));temporaryDirectories.add(dir);
 const quarantinePath=path.join(dir,'quarantine.json');writeFileSync(quarantinePath,'[]');
 let stdout='',stderr='';const mechanisms=[];
 const names=filter ? hostedTestNames.filter(n=>new RegExp(filter).test('MadoHostedFocusTests.'+n)) : hostedTestNames;
 const spawn=(cmd,args,opts)=>{
  if(cmd==='xcrun'&&args[0]==='--show-sdk-platform-path') return result('/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform\n');
  if(args.includes('swiftc')) return result('');
  if(args.includes('xctest')) {mechanisms.push('unhosted');return {...result(baseline),status:unhostedStatus};}
  if(args.includes('xcodebuild')) {mechanisms.push('hosted');return {status:hostedStatus,stdout:hostedStatus===0?'** TEST EXECUTE SUCCEEDED **\n':'** TEST EXECUTE FAILED **\n'};}
  if(args.includes('xcresulttool')) {
   if(missingResult) return {status:1,stdout:''};
   if(args.includes('summary')) return result(JSON.stringify(i393ProtocolSubset(names,hostedStatus!==0).summary));
   return result(JSON.stringify(i393ProtocolSubset(names,hostedStatus!==0).tree));
  }
  return result(inventory);
 };
 const destination=path.join(dir,'result.json');
 const env={MADO_APP_LANE_NO_RETRY:'1',MADO_APP_RESULT_PATH:destination,MADO_APP_RESULT_ID:'current',...(filter?{MADO_APP_FILTER:filter}:{})};
 const status=runCompleteAppLane({spawn,env,quarantinePath,evidencePath:path.join(dir,'attempt.log'),stdout:s=>stdout+=s,stderr:s=>stderr+=s});
 return {status,stdout,stderr,mechanisms,record:existsSync(destination)?JSON.parse(readFileSync(destination)):null};
}
test('complete App lane conserves both groups and only succeeds when both complete',()=>{
 const h=combinedHarness();assert.equal(h.status,0,h.stderr);assert.deepEqual(h.mechanisms,['unhosted','hosted']);
 assert.match(h.stdout,/Tests run: 11, Failures: 0/);assert.equal(h.record.complete,true);assert.equal(h.record.status,0);
});
test('focused filter runs hosted bodies exactly once without requiring retained tests',()=>{
 const h=combinedHarness({filter:'issue521'});assert.equal(h.status,0,h.stderr);assert.deepEqual(h.mechanisms,['hosted']);
 assert.match(h.stdout,/Tests run: 1, Failures: 0/);
});
test('retained-only filter does not run hosted bodies',()=>{
 const h=combinedHarness({filter:'Probe'});assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/Tests run: 7, Failures: 0/);assert.deepEqual(h.mechanisms,['unhosted']);
});
for(const options of [{unhostedStatus:1},{hostedStatus:65},{missingResult:true},{filter:'doesNotExist'}])
 test('complete App lane refuses an unsuccessful or absent required group '+JSON.stringify(options),()=>{
  const h=combinedHarness(options);assert.notEqual(h.status,0);assert.equal(h.record.status,h.status);assert.equal(h.record.complete,true);
 });

function hostedParameterizedFixture() {
 const name='issue521WindowDragPansFromCanvasAndTabFocusedTools(tabCount:)';
 return {name,run:{status:0,stdout:'** TEST EXECUTE SUCCEEDED **\n'},
  summary:{totalTestCount:1,passedTests:1,failedTests:0,skippedTests:0,devicesAndConfigurations:[{passedTests:3,failedTests:0,skippedTests:0}]},
  tree:{testNodes:[{nodeType:'Test Case',nodeIdentifier:name,result:'Passed',children:[0,1,2].map(n=>({nodeType:'Arguments',name:String(n),result:'Passed'}))}]}};
}
test('hosted parameterized cases preserve all three distinct drag inputs',()=>{
 const f=hostedParameterizedFixture();const r=parseHostedResult(f.run,f.summary,f.tree,[f.name]);
 assert.equal(r.status,0);assert.equal(r.count,1);assert.equal(r.caseCount,3);
});
for(const [name,corrupt] of [
 ['missing argument with consistent totals',f=>{f.tree.testNodes[0].children.pop();f.summary.devicesAndConfigurations[0].passedTests=2;}],
 ['duplicate argument',f=>f.tree.testNodes[0].children[2].name=f.tree.testNodes[0].children[1].name],
 ['parent contradiction',f=>f.tree.testNodes[0].result='Failed'],
]) test(`hosted parameterized ${name} fails closed`,()=>{
 const f=hostedParameterizedFixture();corrupt(f);const r=parseHostedResult(f.run,f.summary,f.tree,[f.name]);
 assert.equal(r.status,70);assert.equal(r.reliable,false);
});

const { runHostedAppLane } = await import('./hosted-app-lane.mjs');
test('heldAndUnheldLanesPreservePassAndAssertionFailure hosted',()=>{
 for(const held of [false,true])for(const failed of [false,true]){
  const good=hostedNativeHarness(held,failed,false);
  assert.equal(good.status,failed?1:0,good.stderr);assert.match(good.stdout,/hosted-app-lane Tests run: 1, Failures: [01]/);
  const bad=hostedNativeHarness(held,failed,true);
  assert.equal(bad.status,70,bad.stderr);assert.doesNotMatch(bad.stdout,/hosted-app-lane Tests run:/);
 }
});
test('unterminatedDescendantStderrCannotHideIncompleteCleanup hosted',()=>{
 const r=hostedNativeHarness(false,true,true,true);
 assert.equal(r.status,70,r.stderr);assert.doesNotMatch(r.stdout,/hosted-app-lane Tests run:/);
 assert.match(r.stderr,/incomplete cleanup/);
});
test('publishedUnknownCleanupRejectsCompletedHostedAssertion',()=>{
 const r=hostedNativeHarness(false,true,false,false,{MADO_HEAVY_FAULT_QUERY:'1'});
 assert.equal(r.status,70,r.stderr);
 assert.match(r.stderr,/unknown cleanup: process query failed/);
 assert.match(r.stderr,/status-channel: incomplete, stale or contradictory cleanup status/);
 assertInvalidRed(r,/hosted-app-lane Tests run:/);
});
test('hostedExecutionTimeoutHasNoValidRed',()=>{
 const r=hostedNativeHarness(false,true,false,false,{HOST_HANG:'1',MADO_HEAVY_LOCK_EXEC_SECS:'10'});
 assert.equal(r.status,70,r.stderr);
 assert.match(r.stderr,/execution timeout/);
 assert.match(r.stderr,/status-channel: incomplete, stale or contradictory cleanup status/);
 assertInvalidRed(r,/hosted-app-lane Tests run:/);
 assertPublishedGone(r.pidPath);
});
test('hostedCancellationHasNoValidRed',()=>{
 const r=hostedNativeHarness(false,true,false,false,{HOST_CANCEL:'1'});
 assert.equal(r.status,70,r.stderr);
 assert.match(r.stderr,/status-channel: invalid supervisor exit/);
 assertInvalidRed(r,/hosted-app-lane Tests run:/);
 assertPublishedGone(r.pidPath);
});
test('hosted local derived-data override selects the available outside-Documents build',()=>{
 const directory=mkdtempSync(path.join(tmpdir(),'i393-dd-'));temporaryDirectories.add(directory);
 const available=path.join(directory,'dd');const selected=['hostProof()'];let launched=false;
 const spawn=(command,args)=>{
  if(args.includes('xcodebuild')) {
   launched=args[args.indexOf('-derivedDataPath')+1]===available;
   return {status:launched?0:65,stdout:launched?'** TEST EXECUTE SUCCEEDED **\n':'build not available at selected derived-data path'};
  }
  return result(JSON.stringify(args.includes('summary')
   ? {totalTestCount:1,passedTests:1,failedTests:0,skippedTests:0}
   : {testNodes:[{nodeType:'Test Case',nodeIdentifier:'hostProof()',result:'Passed'}]}));
 };
 let stdout='',stderr='';
 const r=runHostedAppLane({spawn,selected,env:{MADO_APP_DERIVED_DATA_PATH:available},stdout:s=>stdout+=s,stderr:s=>stderr+=s,evidencePath:path.join(directory,'attempt.log')});
 assert.equal(r.status,0,stderr);assert.equal(r.count,1);assert.equal(launched,true);
 assert.match(stdout,/hosted-app-lane Tests run: 1, Failures: 0/);
});

test('hosted attempt persists native process outcome even when result parsing fails',()=>{
 const directory=mkdtempSync(path.join(tmpdir(),'i393-process-'));temporaryDirectories.add(directory);
 const r=runHostedAppLane({env:{},selected:['hostProof()'],evidencePath:path.join(directory,'attempt.log'),stdout:()=>{},stderr:()=>{},
  spawn:(_command,args)=>args.includes('xcodebuild')?{status:0,signal:null,stdout:'** TEST EXECUTE SUCCEEDED **\n'}:{status:1,stdout:''}});
 assert.equal(r.status,70);assert.equal(r.reliable,false);
 const metadata=path.join(path.dirname(r.resultPath),'process.json');
 assert.equal(existsSync(metadata),true,'native process outcome must survive an unrecognized or missing result artifact');
 const record=JSON.parse(readFileSync(metadata,'utf8'));
 assert.equal(record.status,0);assert.equal(record.signal,null);assert.deepEqual(record.selected,['hostProof()']);
 assert.equal(record.derivedDataPath,'.build/dd-ci');assert.equal(record.resultPath,r.resultPath);
});

test('combined App lane emits one unambiguous generic completion summary',()=>{
 const h=combinedHarness();assert.equal(h.status,0,h.stderr);
 assert.equal((h.stdout.match(/Tests run: \d+, Failures:/g)??[]).length,1);
 assert.match(h.stdout,/Tests run: 11, Failures: 0/);
});

const i393ActualProcess=JSON.parse(readFileSync(new URL('./fixtures/i393-hosted/process.json',import.meta.url),'utf8'));
const i393ActualSummary=JSON.parse(readFileSync(new URL('./fixtures/i393-hosted/summary.json',import.meta.url),'utf8'));
const i393ActualTests=JSON.parse(readFileSync(new URL('./fixtures/i393-hosted/tests.json',import.meta.url),'utf8'));
const i1060ActualProcess=JSON.parse(readFileSync(new URL('./fixtures/i1060-hosted/process.json',import.meta.url),'utf8'));
const i1060ActualSummary=JSON.parse(readFileSync(new URL('./fixtures/i1060-hosted/summary.json',import.meta.url),'utf8'));
const i1060ActualTests=JSON.parse(readFileSync(new URL('./fixtures/i1060-hosted/tests.json',import.meta.url),'utf8'));
test('i1060 actual eight-function hosted result matches the production manifest',()=>{
 const r=parseHostedResult(i1060ActualProcess,i1060ActualSummary,i1060ActualTests,hostedTestNames);
 assert.equal(r.status,0);
 assert.equal(r.reliable,true);
 assert.equal(r.count,8);
 assert.equal(r.caseCount,13);
 assert.ok(hostedTestNames.includes('issue1060HostedMinimumFeedbackUsesCompiledLocaleAndVisibleText()'));
});
function i1060ActualFixture() {
 return {run:structuredClone(i1060ActualProcess),summary:structuredClone(i1060ActualSummary),
  tree:structuredClone(i1060ActualTests)};
}
function i1060ActualCases(f) {return f.tree.testNodes[0].children[0].children;}
for(const [label,corrupt] of [
 ['missing new identity',f=>i1060ActualCases(f).splice(1,1)],
 ['missing old identity',f=>i1060ActualCases(f).splice(0,1)],
 ['unexpected identity',f=>i1060ActualCases(f)[1].nodeIdentifier='unexpectedHostedCase()'],
 ['skipped case',f=>i1060ActualCases(f)[1].result='Skipped'],
 ['summary function total mismatch',f=>f.summary.totalTestCount=7],
 ['device case total mismatch',f=>f.summary.devicesAndConfigurations[0].passedTests=12],
 ['missing completion marker',f=>f.run.stdout=''],
]) test(`i1060 actual hosted ${label} fails closed`,()=>{
 const f=i1060ActualFixture();corrupt(f);
 const r=parseHostedResult(f.run,f.summary,f.tree,hostedTestNames);
 assert.equal(r.status,70);assert.equal(r.reliable,false);assert.equal(r.count,0);
});
for(const [label,change] of [
 ['function',f=>{i1060ActualCases(f)[1].result='Failed';f.summary.devicesAndConfigurations[0].passedTests=12;
   f.summary.devicesAndConfigurations[0].failedTests=1;}],
 ['argument',f=>{const drag=i1060ActualCases(f)[2];drag.result='Failed';drag.children[1].result='Failed';
   f.summary.devicesAndConfigurations[0].passedTests=12;f.summary.devicesAndConfigurations[0].failedTests=1;}],
]) test(`i1060 actual hosted failed ${label} remains a completed failure`,()=>{
 const f=i1060ActualFixture();change(f);f.run.status=65;f.run.stdout='** TEST EXECUTE FAILED **\n';
 f.tree.testNodes[0].result='Failed';f.tree.testNodes[0].children[0].result='Failed';
 f.summary.result='Failed';f.summary.passedTests=7;f.summary.failedTests=1;
 f.summary.testFailures=[{testName:label==='function'?i1060ActualCases(f)[1].name:i1060ActualCases(f)[2].name}];
 const r=parseHostedResult(f.run,f.summary,f.tree,hostedTestNames);
 assert.equal(r.status,1);assert.equal(r.reliable,true);assert.equal(r.count,8);
 assert.equal(r.caseCount,13);assert.equal(r.failed,1);assert.equal(r.caseFailed,1);
});
function i393ActualFixture() {
 return {run:{...structuredClone(i393ActualProcess),stdout:'** TEST EXECUTE SUCCEEDED **\n',stderr:''},
  summary:structuredClone(i393ActualSummary),tree:structuredClone(i393ActualTests)};
}
function i393ActualCases(f) {return f.tree.testNodes[0].children[0].children;}
test('actual CI hosted artifact reports seven functions and twelve distinct executions',()=>{
 const f=i393ActualFixture();const r=parseHostedResult(f.run,f.summary,f.tree,i393ActualProcess.selected);
 assert.equal(r.status,0);assert.equal(r.reliable,true);assert.equal(r.count,7);assert.equal(r.caseCount,12);
 assert.equal(r.failed,0);assert.equal(r.caseFailed,0);
});
for(const [name,corrupt] of [
 ['missing drag argument',f=>{i393ActualCases(f)[1].children.pop();f.summary.devicesAndConfigurations[0].passedTests=11;}],
 ['all drag arguments missing',f=>{delete i393ActualCases(f)[1].children;f.summary.devicesAndConfigurations[0].passedTests=10;}],
 ['duplicate drag argument',f=>i393ActualCases(f)[1].children[2].name='1'],
 ['foreign drag argument',f=>i393ActualCases(f)[1].children[2].name='3'],
 ['foreign non-canvas argument',f=>i393ActualCases(f)[2].children[0].name='"foreign"'],
 ['parameter parent contradicts passing children',f=>i393ActualCases(f)[1].result='Failed'],
 ['device totals contradict executions',f=>f.summary.devicesAndConfigurations[0].passedTests=11],
 ['function totals contradict test identities',f=>{f.summary.totalTestCount=12;f.summary.passedTests=12;}],
 ['duplicate configuration',f=>f.summary.devicesAndConfigurations.push(structuredClone(f.summary.devicesAndConfigurations[0]))],
 ['plan result contradicts descendants',f=>f.tree.testNodes[0].result='Failed'],
 ['summary result contradicts descendants',f=>f.summary.result='Failed'],
]) test(`actual hosted evidence corruption ${name} fails closed`,()=>{
 const f=i393ActualFixture();corrupt(f);const r=parseHostedResult(f.run,f.summary,f.tree,i393ActualProcess.selected);
 assert.equal(r.status,70);assert.equal(r.reliable,false);assert.equal(r.count,0);
});
test('actual hosted parameter failure preserves function and execution counts separately',()=>{
 const f=i393ActualFixture();f.run.status=65;f.run.stdout='** TEST EXECUTE FAILED **\n';
 const drag=i393ActualCases(f)[1];drag.result='Failed';drag.children[1].result='Failed';
 f.tree.testNodes[0].result='Failed';f.tree.testNodes[0].children[0].result='Failed';
 f.summary.result='Failed';f.summary.passedTests=6;f.summary.failedTests=1;
 f.summary.devicesAndConfigurations[0].passedTests=11;f.summary.devicesAndConfigurations[0].failedTests=1;
 f.summary.testFailures=[{testName:drag.name,targetName:'MadoHostedFocusTests',failureText:'assertion failed'}];
 const r=parseHostedResult(f.run,f.summary,f.tree,i393ActualProcess.selected);
 assert.equal(r.status,1);assert.equal(r.count,7);assert.equal(r.caseCount,12);assert.equal(r.failed,1);assert.equal(r.caseFailed,1);
 assert.deepEqual(r.failureNames,[drag.name]);
});

// User approved real-format fixture correction (Report-Task i393-20261110-e).
// Subsets preserve xcresult's function/argument levels independently of parser code.
function i393ProtocolSubset(names,failed) {
 const tree=structuredClone(i1060ActualTests);
 const summary=structuredClone(i1060ActualSummary);
 const rows=tree.testNodes[0].children[0].children.filter(row=>names.includes(row.nodeIdentifier));
 let cases=0,failedCases=0;
 for(const row of rows) {
  const isFailed=failed&&row.nodeIdentifier===names[0];row.result=isFailed?'Failed':'Passed';
  if(row.children) for(const child of row.children) {child.result=row.result;cases++;if(isFailed)failedCases++;}
  else {cases++;if(isFailed)failedCases++;}
 }
 tree.testNodes[0].children[0].children=rows;
 tree.testNodes[0].result=tree.testNodes[0].children[0].result=failed?'Failed':'Passed';
 summary.totalTestCount=names.length;summary.failedTests=failed?1:0;summary.passedTests=names.length-summary.failedTests;
 summary.result=failed?'Failed':'Passed';
 summary.devicesAndConfigurations[0].failedTests=failedCases;summary.devicesAndConfigurations[0].passedTests=cases-failedCases;
 summary.testFailures=failed?[{testName:names[0],targetName:'MadoHostedFocusTests',failureText:'assertion failed'}]:[];
 const parameters=rows.filter(row=>row.children?.length);
 summary.statistics=parameters.length?[{title:`${parameters.length} tests ran with dynamic parameters`,subtitle:`${parameters.reduce((sum,row)=>sum+row.children.length,0)} test runs`}]:[];
 return {summary,tree};
}

test('actual hosted null device record returns an unreliable result without throwing',()=>{
 const f=i393ActualFixture();f.summary.devicesAndConfigurations=[null];let r;
 assert.doesNotThrow(()=>{r=parseHostedResult(f.run,f.summary,f.tree,i393ActualProcess.selected);});
 assert.equal(r.status,70);assert.equal(r.reliable,false);assert.equal(r.count,0);
});
for (const [label, contents, diagnostic] of [
 ['invalid JSON', '{', /JSON|Expected/],
 ['non-array JSON', 'null', /quarantine must be an array/],
 ['invalid entry', '[{"id":"bad"}]', /quarantine id/],
]) test('combined lane rejects '+label+' quarantine before filtered native discovery',()=>{
 const dir=mkdtempSync(path.join(tmpdir(),'i393-quarantine-order-'));temporaryDirectories.add(dir);
 const quarantinePath=path.join(dir,'quarantine.json'),destination=path.join(dir,'result.json');
 writeFileSync(quarantinePath,contents);
 writeFileSync(destination,JSON.stringify({version:1,runId:'stale',complete:true,status:0}));
 let nativeCalls=0,stdout='',stderr='';
 const status=runCompleteAppLane({quarantinePath,
  env:{MADO_APP_FILTER:'issue521',MADO_APP_RESULT_PATH:destination,MADO_APP_RESULT_ID:'current'},
  spawn:()=>{nativeCalls++;return result('');},stdout:s=>stdout+=s,stderr:s=>stderr+=s});
 assert.equal(status,70);assert.equal(nativeCalls,0);
 assert.match(stderr,diagnostic);assert.doesNotMatch(stdout,/Tests run:/);
 const record=JSON.parse(readFileSync(destination,'utf8'));
 assert.equal(record.runId,'current');assert.equal(record.status,70);assert.equal(record.attempts,0);
 assert.equal(record.complete,true);assert.deepEqual(record.groups,{});
});
test('configured App RED setup supplies both groups needed by the combined native command',async()=>{
 const config=JSON.parse(readFileSync(new URL('../../.claude/tdd-guardian/config.json',import.meta.url),'utf8'));
 // #916: the build moved from the plugin setupCommand into scripts/tdd/app-red-lane.mjs (the lane command).
 assert.equal(config.lanes.find(lane=>lane.name==='app-red').command,'node scripts/tdd/app-red-lane.mjs');
 const setup=(await import('./app-red-lane.mjs')).buildArgs({}).join(' ');
 const only=[...setup.matchAll(/-only-testing:([^\s]+)/g)].map(match=>match[1]);
 const hasHosted=only.length===0||only.includes('MadoHostedFocusTests');
 const dir=mkdtempSync(path.join(tmpdir(),'i393-red-setup-'));temporaryDirectories.add(dir);
 const quarantinePath=path.join(dir,'quarantine.json');writeFileSync(quarantinePath,'[]');
 let output='';
 const status=runCompleteAppLane({quarantinePath,env:{MADO_APP_LANE_NO_RETRY:'1'},stdout:s=>output+=s,stderr:()=>{},
  spawn:(_command,args)=>{
   if(args.includes('xctest'))return result(baseline);
   if(args.includes('xcodebuild'))return hasHosted?result('** TEST EXECUTE SUCCEEDED **\n'):{status:65,stdout:'hosted test bundle unavailable'};
   if(args.includes('xcresulttool'))return hasHosted?result(JSON.stringify(args.includes('summary')?i393ProtocolSubset(hostedTestNames).summary:i393ProtocolSubset(hostedTestNames).tree)):{status:1,stdout:''};
   return result('');
  }});
 assert.equal(status,0);assert.match(output,/Tests run: 11, Failures: 0/);
});

// R3: completed assertion failures retain ownership of the remaining selected group.
function r3CompletedGroups({retainedStatus=0,hostedStatus=0,retainedOutput,filter}={}) {
 const directory=mkdtempSync(path.join(tmpdir(),'i393-r3-groups-'));temporaryDirectories.add(directory);
 const quarantinePath=path.join(directory,'quarantine.json');writeFileSync(quarantinePath,'[]');
 const destination=path.join(directory,'result.json'),evidencePath=path.join(directory,'attempt.log');
 let expression;try{expression=filter?new RegExp(filter):null;}catch{}
 const selectedNames=filter?hostedTestNames.filter(name=>expression?.test('MadoHostedFocusTests.'+name)):hostedTestNames;
 const transcript=[];let stdout='',stderr='';
 const retained=retainedOutput??readFileSync(new URL(`./fixtures/swift-${retainedStatus===1?'fail':'pass'}.txt`,import.meta.url),'utf8');
 const status=runCompleteAppLane({quarantinePath,evidencePath,
  env:{MADO_APP_LANE_NO_RETRY:'1',MADO_APP_RESULT_ID:'r3-current',MADO_APP_RESULT_PATH:destination,...(filter?{MADO_APP_FILTER:filter}:{})},
  stdout:s=>stdout+=s,stderr:s=>stderr+=s,
  spawn:(command,args)=>{
   if(command==='xcrun'&&args[0]==='--show-sdk-platform-path')return result('/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform\n');
   if(args.includes('swiftc'))return result('');
   if(args.includes('xctest')){transcript.push('unhosted');return {...result(retained),status:retainedStatus===70?1:retainedStatus};}
   if(args.includes('xcodebuild')){transcript.push('hosted');return {status:hostedStatus===0?0:65,stdout:hostedStatus===0?'** TEST EXECUTE SUCCEEDED **\n':'** TEST EXECUTE FAILED **\n'};}
   if(args.includes('xcresulttool'))return hostedStatus===70?{status:1,stdout:''}:result(JSON.stringify(args.includes('summary')?
    i393ProtocolSubset(selectedNames,hostedStatus===1).summary:i393ProtocolSubset(selectedNames,hostedStatus===1).tree));
   return result(inventory);
  }});
 return {status,transcript,stdout,stderr,record:JSON.parse(readFileSync(destination,'utf8')),evidence:existsSync(evidencePath)?readFileSync(evidencePath,'utf8'):null};
}
for(const retainedStatus of [0,1])for(const hostedStatus of [0,1])test(`R3 completed retained ${retainedStatus} and hosted ${hostedStatus} conserve both outcomes`,()=>{
 const h=r3CompletedGroups({retainedStatus,hostedStatus}),failures=retainedStatus+hostedStatus;
 assert.equal(h.status,failures?1:0,h.stderr);assert.deepEqual(h.transcript,['unhosted','hosted']);
 assert.deepEqual(h.record.groups,{unhosted:retainedStatus,hosted:hostedStatus});assert.equal(h.record.complete,true);
 assert.equal(h.record.status,h.status);assert.equal(h.record.attempts,1);assert.equal(h.record.retryEnabled,false);
 assert.match(h.stdout,new RegExp(`Tests run: 11, Failures: ${failures}, Errors: 0, Skipped: 1`));
 assert.equal((h.stdout.match(/^Tests run:/gm)??[]).length,1);
 if(retainedStatus===1){assert.match(h.stdout,/failing\(\) failed/);assert.match(h.stdout,/Expectation failed: 1 == 0/);}
 if(hostedStatus===1)assert.ok((h.stdout+h.stderr).includes(hostedTestNames[0]),'hosted failing function survives alongside prior retained failure');
});
for(const retainedStatus of [0,1])test(`R3 hosted environment failure outranks completed retained ${retainedStatus}`,()=>{
 const h=r3CompletedGroups({retainedStatus,hostedStatus:70});
 assert.equal(h.status,70);assert.deepEqual(h.transcript,['unhosted','hosted']);assert.deepEqual(h.record.groups,{unhosted:retainedStatus,hosted:70});
 assert.equal(h.record.status,70);assert.equal(h.record.complete,true);assert.doesNotMatch(h.stdout,/^Tests run:/m);
 if(retainedStatus===1)assert.match(h.stdout,/Expectation failed: 1 == 0/);
});
for(const [name,retainedOutput] of [
 ['incomplete','◇ Test run started.\n◇ Test pending() started.\n'],
 ['crash','error: Process exited with signal 11\n'],
 ['zero',"Test Suite 'All tests' started at now.\nTest Suite 'All tests' passed at now.\nExecuted 0 tests, with 0 failures (0 unexpected) in 0.001 seconds\n◇ Test run started.\n✔ Test run with 0 tests in 0 suites passed after 0.001 seconds.\n"],
])test(`R3 retained ${name} environment failure never starts hosted`,()=>{
 const h=r3CompletedGroups({retainedStatus:70,retainedOutput});assert.equal(h.status,70);
 assert.deepEqual(h.transcript,['unhosted']);assert.deepEqual(h.record.groups,{unhosted:70});assert.equal(h.record.complete,true);
 assert.doesNotMatch(h.stdout,/^Tests run:/m);
});
test('R3 hosted-only filter runs exactly its selected parameterized function',()=>{
 const h=r3CompletedGroups({filter:'issue521'});assert.equal(h.status,0,h.stderr);assert.deepEqual(h.transcript,['hosted']);
 assert.deepEqual(h.record.groups,{hosted:0});assert.match(h.stdout,/Tests run: 1, Failures: 0, Errors: 0, Skipped: 0/);
});
test('R3 invalid and unmatched selection cannot claim either group completed',()=>{
 for(const filter of ['[','no-such-i393-function']){
  const h=r3CompletedGroups({filter});assert.notEqual(h.status,0);assert.deepEqual(h.transcript,[]);
  assert.deepEqual(h.record.groups,{});assert.equal(h.record.complete,true);assert.doesNotMatch(h.stdout,/^Tests run:/m);
 }
});
test('R3 retained-only filter preserves exact selected execution without a hosted launch',()=>{
 const h=r3CompletedGroups({filter:'Probe',retainedOutput:baseline});assert.equal(h.status,0,h.stderr);
 assert.deepEqual(h.transcript,['unhosted']);assert.deepEqual(h.record.groups,{unhosted:0});
 assert.match(h.stdout,/Tests run: 7, Failures: 0, Errors: 0, Skipped: 0/);
});

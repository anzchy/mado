import { knownFlaky } from '../ci/known-flaky.mjs';
import test from 'node:test';
import { spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { fixtureEnv } from './fixture-env.mjs';
import { ids, inventory, quarantine, result, temporaryDirectories, harness, nativeCalls } from './app-lane.helpers.mjs';

// #1172: moved unchanged from app-lane.test.mjs (the family and its shared fixtures: app-lane.helpers.mjs).

// #195: filter at the public lane boundary, with real parser and fake native processes.
const filteredRoot = `Test Suite 'Selected tests' started at now.
Test Suite 'Selected tests' passed at now.
 Executed 0 tests, with 0 failures (0 unexpected) in 0.001 seconds
`;
const swiftOutput = names => filteredRoot + '◇ Test run started.\n' + names.map(name =>
 `◇ Test ${name}() started.\n✔ Test ${name}() passed after 0.001 seconds.\n`).join('') +
 `✔ Test run with ${names.length} tests in 0 suites passed after 0.001 seconds.\n`;
const oneSwift = swiftOutput(['swiftKeep']);
const twoSwift = swiftOutput(['swiftKeep','swiftSkipSibling']);
const filterOptions = (filter, output = oneSwift) => ({env:{MADO_APP_FILTER:filter,MADO_APP_LANE_NO_RETRY:'1'},run:()=>result(output)});

const permissionCases = [
 ['issue683Round2RealSCWindowsReachTheRealFilterInitializer', 'Screen Recording is not granted to the test host, so SCShareableContent has no real SCWindow objects'],
 ['issue683Round2CapturePNGBuildsItsFilterThroughTheFactory', 'Screen Recording is not granted to the test host, so capturePNG cannot reach ScreenCaptureKit'],
];
function retainedPermissionRun(changes = {}) {
 const rows = [...permissionCases, ...(changes.extra ? [['unexpectedSkip', 'Screen Recording is not granted to the test host']] : [])];
 const ids = ['passing', ...rows.map(row => row[0])].map(name => `MadoAppTests.${name}()`);
 const inventory = `APP_LANE_INVENTORY_BEGIN\n${ids.join('\n')}\nAPP_LANE_INVENTORY_END\n`;
 const terminals = rows.map(([name, reason], index) => `➜ Test ${name}() skipped: "${changes.reason && index === 1 ? 'different reason' : reason}"\n`).join('');
 const failure = changes.failure ? '✘ Test passing() recorded an issue at Probe.swift:1:1: Expectation failed\n✘ Test passing() failed after 0.001 seconds with 1 issue.\n' : '✔ Test passing() passed after 0.001 seconds.\n';
 const output = filteredRoot + '◇ Test run started.\n◇ Test passing() started.\n' + failure + (changes.missing ? terminals.split('\n')[0] + '\n' : terminals) +
  `${changes.failure ? '✘' : '✔'} Test run with ${1 + rows.length - (changes.missing ? 1 : 0)} tests in 0 suites ${changes.failure ? 'failed' : 'passed'} after 0.001 seconds${changes.failure ? ' with 1 issue.' : '.'}\n`;
 return harness([], {env:{MADO_APP_LANE_NO_RETRY:'1'}, argv:[changes.filter ?? '^MadoAppTests\\.'], discovery:result(inventory),
  run:()=>({...result(output),status:changes.failure ? 1 : 0})});
}
test('1044 retained group reports the exact two permission skips as a completed distinct result',()=>{
 const h=retainedPermissionRun();
 assert.equal(h.status,0,h.stderr); assert.match(h.stdout,/^skipped-permission=2$/m);
 assert.match(h.stdout,/^Tests run: 3, Failures: 0, Errors: 0, Skipped: 2$/m);
});
for (const change of [{extra:true},{reason:true},{missing:true},{failure:true},{filter:'MadoAppTests'}])
 test(`1044 retained permission exception fails closed for ${JSON.stringify(change)}`,()=>{
  const h=retainedPermissionRun(change);
  assert.notEqual(h.status,0); assert.doesNotMatch(h.stdout,/^skipped-permission=2$/m);
 });

test('filter inherited from env runs one exact Swift identity and prints filter before counts',()=>{
 const h=harness([],filterOptions('swiftKeep'));
 assert.equal(h.status,0,h.stderr);
 assert.deepEqual(nativeCalls(h)[0].args,['xcrun','xctest','-XCTest','Probe.swiftKeep()','.build/dd-ci/Build/Products/Debug/MadoAppTests.xctest']);
 assert.match(h.stdout,/app-lane filter=swiftKeep\nTests run: 1, Failures: 0, Errors: 0, Skipped: 0/);
});
test('positional filter overrides env without interpreting shell-like filter text',()=>{
 const h=harness([],{...filterOptions('swiftSkip'),argv:['swiftKeep']});
 assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/app-lane filter=swiftKeep\nTests run: 1/);
 assert.equal(nativeCalls(h)[0].args[3],'Probe.swiftKeep()');
 const literal=harness([],filterOptions('swiftKeep|\nabsent;$(false)'));
 assert.equal(literal.status,0,literal.stderr);
 assert.match(literal.stdout,/app-lane filter=swiftKeep\|\\nabsent;\$\(false\)\nTests run: 1/);
});
test('narrowing a filter rejects the formerly valid broader execution set',()=>{
 const broad=harness([],filterOptions('swiftKeep|swiftSkipSibling',twoSwift));
 assert.equal(broad.status,0,broad.stderr);assert.match(broad.stdout,/Tests run: 2, Failures: 0/);
 assert.equal(nativeCalls(broad)[0].args[3],'Probe.swiftKeep(),Probe.swiftSkipSibling()');
 const narrow=harness([],filterOptions('swiftKeep',twoSwift));
 assert.equal(narrow.status,70);assert.doesNotMatch(narrow.stdout,/Tests run:/);
 const exact=harness([],filterOptions('swiftKeep',oneSwift));assert.equal(exact.status,0,exact.stderr);
});
for (const [label,options] of [
 ['blank argument',{argv:[' ']}],['blank env',filterOptions(' ')],
 ['extra arguments',{argv:['swiftKeep','swiftSkip']}],['invalid regex',filterOptions('[')],
]) test(`filter ${label} is usage failure before processes`,()=>{
 const h=harness([],options);assert.equal(h.status,64);assert.equal(h.calls.length,0);
 assert.match(h.stderr,/filter|usage/);assert.doesNotMatch(h.stdout,/Tests run:/);
});
test('zero matching filter and fully quarantined match fail without running bundle',()=>{
 for(const [entries,filter] of [[[],'absentTest'],[quarantine,'swiftSkip$|swiftSkip\\(\\)$']]) {
  const h=harness(entries,filterOptions(filter));assert.equal(h.status,70);
  assert.equal(nativeCalls(h).length,0);assert.match(h.stderr,/no.*match|zero.*match/i);assert.doesNotMatch(h.stdout,/Tests run:/);
 }
});
test('filter intersects quarantine rather than reintroducing excluded tests',()=>{
 const h=harness(quarantine,filterOptions('swiftKeep|swiftSkip',twoSwift));
 assert.equal(h.status,0,h.stderr);assert.equal(nativeCalls(h)[0].args[3],'Probe.swiftKeep(),Probe.swiftSkipSibling()');
 assert.match(h.stdout,/quarantine skip=Probe.swiftSkip\(\) issue=#425/);assert.match(h.stdout,/Tests run: 2, Failures: 0/);
});
const oneXCTest = `Test Suite 'Selected tests' started at now.
Test Suite 'ProbeTests' started at now.
Test Case '-[Probe.ProbeTests testKeep]' started.
Test Case '-[Probe.ProbeTests testKeep]' passed (0.001 seconds).
Test Suite 'ProbeTests' passed at now.
 Executed 1 test, with 0 failures (0 unexpected) in 0.001 seconds
Test Suite 'Selected tests' passed at now.
 Executed 1 test, with 0 failures (0 unexpected) in 0.001 seconds
`;
test('XCTest-only filter accepts a completed zero Swift root and counts the XCTest',()=>{
 const h=harness([],filterOptions('ProbeTests/testKeep',oneXCTest+swiftOutput([]).slice(filteredRoot.length)));
 assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/Tests run: 1, Failures: 0/);
 assert.equal(nativeCalls(h)[0].args[3],'ProbeTests/testKeep');
});
test('mixed filter counts both selected frameworks',()=>{
 const h=harness([],filterOptions('ProbeTests/testKeep|swiftKeep',oneXCTest+oneSwift.slice(filteredRoot.length)));
 assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/Tests run: 2, Failures: 0/);
 assert.equal(nativeCalls(h)[0].args[3],'ProbeTests/testKeep,Probe.swiftKeep()');
});
for(const [label,run] of [
 ['zero execution',result(swiftOutput([]))],
 ['missing terminal',result(oneSwift.replace('✔ Test swiftKeep() passed after 0.001 seconds.\n',''))],
 ['missing XCTest root',result(oneSwift.replace("Test Suite 'Selected tests' passed at now.\n",''))],
 ['missing Swift root',result(oneSwift.replace('✔ Test run with 1 tests in 0 suites passed after 0.001 seconds.\n',''))],
 ['signal',{...result(oneSwift),status:null,signal:'SIGTERM'}],
 ['status mismatch',{...result(oneSwift),status:1}],
 ['unselected identity',result(swiftOutput(['swiftSkip']))],
]) test(`filtered ${label} returns 70 without counts`,()=>{
 const h=harness([],{...filterOptions('swiftKeep'),run:()=>run});
 assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:/);assert.equal(nativeCalls(h).length,1);
});
test('filtered assertion RED returns one failure and preserves the native output',()=>{
 const failing=oneSwift.replace('✔ Test swiftKeep() passed after 0.001 seconds.',
  '✘ Test swiftKeep() recorded an issue at Probe.swift:1:1: Expectation failed\n✘ Test swiftKeep() failed after 0.001 seconds with 1 issue.')
  .replace('✔ Test run with 1 tests in 0 suites passed after 0.001 seconds.','✘ Test run with 1 tests in 0 suites failed after 0.001 seconds with 1 issue.');
 const h=harness([],{...filterOptions('swiftKeep'),run:()=>({...result(failing),status:1})});
 assert.equal(h.status,1,h.stderr);assert.match(h.stdout,/app-lane filter=swiftKeep\nTests run: 1, Failures: 1, Errors: 0, Skipped: 0/);
 assert.equal(nativeCalls(h).length,1);assert.equal(readFileSync(path.join(h.dir,'evidence.log'),'utf8'),failing+'\n');
});
test('absent filter keeps full bundle output without filter diagnostics',()=>{
 const h=harness();assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/Tests run: 3, Failures: 0/);
 assert.doesNotMatch(h.stdout,/app-lane filter=/);assert.deepEqual(nativeCalls(h)[0].args,['xcrun','xctest','.build/dd-ci/Build/Products/Debug/MadoAppTests.xctest']);
});
test('CLI forwards positional arguments and inherited filter into validation',()=>{
 const dir=mkdtempSync(path.join(tmpdir(),'i195-cli-'));temporaryDirectories.add(dir);
 writeFileSync(path.join(dir,'xcrun'),'#!/bin/sh\nexit 0\n',{mode:0o755});
 for(const [argv,env] of [[[' '],{}],[['keep','extra'],{}],[[],{MADO_APP_FILTER:' '}]]) {
  const run=spawnSync(process.execPath,[fileURLToPath(new URL('./app-lane.mjs',import.meta.url)),...argv],{
   encoding:'utf8',env:{...fixtureEnv(),PATH:dir+path.delimiter+process.env.PATH,MADO_APP_FILTER:undefined,...env},timeout:10000,
  });
  assert.equal(run.status,64,run.stderr);assert.match(run.stderr,/filter|usage/);assert.doesNotMatch(run.stdout,/Tests run:/);
 }
});

for (const started of [true, false]) {
 test(`filtered Swift all-skipped selection with start=${started} fails closed`,()=>{
  const skipped=oneSwift.replace('✔ Test swiftKeep() passed after 0.001 seconds.', '➜ Test swiftKeep() skipped: disabled');
  const output=started ? skipped : skipped.replace('◇ Test swiftKeep() started.\n','');
  const h=harness([],filterOptions('swiftKeep',output));
  assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:|retrying once/);assert.equal(nativeCalls(h).length,1);
 });
 test(`filtered XCTest all-skipped selection with start=${started} fails closed`,()=>{
  const skipped=oneXCTest.replace("passed (0.001 seconds).", "skipped (0.001 seconds).")
   .replaceAll('with 0 failures', 'with 1 test skipped and 0 failures');
  const output=(started ? skipped : skipped.replace("Test Case '-[Probe.ProbeTests testKeep]' started.\n",''))+swiftOutput([]).slice(filteredRoot.length);
  const h=harness([],filterOptions('ProbeTests/testKeep',output));
  assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:|retrying once/);assert.equal(nativeCalls(h).length,1);
 });
}
test('filtered mixed pass and skip cannot hide a skipped selection',()=>{
 for(const [filter,output] of [
  ['swiftKeep|swiftSkipSibling',twoSwift.replace('✔ Test swiftKeep() passed after 0.001 seconds.','➜ Test swiftKeep() skipped: disabled')],
  ['ProbeTests/testKeep|swiftKeep',oneXCTest.replace('passed (0.001 seconds).','skipped (0.001 seconds).').replaceAll('with 0 failures','with 1 test skipped and 0 failures')+oneSwift.slice(filteredRoot.length)],
 ]) {
  const h=harness([],filterOptions(filter,output));
  assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:|retrying once/);
 }
});
test('filtered XCTest-only missing case fails closed despite completed zero Swift root',()=>{
 const h=harness([],filterOptions('ProbeTests/testKeep',swiftOutput([])));
 assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:|retrying once/);
});
test('filtered XCTest-only failing case returns assertion failure with counts',()=>{
 const output=oneXCTest.replace('passed (0.001 seconds).','failed (0.001 seconds).')
  .replaceAll('passed at now.','failed at now.').replaceAll('with 0 failures','with 1 failure')+swiftOutput([]).slice(filteredRoot.length);
 const h=harness([],{...filterOptions('ProbeTests/testKeep'),run:()=>({...result(output),status:1})});
 assert.equal(h.status,1,h.stderr);assert.match(h.stdout,/Tests run: 1, Failures: 1, Errors: 0, Skipped: 0/);
 assert.doesNotMatch(h.stdout,/retrying once/);assert.equal(nativeCalls(h).length,1);
});
test('inherited filter warns on stderr with full-run unset guidance only when used',()=>{
 const inherited=harness([],filterOptions('swiftKeep'));
 assert.equal(inherited.status,0);assert.match(inherited.stderr,/MADO_APP_FILTER.*unset MADO_APP_FILTER/);
 for(const h of [harness(),harness([],{...filterOptions('swiftSkip'),argv:['swiftKeep']})]) {
  assert.equal(h.status,0,h.stderr);assert.doesNotMatch(h.stderr,/MADO_APP_FILTER/);
 }
});

test('filtered failure plus selected skip is environment failure without counts',()=>{
 const failedSwift=oneSwift.replace('✔ Test swiftKeep() passed after 0.001 seconds.',
  '✘ Test swiftKeep() recorded an issue at Probe.swift:1:1: Expectation failed\n✘ Test swiftKeep() failed after 0.001 seconds with 1 issue.')
  .replace('✔ Test run with 1 tests in 0 suites passed after 0.001 seconds.','✘ Test run with 1 tests in 0 suites failed after 0.001 seconds with 1 issue.');
 const swiftSkip=failedSwift.replace('✘ Test run with 1 tests', '➜ Test swiftSkipSibling() skipped: disabled\n✘ Test run with 2 tests');
 const xctSkip=oneXCTest.replace('passed (0.001 seconds).','skipped (0.001 seconds).').replaceAll('with 0 failures','with 1 test skipped and 0 failures')+failedSwift.slice(filteredRoot.length);
 for(const [filter,output] of [['swiftKeep|swiftSkipSibling',swiftSkip],['ProbeTests/testKeep|swiftKeep',xctSkip]]) {
  const h=harness([],{...filterOptions(filter),run:()=>({...result(output),status:1})});
  assert.equal(h.status,70);assert.doesNotMatch(h.stdout,/Tests run:|retrying once/);
 }
});


// #587 WI-1: validation uses the real quarantine file and rejects before discovery.
function i587Rejected(entries, diagnostic) {
 const h=harness(entries);
 assert.equal(h.status,70,h.stderr);
 assert.match(h.stderr,diagnostic);
 assert.equal(h.calls.length,0);
 assert.doesNotMatch(h.stdout,/quarantine skip=|Tests run:/);
 return h;
}
for(const owner of [undefined,null,7,'','  ']) test(`i587 quarantine rejects owner ${JSON.stringify(owner)}`,()=>{
 const entry={...quarantine[0],owner};
 if(owner===undefined)delete entry.owner;
 i587Rejected([entry,quarantine[1]],/quarantine.*owner.*nonblank/i);
});
for(const expires of [undefined,null,7,'','2026-1-01','2099-02-30','2099-02-29','2099-13-01','2099-01-00','2099-01-01T00:00:00Z']) test(`i587 quarantine rejects invalid calendar expiry ${JSON.stringify(expires)}`,()=>{
 const entry={...quarantine[0],expires};
 if(expires===undefined)delete entry.expires;
 const h=i587Rejected([entry,quarantine[1]],/quarantine.*expires.*ISO.*date/i);
 assert.doesNotMatch(h.stderr,/expired/i);
});
test('i587 valid future leap day is accepted',()=>{
 const h=harness(quarantine.map(entry=>({...entry,expires:'2096-02-29'})));
 assert.equal(h.status,0,h.stderr);assert.match(h.stdout,/Tests run: 5, Failures: 0/);
 assert.match(h.stdout,/quarantine skip=ProbeTests\/testSkip issue=#411/);
});
test('i587 expired metadata rejects atomically in either order',()=>{
 for(const patch of [{owner:undefined},{expires:'2000-01-01'}]) {
  const invalid={...quarantine[0],...patch};
  for(const entries of [[invalid,quarantine[1]],[quarantine[1],invalid]]) {
   i587Rejected(entries,patch.expires?/quarantine.*expired.*2000-01-01/i:/quarantine.*owner/i);
  }
 }
});
for(const issue of [0,-1,1.5,Number.MAX_SAFE_INTEGER+1,'454','TBD-12345','TBD-','TBD-0','TBD-xyz','anything',[],null]) test(`i587 quarantine rejects issue reference ${JSON.stringify(issue)}`,()=>{
 i587Rejected([{...quarantine[0],issue},quarantine[1]],/quarantine.*issue/i);
});
for(const issue of [411]) test(`i587 quarantine accepts tracking reference ${issue}`,()=>{
 const h=harness([{...quarantine[0],issue},quarantine[1]]);
 assert.equal(h.status,0,h.stderr);
 assert.ok(h.stdout.includes(`quarantine skip=ProbeTests/testSkip issue=#${issue}\n`));
 assert.match(h.stdout,/Tests run: 5, Failures: 0/);
});

// Run the same frozen-clock cases in real processes whose local days differ.
// No App process is launched: only the existing native-boundary fixture is used.
if(process.env.I587_TZ_PROBE==='1') test('i587 UTC expiry probe',(t)=>{
 t.mock.timers.enable({apis:['Date'],now:Date.parse('2026-11-08T00:01:00Z')});
 for(const instant of ['2026-11-08T00:01:00Z','2026-11-08T23:59:00Z']) {
  t.mock.timers.setTime(Date.parse(instant));
  const statuses=[];
  for(const expires of ['2026-11-07','2026-11-08','2026-11-09']) {
   const h=harness(quarantine.map(entry=>({...entry,expires})));
   statuses.push(h.status);
   if(expires==='2026-11-07') {
    assert.match(h.stderr,/expired.*2026-11-07/);assert.equal(h.calls.length,0);
    assert.doesNotMatch(h.stdout,/quarantine skip=|Tests run:/);
   } else {
    assert.match(h.stdout,/quarantine skip=ProbeTests\/testSkip issue=#411/);
    assert.match(h.stdout,/Tests run: 5, Failures: 0/);
   }
  }
  assert.deepEqual(statuses,[70,0,0],`${process.env.TZ} at ${instant}`);
 }
 t.mock.timers.setTime(Date.parse('2026-11-09T00:00:00Z'));
 i587Rejected(quarantine.map(entry=>({...entry,expires:'2026-11-08'})),/expired.*2026-11-08/);
});
test('i587 UTC expiry is independent of the process timezone',()=>{
 // This synchronous test starts a fresh runner, not an inherited test worker.
 // Keep the original recorded assertions; normalize only runner transport.
 const outerContext=process.env.NODE_TEST_CONTEXT;
 delete process.env.NODE_TEST_CONTEXT;
 try {
 for(const TZ of ['Pacific/Kiritimati','Etc/GMT+12']) {
  const r=spawnSync(process.execPath,['--test','--test-name-pattern','^i587 UTC expiry probe$',fileURLToPath(import.meta.url)],{
   encoding:'utf8',timeout:30000,env:{...fixtureEnv(),TZ,I587_TZ_PROBE:'1'},
  });
  assert.equal(r.status,0,`${TZ}\n${r.stdout}\n${r.stderr}`);
  assert.match(r.stdout,/i587 UTC expiry probe/);
 }
 } finally {
  if(outerContext===undefined)delete process.env.NODE_TEST_CONTEXT;
  else process.env.NODE_TEST_CONTEXT=outerContext;
 }
});


// #587 WI-3: clean runs expose the configured exceptions, without retrying.
for(const [label,entries,options] of [
 ['full empty quarantine',[],{}],['full populated quarantine',quarantine,{}],
 ['selected empty quarantine',[],filterOptions('swiftKeep')],
 ['selected populated quarantine',quarantine,filterOptions('swiftKeep')],
]) test(`i587 every-run exception roster: ${label}`,()=>{
 const h=harness(entries,options);
 assert.equal(h.status,0,h.stderr);assert.equal(nativeCalls(h).length,1);
 assert.doesNotMatch(h.stdout,/retrying once/);
 const lines=h.stdout.split('\n');
 assert.deepEqual(lines.filter(line=>line.startsWith('app-lane known-flaky test=')).sort(),
  knownFlaky.map(entry=>`app-lane known-flaky test=${entry.name} issue=#${entry.issue}`).sort());
 assert.deepEqual(lines.filter(line=>line.startsWith('app-lane quarantine skip=')).sort(),
  entries.map(entry=>`app-lane quarantine skip=${entry.id} issue=#${entry.issue}`).sort());
 assert.deepEqual(lines.filter(line=>line.startsWith('app-lane quarantine owner=')).sort(),
  entries.map(entry=>`app-lane quarantine owner=${entry.owner} expires=${entry.expires} id=${entry.id}`).sort());
});
test('i587 invalid quarantine cannot print a partly validated exception roster',()=>{
 const h=i587Rejected([quarantine[0],{...quarantine[1],owner:''}],/owner/);
 assert.equal(h.stdout,'');
});


// #587 fix2 M1 explicitly restores the positive-safe-integer issue contract.
test('i587 integer issue schema rejects invalid entries atomically in either order',()=>{
 for(const issue of ['TBD-12345','411',Number.MAX_SAFE_INTEGER+1]) {
  const invalid={...quarantine[0],issue};
  for(const entries of [[invalid,quarantine[1]],[quarantine[1],invalid]]) {
   const h=i587Rejected(entries,/quarantine.*issue/i);
   assert.equal(h.stdout,'');
  }
 }
});

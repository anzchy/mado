import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, readFileSync, readdirSync, rmSync, existsSync } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { createRequire } from 'node:module';
import { fixtureEnv } from './fixture-env.mjs';

const root = process.cwd();
const temp = mkdtempSync(path.join(os.tmpdir(), 'mado-swift-tests-'));
after(() => rmSync(temp, { recursive: true, force: true }));
// Only Swift itself is replaced: the real wrapper and heavy lock execute.
writeFileSync(path.join(temp, 'swift'), `#!${process.execPath}
const fs = require('node:fs');
fs.writeFileSync(process.env.ARGV_FILE, JSON.stringify({argv:process.argv.slice(2), held:process.env.MADO_HEAVY_LOCK_HELD}));
let text=fs.readFileSync(process.env.FIXTURE);
if(process.env.TRUNCATE_ROOT) text=Buffer.from(text.toString().split("Test Suite 'All tests' failed")[0]);
// Feed uneven byte chunks (including multibyte checkmarks), across both streams.
const stream = process.env.ON_STDERR ? process.stderr : process.stdout;
for(let i=0;i<text.length;i+=17) stream.write(text.subarray(i,i+17));
if(process.env.SPAWN_DESCENDANT){
  const child=require('node:child_process').spawn(process.execPath,['-e','setTimeout(()=>{},3000)'],{stdio:['ignore','ignore','inherit']});
  fs.writeFileSync(process.env.DESCENDANT_PID,String(child.pid));
  process.stderr.write('[heavy-lock] WARNING: incomplete cleanup');
}
if(process.env.SPLIT) process.stderr.write(text);
if(process.env.CRASH_STDERR) process.stderr.write(fs.readFileSync(process.env.CRASH_STDERR_FIXTURE,'utf8').split('\\n').filter(l=>/Fatal error|exited with unexpected signal/.test(l)).join('\\n'));
if(process.env.INCOMPLETE_SWIFT) process.stderr.write(fs.readFileSync(process.env.SWIFT_START_FIXTURE,'utf8').split('\\n').filter(l=>l.includes('Test run started')).join('\\n')); 
if(process.env.HANG_AFTER_ASSERTION){
  process.on('SIGTERM',()=>process.exit(1));
  fs.writeFileSync(process.env.RUNNER_STARTED,String(process.pid));
  setInterval(()=>{},1000);
}
if(process.env.CANCEL_SUPERVISOR){
  process.on('SIGTERM',()=>process.exit(1));
  fs.writeFileSync(process.env.RUNNER_STARTED,String(process.pid));
  process.kill(process.ppid,'SIGTERM');
  setInterval(()=>{},1000);
}
process.exitCode=Number(process.env.SWIFT_EXIT);
`, { mode: 0o755 });
const require = createRequire(import.meta.url);
const cache = path.join(process.env.HOME, '.claude/plugins/cache/xiaolai/tdd-guardian');
const plugin = process.env.MADO_TDD_PLUGIN_ROOT || path.join(cache, '0.10.2');
// Keep the real plugin optional, and load it only inside tests that use it.
function pluginTest(name, fn) {
  test(name, t => {
    const execPath = path.join(plugin, 'scripts/tdd-guardian/lib/exec.js');
    const verificationPath = path.join(plugin, 'scripts/tdd-guardian/lib/verification.js');
    if (!existsSync(execPath) || !existsSync(verificationPath)) {
      t.skip(`tdd-guardian plugin cache not found at ${plugin}`);
      return;
    }
    const exec = require(execPath);
    const { classifyRedRun } = require(verificationPath);
    return fn({ exec, classifyRedRun });
  });
}
function run(fixture, code, { filter = 'FixtureTests/selectedOnly', args = [], stderr = false, split = false, crashStderr = false, truncateRoot = false, incompleteSwift = false, extraEnv = {}, timeoutMs = 10000 } = {}) {
  const attempt=mkdtempSync(path.join(temp,'attempt-'));
  const argvFile = path.join(attempt, 'argv.json');
  const env = { ...fixtureEnv(), PATH: `${temp}:${process.env.PATH}`, MADO_SWIFT_FILTER: filter,
    MADO_HEAVY_LOCK: path.join(attempt, 'heavy.lock'), MADO_HEAVY_LOCK_HELD: '',
    MADO_MDPRO_LOCK: path.join(attempt, 'mdpro.lock'), MDPRO_HEAVY_LOCK_HELD: '',
    SWIFT_START_FIXTURE: path.join(root,'scripts/tdd/fixtures/swift-pass.txt'), TRUNCATE_ROOT: truncateRoot ? '1' : '', INCOMPLETE_SWIFT: incompleteSwift ? '1' : '', CRASH_STDERR_FIXTURE: path.join(root,'scripts/tdd/fixtures/xctest-partial-crash.txt'), ARGV_FILE: argvFile, FIXTURE: path.join(root, 'scripts/tdd/fixtures', fixture + '.txt'),
    SWIFT_EXIT: String(code), ON_STDERR: stderr ? '1' : '', SPLIT: split ? '1' : '', CRASH_STDERR: crashStderr ? '1' : '', ...extraEnv };
  const r = spawnSync(process.execPath, ['scripts/tdd/swift-lane.mjs', ...args], { env, encoding:'utf8', timeout:timeoutMs });
  assert.ifError(r.error);
  return { ...r, argvFile };
}
test('unterminatedDescendantStderrCannotHideIncompleteCleanup',()=>{
  const r=run('swift-fail',1,{extraEnv:{SPAWN_DESCENDANT:'1',DESCENDANT_PID:path.join(temp,'descendant.pid'),
    MADO_HEAVY_LOCK_DRAIN_SECS:'0.05',MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.05',MADO_HEAVY_FAULT_STATUS_WRITE:'1'}});
  assert.equal(r.status,70,r.stderr);
  assert.doesNotMatch(r.stdout,/^Tests run:/m);
  assert.match(r.stderr,/incomplete cleanup/);
});
pluginTest('incompleteCleanupCannotProduceValidRedReceipt',({exec,classifyRedRun})=>{
  const r=run('swift-fail',1,{extraEnv:{MADO_HEAVY_FAULT_STATUS_WRITE:'1'}});
  assert.equal(r.status,70,r.stderr);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:null}).kind,'environment');
});
pluginTest('publishedUnknownCleanupRejectsCompletedSwiftAssertion',({exec,classifyRedRun})=>{
  const r=run('swift-fail',1,{extraEnv:{MADO_HEAVY_FAULT_QUERY:'1'}});
  assert.equal(r.status,70,r.stderr);
  assert.match(r.stderr,/unknown cleanup: process query failed/);
  assert.match(r.stderr,/status-channel: incomplete, stale or contradictory cleanup status/);
  assert.doesNotMatch(r.stdout,/^Tests run:/m);
  const counts=exec.parseCounts(r.stdout,r.stderr);
  assert.equal(counts,null);
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:counts}).kind,'environment');
});
pluginTest('swiftExecutionTimeoutHasNoValidRed',({exec,classifyRedRun})=>{
  const r=run('swift-fail',1,{extraEnv:{HANG_AFTER_ASSERTION:'1',RUNNER_STARTED:path.join(temp,'swift-timeout.pid'),
    MADO_HEAVY_LOCK_EXEC_SECS:'2',MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.05'},timeoutMs:20000});
  assert.equal(r.status,70,r.stderr);
  assert.match(r.stderr,/execution timeout/);
  assert.match(r.stderr,/status-channel: incomplete, stale or contradictory cleanup status/);
  assert.doesNotMatch(r.stdout,/^Tests run:/m);
  const counts=exec.parseCounts(r.stdout,r.stderr);
  assert.equal(counts,null);
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:counts}).kind,'environment');
  assert.throws(()=>process.kill(Number(readFileSync(path.join(temp,'swift-timeout.pid'),'utf8')),0),{code:'ESRCH'});
});
pluginTest('swiftCancellationHasNoValidRed',({exec,classifyRedRun})=>{
  const r=run('swift-fail',1,{extraEnv:{CANCEL_SUPERVISOR:'1',RUNNER_STARTED:path.join(temp,'swift-cancel.pid'),
    MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.05'},timeoutMs:20000});
  assert.equal(r.signal,'SIGTERM',r.stderr);
  assert.doesNotMatch(r.stdout,/^Tests run:/m);
  const counts=exec.parseCounts(r.stdout,r.stderr);
  assert.equal(counts,null);
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:counts}).kind,'environment');
  assert.throws(()=>process.kill(Number(readFileSync(path.join(temp,'swift-cancel.pid'),'utf8')),0),{code:'ESRCH'});
});
test('heldAndUnheldLanesPreservePassAndAssertionFailure Swift',()=>{
  for(const [fixture,code] of [['swift-pass',0],['swift-fail',1]]){
    const r=run(fixture,code);assert.equal(r.status,code,r.stderr);assert.match(r.stdout,/^Tests run:/m);
    const bad=run(fixture,code,{extraEnv:{MADO_HEAVY_FAULT_STATUS_WRITE:'1'}});
    assert.equal(bad.status,70,bad.stderr);assert.doesNotMatch(bad.stdout,/^Tests run:/m);
  }
});
test('native Swift nested HELD retains pass and assertion counts',()=>{
 const lock=path.join(root,'scripts/heavy-lock.sh');
 for(const [fixture,code] of [['swift-pass',0],['swift-fail',1]]){
  const env={...fixtureEnv(),PATH:`${temp}:${process.env.PATH}`,MADO_SWIFT_FILTER:'FixtureTests/selectedOnly',
   MADO_HEAVY_LOCK:path.join(temp,'nested-heavy.lock'),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_HELD:'',
   ARGV_FILE:path.join(temp,'nested-argv.json'),FIXTURE:path.join(root,'scripts/tdd/fixtures',fixture+'.txt'),SWIFT_EXIT:String(code)};
  const r=spawnSync(lock,[process.execPath,'scripts/tdd/swift-lane.mjs'],{env,encoding:'utf8',timeout:10000});
  assert.ifError(r.error);assert.equal(r.status,code,r.stderr);
  assert.match(r.stdout,new RegExp(`^Tests run: 3, Failures: ${code}`,'m'));
 }
});
test('native Swift nested HELD rejects unpublished cleanup without counts',()=>{
 const lock=path.join(root,'scripts/heavy-lock.sh');
 const lane=path.join(root,'scripts/tdd/swift-lane.mjs');
 const launcher=path.join(temp,'nested-status-lane.mjs');
 writeFileSync(launcher,`process.env.MADO_HEAVY_FAULT_STATUS_WRITE='1';process.argv[1]=${JSON.stringify(lane)};await import(${JSON.stringify(new URL('./swift-lane.mjs',import.meta.url).href)});`);
 const env={...fixtureEnv(),PATH:`${temp}:${process.env.PATH}`,MADO_SWIFT_FILTER:'FixtureTests/selectedOnly',
  MADO_HEAVY_LOCK:path.join(temp,'nested-heavy.lock'),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_HELD:'',
  ARGV_FILE:path.join(temp,'nested-argv.json'),FIXTURE:path.join(root,'scripts/tdd/fixtures/swift-pass.txt'),SWIFT_EXIT:'0'};
 const r=spawnSync(lock,[process.execPath,launcher],{env,encoding:'utf8',timeout:10000});
 assert.ifError(r.error);assert.equal(r.status,70,r.stderr);assert.doesNotMatch(r.stdout,/^Tests run:/m);
});
for (const [fixture, code, expected, kind] of [
  ['swift-pass',0,{total:3,failed:0,passed:2,skipped:1},'green'],
  ['swift-fail',1,{total:3,failed:1,passed:1,skipped:1},'assertion-failure'],
  ['xctest-pass',0,{total:12,failed:0,passed:11,skipped:1},'green'],
  ['xctest-fail',1,{total:12,failed:1,passed:10,skipped:1},'assertion-failure'],
  ['xctest-two-assertions',1,{total:1,failed:1,passed:0,skipped:0},'assertion-failure'],
  ['swift-crash-name-pass',0,{total:1,failed:0,passed:1,skipped:0},'green'],
  ['swift-crash-name-fail',1,{total:1,failed:1,passed:0,skipped:0},'assertion-failure'],
  ['swift-known-pass',0,{total:3,failed:0,passed:3,skipped:0},'green'],
  ['swift-known-fail',1,{total:3,failed:1,passed:2,skipped:0},'assertion-failure'],
]) {
  pluginTest(`${fixture}: counted once, classified ${kind} by real plugin`, ({ exec, classifyRedRun }) => {
    const r = run(fixture,code,{stderr:fixture.startsWith('xctest')});
    assert.deepEqual(exec.parseCounts(r.stdout,r.stderr),expected);
    assert.equal(r.status,code,r.stderr);
    assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:exec.parseCounts(r.stdout,r.stderr)}).kind,kind);
    assert.equal((r.stdout.match(/^Tests run:/gm)||[]).length,1);
  });
}
pluginTest('compile failure is runner-error/environment with no count line', ({ exec, classifyRedRun }) => {
  const r = run('compile-fail',1);
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
  assert.equal(exec.classify(r.status,r.stdout,r.stderr),'runner-error');
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr)}).kind,'environment');
});
test('only the selected filter is passed as a literal argv under the lock', () => {
  const r = run('swift-pass',0,{args:['selected name;$literal']});
  assert.equal(r.status,0,r.stderr);
  assert.deepEqual(JSON.parse(readFileSync(r.argvFile)),{argv:['test','--package-path','Packages/MadoKit','--filter','selected name;$literal'],held:'1'});
});
test('missing filter fails closed rather than running the full suite', () => {
  const r = run('swift-pass',0,{filter:''});
  assert.equal(r.status,64);
  assert.doesNotMatch(r.stdout,/Tests run:/);
});
pluginTest('a runner failure after a completed pass is not assertion RED', ({ exec }) => {
  const r = run('swift-pass',1);
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});
test('captured fixtures contain no private home prefix', () => {
  for (const file of readdirSync('scripts/tdd/fixtures').filter(f => f.endsWith('.txt'))) {
    assert.ok(!readFileSync(path.join('scripts/tdd/fixtures',file),'utf8').includes(process.env.HOME),file);
  }
});

pluginTest('partial XCTest crash after assertion failure is environment, with no count line', ({ exec }) => {
  const r=run('xctest-partial-crash',1);
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});
pluginTest('duplicate Swift display names preserve two failed and two skipped tests', ({ exec }) => {
  const r=run('swift-duplicate',1);
  assert.equal(r.status,1,r.stderr);
  assert.deepEqual(exec.parseCounts(r.stdout,r.stderr),{total:4,failed:2,passed:0,skipped:2});
});
test('records the literal filter beside its count line for the output tail', () => {
  const r=run('swift-fail',1,{filter:'sameFilter'});
  assert.match(r.stdout,/swift-lane filter=sameFilter\nTests run: 3, Failures: 1/);
});
pluginTest('two completed fixture streams fail closed', ({ exec }) => {
  const r=run('swift-fail',1,{split:true});
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});
pluginTest('crash diagnostics in stderr override a completed failing stdout result', ({ exec }) => {
  const r=run('swift-fail',1,{crashStderr:true});
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});

pluginTest('XCTest subtotals without root completion are rejected even without a crash marker', ({ exec }) => {
  const r=run('xctest-fail',1,{truncateRoot:true});
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});
pluginTest('a started Swift Testing stream must finish even when XCTest finished elsewhere', ({ exec }) => {
  const r=run('xctest-fail',1,{incompleteSwift:true});
  assert.equal(r.status,70);
  assert.equal(exec.parseCounts(r.stdout,r.stderr),null);
});
test('all discovery probes share the heavy lock and issue-specific integration stays manual', () => {
  const config=JSON.parse(readFileSync('.claude/tdd-guardian/config.json','utf8'));
  // Pure Node lanes run light tests only, so their discovery stays outside the heavy lock.
  const manualCI=['ci-app-compare-node','ci-code-name-node','ci-crash-evidence-node','ci-host-ownership-node','ci-host-owner-log-node','ci-host-register-node','ci-host-timeout-node','ci-642-removal-node','ci-642-hosted-build-node'];
  const manual631=['ci-package-coverage-clear-node','ci-package-coverage-export-node','ci-package-coverage-node','ci-package-coverage-workflow-node'];
  const manual758=['gates-alignment-node'];
  const manual788=['ci-apt-retry-node','ci-attempt-history-node'];
  const manual759=['known-flakes-node'];
  const manual734=['smoke-inputs-node'];
  // #898: the tdd-separation lane's RED receipts (light, manual).
  const manual898=['tdd-separation-node'];
  // #901: per-task worktree enforcement receipts (light, manual).
  const manual901=['task-worktree-node'];
  const manual887=['site-content-node'];
  // #889: the help-link release gate's receipts (light, manual).
  const manual889=['release-help-links-node','release-help-links-workflow-node'];
  // #912: the hosted pre-audit helper's receipts (light, manual).
  const manual912=['hosted-preaudit-node'];
  // #916: the app-red build-step wrapper's receipts (light, manual).
  const manual916=['app-red-setup-node'];
  // #930: dispatch preconditions, claims, audit dispatch, provisioning and the gates rule (light, manual).
  const manual930=['dispatch-preconditions-node','dispatch-claim-node','dispatch-preconditions-gates-node','audit-dispatch-node',
    'dispatch-provision-node','gates-background-docs-node'];
  // #910: the signing-environment workflow check's receipts (light, manual).
  const manual910=['signing-environment-node','signing-wizard-node'];
  // #358 (via #871): the for … where ban's RED receipts (light, manual).
  const manual358=['for-where-node'];
  // #861: PR-time Release build receipts (light, manual).
  // #1005: the agy-auditor stage's receipts (light, manual); agy-listen-py is the Python one, checked below.
  const manual1005=['agy-perm-node','agy-dispatch-node','agy-check-node','agy-docs-node'];
  // #1031: start-fresh-codex.sh dialog and composer-residue receipts (light, manual).
  const manual1031=['fresh-codex-dialog-node','fresh-codex-residue-node','fresh-codex-startup-node'];
  // #1119: owner-gates attempt protection (node) and the device build pin check (Python, checked below); light, manual.
  const manual1119=['owner-gates-attempts-node'];
  const manual1130=['node-timing-node','node-batches-node','owner-gates-batches-node'];
  // #1140: the App two-group planner, seal, union, workflow and tool receipts (light, manual).
  const manual1140=['ci-app-groups-node','ci-app-seal-node','ci-app-union-node','ci-app-workflow-node','ci-app-tools-node','ci-app-lane-output-node'];
  // #1149: the Agent skill tests CI job and Walking skeleton receipts (light, manual).
  const manual1149=['agents-ci-gaps-node','walking-skeleton-node'];
  // #1159: the shared fixture-root helper's receipts (light, manual).
  const manual1159=['fixture-root-node'];
  // #1170: the split Node test families' shape guard.
  const manual1170=['split-test-families-node'];
  // #1184: the state-35 Baidu OCR Test states' receipts (light, manual).
  const manual1184=['baidu-test-states-node'];
  // #1219: page 39's button states, busy states and Result HUD receipts (light, manual).
  const manual1219=['annotate-feedback-states-node'];
  // #1192: owner-gates package pre-check receipt tests are light Node tests.
  const manual1192=['owner-gates-precheck-node'];
  // #1206: the shared App-facing decision's entry-point receipts (light, manual).
  const manual1206=['app-facing-entry-node'];
  // #1263: the test watchdog's outcome line receipts (light, manual).
  const manual1263=['ci-watchdog-outcome-node'];
  // #1050: the shortcut-model check's key handler anchor receipts (light, manual).
  const manual1050=['shortcut-model-node'];
  const manual861=['release-contents-node','release-build-node','release-pr-job-node','native-inputs-standalone-node',
    'release-entitlements-node','release-recipe-node'];
  const heavy=config.lanes.filter(l=>!['release-appcast-node','release-node','release-package-node','name-check-node','module-name-node','docs-node','ci-cache-node','ci-flaky-node','release-tag-ci-node','unit-watchdog-node','heavy-lock-node','trash-lane-node','rebase-docs-py','agy-listen-py','device-toolchain-py','reuse-check-node',...manual1005,...manual1119,...manual1130,...manual1140,...manual1149,...manual1159,...manual1170,...manual1184,...manual1219,...manual1192,...manual1206,...manual1263,...manual1050,...manualCI,...manual631,...manual758,...manual788,...manual759,...manual734,...manual898,...manual901,...manual861,...manual887,...manual889,...manual358,...manual912,...manual916,...manual930,...manual910,...manual1031].includes(l.name));
  const probes=heavy.map(l=>l.probeCommand);
  assert.deepEqual(config.lanes.map(l=>l.name).sort(), ['app-red', 'ci-642-hosted-build-node', 'ci-642-removal-node', ...manual788, 'ci-app-compare-node', 'ci-cache-node', 'ci-code-name-node', 'ci-crash-evidence-node', 'ci-flaky-node', 'ci-host-ownership-node', 'ci-host-owner-log-node', 'ci-host-register-node', 'ci-host-timeout-node', ...manual631, 'docs-node', ...manual758, 'heavy-lock-node', 'integration', ...manual759, 'module-name-node', 'name-check-node', 'release-appcast-node', 'release-node', 'release-package-node', 'rebase-docs-py', 'reuse-check-node', 'release-tag-ci-node', ...manual734, 'swift-red', ...manual898, ...manual901, ...manual861, ...manual887,...manual889,...manual930, ...manual358,...manual912,...manual916, ...manual1005, ...manual910, ...manual1031, ...manual1119, ...manual1130,...manual1140,...manual1149,...manual1159,...manual1170,...manual1184,...manual1219,...manual1192,...manual1206,...manual1263,...manual1050, 'agy-listen-py', 'device-toolchain-py', 'trash-lane-node', 'unit', 'unit-watchdog-node'].sort());
  for(const name of [...manual1005,...manualCI,...manual631,...manual758,...manual788,...manual759,...manual734,...manual898,...manual901,...manual861,...manual887,...manual889,...manual358,...manual912,...manual916,...manual930,...manual910,...manual1031,...manual1119,...manual1130,...manual1140,...manual1149,...manual1159,...manual1170,...manual1184,...manual1219,...manual1192,...manual1206,...manual1263,...manual1050]){
    const lane=config.lanes.find(l=>l.name===name);
    assert.deepEqual(lane.gateOn,['manual']);
    assert.equal(lane.probeCommand,'node --version');
  }
  for(const [name,file] of [['node-timing-node','scripts/perf/node-timing.test.mjs'],
      ['node-batches-node','scripts/perf/node-batches.test.mjs'],
      ['owner-gates-batches-node','.agents/skills/mado-delegator/scripts/owner-gates-batches.test.mjs']]){
    const lane=config.lanes.find(l=>l.name===name);
    assert.equal(lane.command,`node scripts/tdd/node-lane.mjs ${file}`);
    assert.equal(lane.coverage,'none');
    assert.equal(lane.timeoutMs,120000);
  }
  // #733: the Python rebase receipts are light, manual and never discover native tests.
  const rebaseDocs=config.lanes.find(l=>l.name==='rebase-docs-py');
  assert.deepEqual(rebaseDocs.gateOn,['manual']);
  assert.equal(rebaseDocs.probeCommand,'python3 --version');
  const agyListen=config.lanes.find(l=>l.name==='agy-listen-py');
  assert.deepEqual(agyListen.gateOn,['manual']);
  assert.equal(agyListen.probeCommand,'python3 --version');
  const devicePin=config.lanes.find(l=>l.name==='device-toolchain-py');
  assert.deepEqual(devicePin.gateOn,['manual']);
  assert.equal(devicePin.probeCommand,'python3 --version');
  assert.deepEqual(config.lanes.find(l=>l.name==='integration').gateOn, ['manual']);
  assert.deepEqual(config.lanes.find(l=>l.name==='app-red').gateOn, ['manual']);
  const appcast=config.lanes.find(l=>l.name==='release-appcast-node');
  assert.deepEqual(appcast.gateOn, ['manual']);
  assert.equal(appcast.command, 'node scripts/tdd/node-lane.mjs scripts/release/appcast.test.mjs');
  assert.equal(appcast.probeCommand, 'node --version');
  const release=config.lanes.find(l=>l.name==='release-node');
  assert.deepEqual(release.gateOn, ['manual']);
  assert.equal(release.command, 'node scripts/tdd/node-lane.mjs scripts/release/check-entitlements.test.mjs scripts/release/release-workflow.test.mjs scripts/release/workflow-steps.test.mjs scripts/release/appcast.test.mjs');
  assert.equal(release.probeCommand, 'node --version');
  const names=config.lanes.find(l=>l.name==='name-check-node');
  assert.deepEqual(names.gateOn, ['manual']);
  assert.equal(names.command, 'node scripts/tdd/node-lane.mjs scripts/name-checks/identity-transition.test.mjs');
  assert.equal(names.probeCommand, 'node --version');
  // docs-node is retained for documentation RED receipts; it never discovers native tests.
  const docs=config.lanes.find(l=>l.name==='docs-node');
  assert.deepEqual(docs.gateOn, ['manual']);
  assert.equal(docs.command, 'node scripts/tdd/node-lane.mjs scripts/name-checks/living-docs.test.mjs scripts/name-checks/docs-fix.test.mjs scripts/design/design-prompts.test.mjs');
  assert.equal(docs.probeCommand, 'node --version');
  const modules=config.lanes.find(l=>l.name==='module-name-node');
  assert.deepEqual(modules.gateOn, ['manual']);
  assert.equal(modules.command, 'node scripts/tdd/node-lane.mjs scripts/name-checks/module-name.test.mjs');
  assert.equal(modules.probeCommand, 'node --version');
  const cache=config.lanes.find(l=>l.name==='ci-cache-node');
  assert.deepEqual(cache.gateOn, ['manual']);
  assert.equal(cache.command, 'node scripts/tdd/node-lane.mjs scripts/ci/cache-key.test.mjs');
  assert.equal(cache.probeCommand, 'node --version');
  // #672: the Trash lane's own contracts are light Node tests; the real Swift run takes its own heavy-lock admissions.
  const trash=config.lanes.find(l=>l.name==='trash-lane-node');
  assert.deepEqual(trash.gateOn, ['manual']);
  assert.equal(trash.command, 'node scripts/tdd/node-lane.mjs scripts/tdd/trash-lane.test.mjs');
  assert.equal(trash.probeCommand, 'node --version');
  const tagCI=config.lanes.find(l=>l.name==='release-tag-ci-node');
  assert.deepEqual(tagCI.gateOn, ['manual']);
  assert.equal(tagCI.command, 'node scripts/tdd/node-lane.mjs scripts/release/check-tag-ci.test.mjs scripts/release/release-workflow.test.mjs');
  assert.equal(tagCI.probeCommand, 'node --version');
  assert.match(readFileSync('scripts/tdd/app-lane.mjs','utf8'), /const launch=spawnSync===realSpawnSync\?runAttestedSync:spawnSync/);
  assert.match(readFileSync('scripts/tdd/app-lane.mjs','utf8'), /launch\(lock, \["xcrun", "xctest"/);
  assert.ok(probes.every(command=>command.startsWith('scripts/heavy-lock.sh ')));
  assert.ok(heavy.filter(l=>l.name!=='app-red').every(l=>l.probeCommand.startsWith('scripts/heavy-lock.sh swift test ')));
});

pluginTest('crash-related test name and assertion message on stderr remain assertion RED', ({ exec, classifyRedRun }) => {
  const r=run('swift-crash-name-fail',1,{stderr:true});
  assert.equal(r.status,1,r.stderr);
  const counts=exec.parseCounts(r.stdout,r.stderr);
  assert.deepEqual(counts,{total:1,failed:1,passed:0,skipped:0});
  assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:counts}).kind,'assertion-failure');
});

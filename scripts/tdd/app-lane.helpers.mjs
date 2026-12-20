// #1172 (#1145 step 2): the shared fixtures of the app-lane test family (app-lane.test.mjs, app-lane-discovery.test.mjs,
// app-lane-filter.test.mjs, app-lane-hosted.test.mjs), moved unchanged from app-lane.test.mjs, with the temporary-directory
// hooks every part needs. It registers no test; split-test-families.test.mjs checks it.
import { afterEach, after } from 'node:test';
import { spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import { runAppLane } from './app-lane.mjs';
import { fixtureEnv } from './fixture-env.mjs';
import { publishedPID, pidAlive } from './fixture-pid.mjs';

export const baseline = readFileSync(new URL('./fixtures/i411-baseline.txt', import.meta.url), 'utf8');
export const selected = readFileSync(new URL('./fixtures/i411-selected.txt', import.meta.url), 'utf8');
export const ids = ['OtherProbeTests/testSkip', 'ProbeTests/testKeep', 'ProbeTests/testSkip', 'ProbeTests/testSkipSibling', 'Probe.swiftKeep()', 'Probe.swiftSkip()', 'Probe.swiftSkipSibling()'];
export const inventory = 'APP_LANE_INVENTORY_BEGIN\n' + ids.map(id => id.includes('(') ? id : `XCT_ID=-[${id.replace('/', ' ')}]`).join('\n') + '\nAPP_LANE_INVENTORY_END\n';
export const quarantine = [{owner:'test-owner',expires:'9999-12-31',id:'ProbeTests/testSkip',issue:411,reason:'test failure'}, {owner:'test-owner',expires:'9999-12-31',id:'Probe.swiftSkip()',issue:425,reason:'test failure'}];
export const result = stdout => ({status:0,stdout,stderr:'',signal:null});
const require = createRequire(import.meta.url);
const guardianRoot = process.env.MADO_TDD_PLUGIN_ROOT || path.join(process.env.HOME,'.claude/plugins/cache/xiaolai/tdd-guardian/0.10.2');
export function assertInvalidRed(r, countPattern = /^Tests run:/m) {
 assert.doesNotMatch(r.stdout,countPattern);
 if(!existsSync(path.join(guardianRoot,'scripts/tdd-guardian/lib/exec.js')))return;
 const exec=require(path.join(guardianRoot,'scripts/tdd-guardian/lib/exec.js'));
 const {classifyRedRun}=require(path.join(guardianRoot,'scripts/tdd-guardian/lib/verification.js'));
 const counts=exec.parseCounts(r.stdout,r.stderr);
 assert.equal(counts,null);
 assert.equal(classifyRedRun({status:exec.classify(r.status,r.stdout,r.stderr),testCounts:counts}).kind,'environment');
}
export const temporaryDirectories = new Set();
afterEach(()=>{
 for(const dir of temporaryDirectories) {
  rmSync(dir,{recursive:true,force:true});
  assert.equal(existsSync(dir),false,`temporary directory remains: ${dir}`);
 }
 temporaryDirectories.clear();
});
after(()=>assert.equal(temporaryDirectories.size,0,'all test-owned temporary directories cleaned'));
export function harness(entries = [], options = {}) {
  const dir = mkdtempSync(path.join(tmpdir(), 'i524-node-'));
  temporaryDirectories.add(dir);
  const quarantinePath = options.quarantinePath ?? path.join(dir, 'quarantine.json');
  if (!options.quarantinePath) writeFileSync(quarantinePath, typeof entries === 'string' ? entries : JSON.stringify(entries));
  let stdout='',stderr='';const calls=[];
  const spawn = (cmd,args,opts) => {
    calls.push({cmd,args,opts});
    if (options.queued && cmd.endsWith('heavy-lock.sh') && opts.timeout && opts.timeout <= 120000) return {...result(''),status:null,error:new Error('simulated lock queue exceeded outer timeout')};
    // Normalize only the process protocol; return values still exercise the real lane.
    if (cmd === process.execPath || args[0] === process.execPath) {
      const wrapper = cmd === process.execPath ? args : args.slice(1);
      args = wrapper.slice(3);
    }
    if(cmd==='xcrun' && args[0]==='--show-sdk-platform-path') return options.sdk ?? result('/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform\n');
    if(args[0]==='xcrun' && args[1]==='--show-sdk-platform-path') return result('/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform\n');
    if(args.includes('swiftc')) return result('');
    if(args[0]==='xcrun' && args[1]==='xctest') return options.run?.(calls) ?? result(entries.length ? selected : baseline);
    return options.discovery ?? result(inventory);
  };
  const status=runAppLane({spawn,env:{EXAMPLE:'kept',MADO_APP_LANE_NO_RETRY:'1'},quarantinePath,evidencePath:path.join(dir,'evidence.log'),stdout:s=>stdout+=s,stderr:s=>stderr+=s,...options, ...(options.spawn ? {} : {spawn})});
  return {status,stdout,stderr,calls,dir,quarantinePath};
}
export const nativeCalls = h => h.calls.filter(c=>c.args[0]==='xcrun'&&c.args[1]==='xctest');
// The fixture's native process published its PID and is gone (#705: never probe 0).
export function assertPublishedGone(file) {
 const pid=publishedPID(file);
 assert.ok(pid,`fixture must publish a complete PID in ${file}`);
 assert.equal(pidAlive(pid),false,`fixture process ${pid} must be gone`);
}
export function hostedNativeHarness(held,failed,fault,descendant=false, extraEnv={}){
 const dir=mkdtempSync(path.join(tmpdir(),'i657-hosted-native-'));temporaryDirectories.add(dir);
 writeFileSync(path.join(dir,'xcodebuild'),`#!${process.execPath}\nconst fs=require('node:fs');if(process.env.HOST_DRAIN==='1'){const c=require('node:child_process').spawn(process.execPath,['-e','setInterval(()=>{},1000)'],{stdio:'ignore'});c.unref();fs.writeFileSync(process.env.HOST_PID,String(c.pid));}if(process.env.HOST_DESCENDANT==='1'){const c=require('node:child_process').spawn(process.execPath,['-e','setTimeout(()=>{},3000)'],{stdio:['ignore','ignore','inherit']});fs.writeFileSync(process.env.HOST_PID,String(c.pid));process.stderr.write('[heavy-lock] WARNING: incomplete cleanup');}process.stdout.write(process.env.HOST_FAIL==='1'?'** TEST EXECUTE FAILED **\\n':'** TEST EXECUTE SUCCEEDED **\\n');if(process.env.HOST_HANG==='1'||process.env.HOST_CANCEL==='1'){process.on('SIGTERM',()=>process.exit(65));fs.writeFileSync(process.env.HOST_PID,String(process.pid));if(process.env.HOST_CANCEL==='1')process.kill(process.ppid,'SIGTERM');setInterval(()=>{},1000);}process.exitCode=process.env.HOST_FAIL==='1'?65:0;\n`,{mode:0o755});
 writeFileSync(path.join(dir,'xcrun'),`#!${process.execPath}\nconst failed=process.env.HOST_FAIL==='1';const summary={totalTestCount:1,passedTests:failed?0:1,failedTests:failed?1:0,skippedTests:0,testFailures:failed?[{testName:'hostProof()'}]:[],result:failed?'Failed':'Passed'};const tree={testNodes:[{nodeType:'Test Case',nodeIdentifier:'hostProof()',result:failed?'Failed':'Passed'}]};process.stdout.write(JSON.stringify(process.argv.includes('summary')?summary:tree));\n`,{mode:0o755});
 const launcher=path.join(dir,'lane.mjs');
 writeFileSync(launcher,`import {runHostedAppLane} from ${JSON.stringify(new URL('./hosted-app-lane.mjs',import.meta.url).href)};\nif(process.env.HOST_FAULT==='1')process.env.MADO_HEAVY_FAULT_STATUS_WRITE='1';\nprocess.exitCode=runHostedAppLane({selected:['hostProof()'],evidencePath:process.env.HOST_EVIDENCE}).status;\n`);
 const env={...fixtureEnv(),PATH:`${dir}:${process.env.PATH}`,HOST_FAIL:failed?'1':'0',HOST_FAULT:fault?'1':'0',HOST_DESCENDANT:descendant?'1':'0',HOST_PID:path.join(dir,'pid'),HOST_EVIDENCE:path.join(dir,'evidence.log'),
  MADO_HEAVY_LOCK:path.join(dir,'heavy.lock'),MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_HELD:'',MADO_HEAVY_LOCK_DRAIN_SECS:'0.05',MADO_HEAVY_LOCK_KILL_GRACE_SECS:'0.05',...extraEnv};
 const lock=fileURLToPath(new URL('../heavy-lock.sh',import.meta.url));
 const r=held?spawnSync(lock,[process.execPath,launcher],{env,encoding:'utf8',timeout:60000}):spawnSync(process.execPath,[launcher],{env,encoding:'utf8',timeout:60000});
 assert.ifError(r.error);return {...r,pidPath:env.HOST_PID};
}

// #1172 (#1145 step 2): the shared fixture of the unit-lane test family (unit-lane.test.mjs, unit-lane-queue.test.mjs,
// unit-lane-m1.test.mjs), moved unchanged from unit-lane.test.mjs. It registers no test; split-test-families.test.mjs checks it.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { fixtureEnv } from './fixture-env.mjs';

export const root = fileURLToPath(new URL('../..', import.meta.url));
export const launcher = path.join(root, 'scripts/tdd/unit-lane.mjs');
export const lock = path.join(root, 'scripts/heavy-lock.sh');
export const short = { timeoutSeconds: 0.5, captureSeconds: 0.2, graceSeconds: 0.1 };
export const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };
export const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
export function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'unit-bound-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin'); fs.mkdirSync(bin);
  fs.mkdirSync(path.join(dir, 'scripts/tdd'), { recursive: true });
  fs.copyFileSync(path.join(root, 'scripts/tdd/unit-locked.mjs'), path.join(dir, 'scripts/tdd/unit-locked.mjs'));
  fs.mkdirSync(path.join(dir, 'scripts/ci'), { recursive: true });
  fs.copyFileSync(path.join(root, 'scripts/ci/test-watchdog.mjs'), path.join(dir, 'scripts/ci/test-watchdog.mjs'));
  fs.copyFileSync(path.join(root, 'scripts/ci/coverage-atomic.mjs'), path.join(dir, 'scripts/ci/coverage-atomic.mjs'));
  fs.writeFileSync(path.join(dir, 'scripts/ci/coverage-atomic-verify.mjs'), "import fs from 'node:fs'; if(process.env.ORDER)fs.appendFileSync(process.env.ORDER,'verify\\n');");
  fs.writeFileSync(path.join(bin, 'swift'), `#!${process.execPath}
const fs=require('node:fs'), cp=require('node:child_process');
fs.appendFileSync(process.env.ATTEMPTS,JSON.stringify(process.argv.slice(2))+'\\n');
if(process.env.MADO_HEAVY_LOCK_HELD!=='1')process.exit(23);
fs.writeFileSync(process.env.STARTED,String(Date.now()));
// #1258: the MacUI part is the serial one; STATUS_/MODE_ NONUI or MACUI override STATUS and MODE for one part.
const part=process.argv.includes('--no-parallel')?'MACUI':'NONUI';
const mode=process.env['MODE_'+part]??process.env.MODE, count=part==='MACUI'?3:7;
if(process.env.ORDER)fs.appendFileSync(process.env.ORDER,'swift\\n');
if(mode==='hang'){
 fs.writeFileSync(process.env.LEADER,String(process.pid));
 cp.spawn(process.execPath,['-e',"require('fs').writeFileSync(process.env.HELPER,String(process.pid));process.on('SIGTERM',()=>{});setTimeout(()=>process.exit(0),40000);setInterval(()=>{},100);"],{detached:true,stdio:'inherit'});
 setTimeout(()=>process.exit(0),40000);setInterval(()=>{},100);
}else{
 console.log(process.env.MARKER||'normal-output'); console.error('normal-stderr');
 const status=Number(process.env['STATUS_'+part]??process.env.STATUS??0);
 console.log((status?'✘':'✔')+' Test run with '+count+' tests in 1 suite '+(status?'failed':'passed')+' after 0.001 seconds.');
 process.exit(status);
}
`, { mode: 0o755 });
  const env = { ...fixtureEnv(), PATH: `${bin}:${process.env.PATH}`, MADO_HEAVY_LOCK: path.join(dir, 'heavy.lock'),
    MADO_MDPRO_LOCK: path.join(dir, 'shared.lock'), MADO_HEAVY_LOCK_HELD: '', MDPRO_HEAVY_LOCK_HELD: '',
    ATTEMPTS: path.join(dir, 'attempts'), STARTED: path.join(dir, 'started'), LEADER: path.join(dir, 'leader'), HELPER: path.join(dir, 'helper') };
  return { dir, env };
}
export function run(f, extra = {}) {
  const { stderrFile, ...overrides } = extra;
  const options = { cwd: f.dir, ...short, timeoutSeconds: f.env.MODE === 'hang' ? 10 : 30, verifyCoverage: false, ...overrides };
  const fd = stderrFile ? fs.openSync(stderrFile, 'w') : undefined;
  let result;
  try {
    result = spawnSync(process.execPath, ['--input-type=module', '-e',
      `import {runUnit} from ${JSON.stringify(launcher)};process.exitCode=runUnit(${JSON.stringify(options)});`],
    { env: f.env, encoding: 'utf8', timeout: 90_000, stdio: stderrFile ? ['ignore', 'pipe', fd] : undefined });
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
  if (stderrFile) result.stderr = fs.readFileSync(stderrFile, 'utf8');
  return result;
}

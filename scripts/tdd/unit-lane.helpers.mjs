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
  fs.copyFileSync(path.join(root, 'scripts/ci/swift-test-summary.mjs'), path.join(dir, 'scripts/ci/swift-test-summary.mjs'));
  fs.copyFileSync(path.join(root, 'scripts/ci/coverage-atomic.mjs'), path.join(dir, 'scripts/ci/coverage-atomic.mjs'));
  fs.writeFileSync(path.join(dir, 'scripts/ci/coverage-atomic-verify.mjs'), "import fs from 'node:fs'; if(process.env.ORDER)fs.appendFileSync(process.env.ORDER,'verify\\n');");
  fs.writeFileSync(path.join(bin, 'swift'), `#!${process.execPath}
const fs=require('node:fs'), cp=require('node:child_process');
fs.appendFileSync(process.env.ATTEMPTS,JSON.stringify(process.argv.slice(2))+'\\n');
if(process.env.MADO_HEAVY_LOCK_HELD!=='1')process.exit(23);
fs.writeFileSync(process.env.STARTED,String(Date.now()));
// #1258: the MacUI part is the serial one; STATUS_/MODE_ NONUI or MACUI override STATUS and MODE for one part.
// SUMMARY_<part>=zero prints a completed Swift Testing summary of 0 tests; =none prints only an XCTest count line.
// =lines prints each string of the JSON array SUMMARY_LINES_<part> instead of a summary (fix2 F1).
// MODE kill-watchdog kills the supervising watchdog (this process's parent) with SIGKILL.
const part=process.argv.includes('--no-parallel')?'MACUI':'NONUI';
const mode=process.env['MODE_'+part]??process.env.MODE, count=part==='MACUI'?3:7, summary=process.env['SUMMARY_'+part];
if(process.env.ORDER)fs.appendFileSync(process.env.ORDER,'swift\\n');
if(mode==='kill-watchdog'){process.kill(process.ppid,'SIGKILL');process.exit(0);}
if(mode==='hang'){
 fs.writeFileSync(process.env.LEADER,String(process.pid));
 cp.spawn(process.execPath,['-e',"require('fs').writeFileSync(process.env.HELPER,String(process.pid));process.on('SIGTERM',()=>{});setTimeout(()=>process.exit(0),40000);setInterval(()=>{},100);"],{detached:true,stdio:'inherit'});
 setTimeout(()=>process.exit(0),40000);setInterval(()=>{},100);
}else{
 console.log(process.env.MARKER||'normal-output'); console.error('normal-stderr');
 const status=Number(process.env['STATUS_'+part]??process.env.STATUS??0);
 if(summary==='lines')for(const line of JSON.parse(process.env['SUMMARY_LINES_'+part]))console.log(line);
 else if(summary==='none')console.log('Executed 5 tests, with 0 failures (0 unexpected) in 0.001 (0.001) seconds');
 else console.log((status?'✘':'✔')+' Test run with '+(summary==='zero'?0:count)+' tests in '+(summary==='zero'?0:1)+' suite '+(status?'failed':'passed')+' after 0.001 seconds.');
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

// #1258 WI-2: the real clear, local, export and evaluate scripts in the fixture, with a fake Package that has the four
// source modules and fake swift build/test, xcodebuild and xcrun llvm-cov. `swift test` writes the part's profile (its
// content is the shard name); llvm-cov export emits LCOV whose hits come from HITS_NONUI / HITS_MACUI ({module: hits}).
export const coverageModules = ['MadoCore', 'MadoApplication', 'MadoInfrastructure', 'MadoMacUI'];
const coverageSource = module => module === 'MadoInfrastructure'
  ? ['Packages/MadoKit/Sources/MadoInfrastructure/Images/ImageSourceHeader.swift', 'func header() {\n  while false { break }\n  // end chunk\n  throw ImageDecodeError.unreadableImage\n}\n']
  : [`Packages/MadoKit/Sources/${module}/A.swift`, `func ${module}() {}\n`];
export function coverageFixture(t) {
  const f = fixture(t);
  for (const name of ['package-coverage-clear.mjs', 'package-coverage-local.mjs', 'package-coverage-export.mjs', 'package-coverage.mjs'])
    fs.copyFileSync(path.join(root, 'scripts/ci', name), path.join(f.dir, 'scripts/ci', name));
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-exceptions.json'), '[]\n');
  fs.writeFileSync(path.join(f.dir, 'scripts/ci/package-coverage-function-exceptions.json'), '[]\n');
  const sources = Object.fromEntries(coverageModules.map(module => coverageSource(module)));
  for (const [file, contents] of Object.entries(sources)) {
    fs.mkdirSync(path.dirname(path.join(f.dir, file)), { recursive: true }); fs.writeFileSync(path.join(f.dir, file), contents);
  }
  const bin = path.join(f.dir, 'bin');
  fs.renameSync(path.join(bin, 'swift'), path.join(bin, 'swift-test'));
  fs.writeFileSync(path.join(bin, 'swift'), `#!${process.execPath}
const fs=require('node:fs'), path=require('node:path'), cp=require('node:child_process');
const a=process.argv.slice(2), scratch=a[a.indexOf('--scratch-path')+1];
const debug=path.join(path.resolve(process.cwd(),scratch),'arm64-apple-macosx/debug'), profile=path.join(debug,'codecov/default.profdata');
if(a[0]==='build'){console.log(debug);process.exit(0);}
const part=a.includes('--no-parallel')?'macui':'non-ui';
fs.appendFileSync(process.env.PROFILES,part+' '+fs.existsSync(profile)+'\\n');
fs.mkdirSync(path.dirname(profile),{recursive:true});fs.writeFileSync(profile,part);
if(process.env['STALE_'+part.replace('-','').toUpperCase()])fs.utimesSync(profile,new Date(946684800000),new Date(946684800000));
const exe=path.join(debug,'MadoKitPackageTests.xctest/Contents/MacOS/MadoKitPackageTests');
fs.mkdirSync(path.dirname(exe),{recursive:true});fs.writeFileSync(exe,'binary');
const r=cp.spawnSync(path.join(__dirname,'swift-test'),a,{stdio:'inherit'});process.exit(r.status??1);
`, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'xcodebuild'), `#!${process.execPath}\nconsole.log('Xcode 26.6\\nBuild version 17F113');\n`, { mode: 0o755 });
  fs.writeFileSync(path.join(bin, 'xcrun'), `#!${process.execPath}
const fs=require('node:fs'), a=process.argv.slice(2), sources=${JSON.stringify(sources)};
if(a[0]==='swift'){console.log('Swift 6.3.3');process.exit(0);}
if(a[0]==='llvm-cov'&&a[1]==='--version'){console.log('LLVM 21');process.exit(0);}
if(a[0]!=='llvm-cov'||a[1]!=='export')process.exit(64);
const shard=fs.readFileSync(a[a.indexOf('-instr-profile')+1],'utf8'), hits=JSON.parse(process.env['HITS_'+shard.replace('-','').toUpperCase()]||'{}');
process.stdout.write(Object.keys(sources).map(file=>{const m=file.split('/')[3], n=hits[m]??1;
 const da=['DA:1,'+n].concat(m==='MadoInfrastructure'?['DA:4,'+n]:[]);
 return ['SF:'+file,'FN:1,'+m+'.fn','FNDA:'+n+','+m+'.fn','FNF:1','FNH:'+(n>0?1:0)].concat(da,['LF:'+da.length,'LH:'+(n>0?da.length:0),'end_of_record']).join('\\n')+'\\n';}).join(''));
`, { mode: 0o755 });
  f.env.PROFILES = path.join(f.dir, 'profiles');
  const git = args => spawnSync('git', ['-c', 'user.name=fixture', '-c', 'user.email=fixture@invalid', '-c', 'commit.gpgsign=false', ...args],
    { cwd: f.dir, env: f.env, encoding: 'utf8' });
  for (const args of [['init', '-q'], ['add', '.'], ['commit', '-q', '-m', 'fixture']]) {
    const r = git(args); if (r.status !== 0) throw new Error(`fixture git ${args[0]}: ${r.stderr}`);
  }
  f.sha = git(['rev-parse', 'HEAD']).stdout.trim();
  f.local = args => spawnSync(process.execPath, [path.join(f.dir, 'scripts/ci/package-coverage-local.mjs'), ...args],
    { cwd: f.dir, env: f.env, encoding: 'utf8', timeout: 60_000 });
  return f;
}

import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { fixtureEnv } from '../../../../scripts/tdd/fixture-env.mjs';

const root = fileURLToPath(new URL('../../../..', import.meta.url));
const owner = fileURLToPath(new URL('./owner-gates.sh', import.meta.url));
let executableCacheDir;
const executableCache = new Map();
function immutableExecutable(name, body) {
  const key = JSON.stringify([name, body]);
  if (executableCache.has(key)) return executableCache.get(key);
  executableCacheDir ??= fs.mkdtempSync(path.join(os.tmpdir(), 'owner-gates-executables-'));
  const source = path.join(executableCacheDir, `${name}-${executableCache.size}`);
  fs.writeFileSync(source, body, { flag: 'wx', mode: 0o755 });
  fs.chmodSync(source, 0o555);
  executableCache.set(key, source);
  return source;
}
process.on('exit', () => {
  if (executableCacheDir) fs.rmSync(executableCacheDir, { recursive: true, force: true });
});
function fixture(t, mode = 'pass', covered = 2, npmInstalled = true, options = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-bound-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  for (const rel of ['.agents/skills/mado-delegator/scripts/owner-gates.sh', '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs', 'scripts/ci/native-inputs.mjs', '.agents/skills/mado-verify/scripts/gate-policy.mjs', 'scripts/heavy-lock.sh', 'scripts/tdd/heavy-lock.py', 'scripts/ci/test-watchdog.mjs', 'scripts/ci/coverage-atomic.mjs', 'scripts/tdd/unit-lane.mjs', 'scripts/tdd/status-channel.mjs', 'scripts/tdd/unit-locked.mjs', 'scripts/tdd/swift-lcov.sh']) {
    const dest = path.join(dir, rel); fs.mkdirSync(path.dirname(dest), { recursive: true }); fs.copyFileSync(path.join(root, rel), dest);
  }
  // #930: owner-gates.sh runs the preconditions checker beside it in the gated worktree; the checker is a separate
  // process that reads the real git (the fixture's git is a shell function), so the fixture is an empty repository.
  spawnSync('git', ['init', '-q', '-b', 'main', dir]);
  fs.copyFileSync(path.join(root, '.agents/skills/mado-delegator/scripts/worktree-preconditions.sh'), path.join(dir, '.agents/skills/mado-delegator/scripts/worktree-preconditions.sh'));
  if (process.env.OWNER_GATES_SCRIPT_OVERRIDE)
    fs.copyFileSync(process.env.OWNER_GATES_SCRIPT_OVERRIDE, path.join(dir, '.agents/skills/mado-delegator/scripts/owner-gates.sh'));
  fs.writeFileSync(path.join(dir, '.agents/skills/mado-delegator/scripts/fixture.test.mjs'), '');
  for (const group of ['agents', 'tdd', 'ledger', 'name-checks']) { fs.mkdirSync(path.join(dir, 'scripts', group), { recursive: true }); fs.writeFileSync(path.join(dir, 'scripts', group, 'fixture.test.mjs'), ''); }
  fs.mkdirSync(path.join(dir, 'scripts', 'ci'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'scripts', 'ci', 'name-checks-ci.test.mjs'), '');
  // #750: the lane also runs every scripts/ci test and the mado-verify tests, minus the reviewed exceptions.
  fs.writeFileSync(path.join(dir, 'scripts', 'ci', 'for-where-ban.test.mjs'), '');
  // #916 WI-4: the implementer run's Swift-source scans (owner-gates-tools.mjs SOURCE_SCANS) must exist in the worktree.
  fs.writeFileSync(path.join(dir, 'scripts', 'name-checks', 'module-name.test.mjs'), '');
  if (options.realScans) {
    // #916 WI-4: the real for … where ban (#358) over the fixture's own App/ tree, run by the real node.
    for (const rel of ['scripts/ci/for-where-ban.mjs', 'scripts/ci/for-where-ban.test.mjs']) fs.copyFileSync(path.join(root, rel), path.join(dir, rel));
    fs.mkdirSync(path.join(dir, 'Packages/MadoKit/Sources'), { recursive: true });
    for (const [rel, body] of Object.entries(options.realScans)) { fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true }); fs.writeFileSync(path.join(dir, rel), body); }
  }
  fs.mkdirSync(path.join(dir, '.agents/skills/mado-verify/tests'), { recursive: true });
  fs.writeFileSync(path.join(dir, '.agents/skills/mado-verify/tests/fixture.test.mjs'), '');
  const exceptions = path.join(root, '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json');
  if (fs.existsSync(exceptions)) fs.copyFileSync(exceptions, path.join(dir, '.agents/skills/mado-delegator/scripts/node-lane-exceptions.json'));
  const bin = path.join(dir, 'bin'), build = path.join(dir, 'build'), out = path.join(dir, 'out');
  fs.mkdirSync(bin); fs.mkdirSync(path.join(build, 'codecov'), { recursive: true });
  if (npmInstalled) { fs.mkdirSync(path.join(dir, 'node_modules/playwright'), { recursive: true }); fs.writeFileSync(path.join(dir, 'node_modules/playwright/index.mjs'), `export const chromium={executablePath:()=>${JSON.stringify(process.execPath)}};`); }
  fs.mkdirSync(path.join(build, 'MadoKitPackageTests.xctest/Contents/MacOS'), { recursive: true });
  fs.writeFileSync(path.join(build, 'codecov/default.profdata'), 'old profile');
  fs.mkdirSync(path.join(dir, 'coverage')); fs.writeFileSync(path.join(dir, 'coverage/lcov.info'), 'old passing report');
  const exe = (name, body) => fs.symlinkSync(immutableExecutable(name, body), path.join(bin, name));
  exe('swift', `#!${process.execPath}
const fs=require('node:fs');
if(process.argv[2]==='build'){fs.appendFileSync(process.env.EXPORT_MARKER,'discovery\\n');console.log(process.env.BUILD);}
else{console.log('Swift started');if(process.env.MODE==='hang'){setTimeout(()=>process.exit(0),4000);setInterval(()=>{},100);}else{console.log('✔ Test run with 7 tests in 1 suite passed after 0.001 seconds.');process.exit(process.env.MODE==='fail'?1:0);}}
`);
  exe('node', `#!${process.execPath}
const path=require('node:path');
if(process.argv[2].endsWith('owner-gates-tools.mjs')){if(process.argv[3]==='preflight'&&process.env.INJECT_AT==='preflight')require('fs').writeFileSync(process.env.INJECT_PATH,'external evidence\\n');if(process.argv[3]==='select'&&process.env.SELECT_OUTPUT){console.log(process.env.SELECT_OUTPUT);process.exit(0);}import(path.resolve(process.argv[2])).then(()=>{});const r=require('node:child_process').spawnSync(process.execPath,process.argv.slice(2),{stdio:'inherit'});process.exit(r.status);}
else if(process.argv[2]==='scripts/tdd/unit-lane.mjs'){
 if(process.env.MODE==='coverage-fail'){console.log('✔ Test run with 7 tests in 1 suite passed after 0.001 seconds.');process.exitCode=65;}
 else import(path.resolve(process.argv[2])).then(m=>{process.exitCode=m.runUnit({timeoutSeconds:process.env.MODE==='hang'?2:30,captureSeconds:0.2,graceSeconds:0.1,verifyCoverage:false});});
}
else if(process.argv[2]==='scripts/ci/package-coverage-local.mjs'){require('fs').appendFileSync(process.env.EXPORT_MARKER,'evaluate\\n');console.log('Package: lines ${covered}/2; functions ${covered}/2; raw functions ${covered}/2; exceptions 0; eligible functions ${covered}/2');console.log('Coverage gate: ${covered === 2 ? 'PASS' : 'FAIL'}');process.exit(${covered === 2 ? 0 : 1});}
else if(process.argv[2]==='--test'&&process.env.REAL_NODE_TEST==='1'){
 // #916 WI-4: run the real test files (the fixture's copies), as the real node lane would.
 const r=require('node:child_process').spawnSync(process.execPath,process.argv.slice(2),{stdio:'inherit'});
 require('fs').appendFileSync(process.env.NODE_RECORDS,JSON.stringify({argv:process.argv.slice(2),real:true})+'\\n');
 process.exit(r.status??70);
}
else if(process.argv[2]==='--test'){
 const fs=require('fs');fs.writeFileSync(process.env.NODE_MARKER,process.argv.slice(2).join('\\n'));
 const handoff=['MADO_HEAVY_LOCK_HELD','MADO_HEAVY_CONTROL_FD','MADO_HEAVY_FLOCK_EXPECTED','MDPRO_HEAVY_LOCK_HELD'];
 const record={argv:process.argv.slice(2),env:Object.fromEntries(handoff.map(k=>[k,process.env[k]??'']))};
 if(process.env.PROBE_COMPETITOR==='1'){
  // #891: a second node lane started now, on this fixture's heavy.lock only (mdpro off), must wait, not run.
  const env={...process.env,MADO_MDPRO_LOCK:'off',MADO_HEAVY_LOCK_WAIT_SECS:'1'};for(const k of handoff)delete env[k];
  const c=require('child_process').spawnSync(process.env.COMPETITOR_LOCK,[process.execPath,'--test',process.env.COMPETITOR_SCRIPT],{env,encoding:'utf8',timeout:30000});
  record.competitor={status:c.status,stderr:c.stderr};
 }
 const attempt=fs.existsSync(process.env.NODE_RECORDS)?fs.readFileSync(process.env.NODE_RECORDS,'utf8').trim().split('\\n').filter(Boolean).length:0;
 fs.appendFileSync(process.env.NODE_RECORDS,JSON.stringify(record)+'\\n');
 if(process.env.INJECT_AT==='node')fs.writeFileSync(process.env.INJECT_PATH,'external evidence\\n');
 if(process.env.MODE==='node-fail')process.exit(1);
 // #892: NODE_SCRIPT is a JSON list of {code,out}, one per node --test invocation (attempt 1, then the rerun).
 if(process.env.NODE_SCRIPT){const step=JSON.parse(process.env.NODE_SCRIPT)[attempt]??{code:0,out:''};process.stdout.write(step.out);process.exit(step.code);}
}
else if(process.argv[2].endsWith('tdd-separation.mjs')){
 // #898: the lane prints one summary line; SEP_LINE/SEP_CODE script it, SEP_MARKER records its arguments.
 if(process.env.SEP_MARKER)require('fs').writeFileSync(process.env.SEP_MARKER,process.argv.slice(3).join('\\n'));
 const out=process.argv.indexOf('--out');if(out>=0)require('fs').writeFileSync(process.argv[out+1],'fixture separation\\n');
 if(process.env.SEP_LINE)console.log(process.env.SEP_LINE);
 process.exit(Number(process.env.SEP_CODE||0));
}
else if(process.argv[2]==='scripts/tdd/app-lane.mjs'){
 const hosted=process.argv[3]?.includes('Hosted') ?? false;
 if(process.env.MODE==='app-hosted-hung'&&hosted){console.log('test runner hung before establishing connection');process.exit(70);}
 if(process.env.MODE==='app-permission-skips'&&!hosted)console.log('skipped-permission=2');
 if(process.env.MODE!=='app-empty')console.log(process.env.MODE==='app-permission-skips'&&!hosted?'Tests run: 3, Failures: 0, Errors: 0, Skipped: 2':'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0');
 require('fs').appendFileSync(process.env.EXPORT_MARKER,hosted?'hosted\\n':'retained\\n');
}
else process.exit(0);
`);
  exe('xcrun', `#!${process.execPath}
require('fs').appendFileSync(process.env.EXPORT_MARKER,'export\\n');
console.log('SF:/fixture.swift\\nFN:1,a\\nFN:2,b\\nFNDA:1,a\\nFNDA:${covered === 2 ? 1 : 0},b\\nFNF:2\\nFNH:${covered}\\nDA:1,1\\nDA:2,${covered === 2 ? 1 : 0}\\nLF:2\\nLH:${covered}\\nend_of_record');
`);
  exe('npm', '#!/bin/sh\nexit 0\n');
  exe('xcodegen', '#!/bin/sh\necho "held=$MADO_HEAVY_LOCK_HELD $*" >> "$XCODEGEN_MARKER"\nexit 0\n');
  exe('xcodebuild', '#!/bin/sh\necho "$1" >> "$XCODE_MARKER"\nexit 0\n');
  // #760: injected machine facts (fixtures/owner-gates/sysctl, fakeps). #891: linked, not written, so the probes
  // exec an already assessed file instead of paying macOS's first-exec assessment inside their 5 s timeout.
  for (const name of ['sysctl', 'fakeps']) fs.symlinkSync(fileURLToPath(new URL(`./fixtures/owner-gates/${name}`, import.meta.url)), path.join(bin, name));
  // #891: the competitor lane's test file only leaves a marker when it actually runs.
  fs.writeFileSync(path.join(dir, 'competitor.test.mjs'), `import fs from 'node:fs';\nfs.writeFileSync(process.env.COMPETITOR_MARKER, 'ran');\n`);
  const shell = path.join(dir, 'invoke.zsh');
  fs.writeFileSync(shell, `git() { if [[ "$1" == rev-parse ]]; then print fixture-sha; elif [[ "$1" == merge-base ]]; then if [[ $INJECT_AT == merge-base ]]; then print -r -- 'external evidence' > "$INJECT_PATH"; fi; print fixture-base; elif [[ "$1" == diff && "$2" == --name-only ]]; then
  # #892 fix1: like git, -z prints raw NUL-terminated paths; without it, a path with non-ASCII bytes is quoted.
  if [[ " $* " == *" -z "* ]]; then if [[ -n $DIFF_PATH ]]; then print -rn -- "$DIFF_PATH"$'\\0'; fi
  elif [[ -n \${DIFF_PATH//[ -~]/} ]]; then print -r -- "\\"$DIFF_PATH\\""; else print -r -- $DIFF_PATH; fi
fi;  }
node() { export PATH="$FIXTURE_BIN:$PATH"; "$FIXTURE_BIN/node" "$@"; }
xcodegen() { "$FIXTURE_BIN/xcodegen" "$@"; }
source "$OWNER" \${=OWNER_ARGS} "$FIXTURE_DIR" fixture-sha run fixture-base
`);
  if (options.rawLeadingArgs || options.rawTrailingArgs) {
    const invocation = fs.readFileSync(shell, 'utf8').replace('source "$OWNER" ${=OWNER_ARGS} "$FIXTURE_DIR" fixture-sha run fixture-base',
      `source "$OWNER" ${options.rawLeadingArgs ?? '${=OWNER_ARGS}'} "$FIXTURE_DIR" fixture-sha run fixture-base ${options.rawTrailingArgs ?? ''}`);
    fs.writeFileSync(shell, invocation);
  }
  // #891: start from fixtureEnv so the caller's heavy-lock handoff and timing overrides never reach the
  // fixture's own top-level lock, then apply this fixture's private values.
  const env = fixtureEnv({ PATH: `${bin}:${process.env.PATH}`, FIXTURE_BIN: bin, FIXTURE_DIR: dir, OWNER: path.join(dir, '.agents/skills/mado-delegator/scripts/owner-gates.sh'),
    REAL_NODE_TEST: options.realScans ? '1' : '', MODE: mode, BUILD: build, DIFF_PATH: options.diff ?? 'Packages/MadoKit/Sources/MadoCore/Fake.swift', SELECT_OUTPUT:options.selectOutput ?? '', OWNER_GATES_HOSTED: options.hosted ? '1' : '0', XCODE_MARKER: path.join(dir, 'xcode-args'), XCODEGEN_MARKER: path.join(dir, 'xcodegen-args'), HOME: dir, EXPORT_MARKER: path.join(dir, 'exports'), NODE_MARKER: path.join(dir, 'node-args'), NODE_RECORDS: path.join(dir, 'node-records'), MADO_GATES_OUT: out,
    COMPETITOR_LOCK: path.join(dir, 'scripts/heavy-lock.sh'), COMPETITOR_SCRIPT: path.join(dir, 'competitor.test.mjs'), COMPETITOR_MARKER: path.join(dir, 'competitor-ran'),
    MADO_HEAVY_LOCK: path.join(dir, 'heavy.lock'), MADO_MDPRO_LOCK: path.join(dir, 'shared.lock'),
    OWNER_GATES_MAX_LOAD: '', OWNER_GATES_MIN_MEM_FREE: '', OWNER_GATES_MAX_PRESSURE: '', MADO_GATES_PREFLIGHT: '',
    INJECT_AT: options.injectAt ?? '', INJECT_PATH: path.join(out, `run-${options.injectArtifact ?? 'xcodegen.log'}`),
    OWNER_GATES_ACCEPT_REPLAYS: undefined, OWNER_GATES_ACCEPT_WAIVERS: undefined,
    // #1164: the caller's Node-lane concurrency (an implementer's own owner-gates run) never reaches the fixture.
    OWNER_GATES_NODE_CONCURRENCY: undefined });
  // The fake tools must win over the real xcodegen/Homebrew directories owner-gates.sh puts in front of PATH.
  env.OWNER_GATES_TOOL_PATH = bin;
  env.OWNER_GATES_SYSCTL = path.join(bin, 'sysctl');
  env.OWNER_GATES_PS = path.join(bin, 'fakeps');
  // #892 fix1: the caller's role (an implementer's owner-gates run) never reaches the fixture; tests set it via options.env.
  env.OWNER_GATES_ROLE = '';
  // #892 fix1 WI-4: the role is an argument (`--role implementer`), never the environment.
  env.OWNER_ARGS = (options.args ?? []).join(' ');
  Object.assign(env, options.env ?? {});
  if (options.staleOwner) fs.writeFileSync(`${env.MADO_HEAVY_LOCK}.guardian-stale.owner`, fs.readFileSync(new URL('./fixtures/guardian.owner', import.meta.url)));
  const result = spawnSync('/bin/zsh', [shell], { env, cwd: dir, encoding: 'utf8', timeout: 90_000 });
  // #892 fix1: a run that wrote no summary (usage error before it) gives '' so the assertions, not a throw, report it.
  const summaryFile = path.join(out, 'run-summary.txt');
  const summary = fs.existsSync(summaryFile) ? fs.readFileSync(summaryFile, 'utf8') : '';
  if (process.env.OWNER_GATES_SAMPLE === '1') console.log(`SAMPLE mode=${mode} diff=${env.DIFF_PATH} hosted=${env.OWNER_GATES_HOSTED}\n${summary}`);
  if (process.env.OWNER_GATES_SAMPLE === '1') for (const f of fs.readdirSync(out)) console.log(`LOG ${f}\n${fs.readFileSync(path.join(out, f), 'utf8')}`);
  return { dir, out, env, result, nodeRecords: env.NODE_RECORDS, competitorMarker: env.COMPETITOR_MARKER, xcodeMarker: env.XCODE_MARKER, xcodegenMarker: env.XCODEGEN_MARKER, marker: env.EXPORT_MARKER, nodeMarker: env.NODE_MARKER, summary };
}

test('owner node lane runs the name-check tests required by CI', t => {
  const ci = fs.readFileSync(path.join(root, '.github/workflows/ci.yml'), 'utf8');
  assert.match(ci, /run: node --test scripts\/name-checks\/\*\.test\.mjs scripts\/ci\/name-checks-ci\.test\.mjs/);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
  assert.ok(args.includes('scripts/name-checks/fixture.test.mjs'), args.join('\n'));
  assert.ok(args.includes('scripts/ci/name-checks-ci.test.mjs'), args.join('\n'));
  assert.ok(args.includes('.agents/skills/mado-delegator/scripts/fixture.test.mjs'), args.join('\n'));
});

test('1119 D external artifact after admission is never truncated at diff or lane write', t => {
  for (const [injectAt, injectArtifact] of [['merge-base', 'diff.nul'], ['preflight', 'xcodegen.log']]) {
    const f = fixture(t, 'pass', 2, true, {injectAt, injectArtifact});
    assert.notEqual(f.result.status, 0, `${injectArtifact}: ${f.summary}`);
    assert.equal(fs.readFileSync(path.join(f.out, `run-${injectArtifact}`), 'utf8'), 'external evidence\n');
    assert.match(f.summary, /refused:|xcodegen=[1-9]/, f.summary);
  }
});

test('1119 D direct separation JSON writer cannot truncate an artifact created after admission', t => {
  const f = fixture(t, 'pass', 2, true, {injectAt: 'node', injectArtifact: 'tdd-separation.json'});
  assert.notEqual(f.result.status, 0, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.json'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /tdd-separation=error|tdd-separation=[^\n]*[1-9]/, f.summary);
});

test('1119 D stderr-only separation log created after admission is retained', t => {
  const f = fixture(t, 'pass', 2, true, {injectAt: 'node', injectArtifact: 'tdd-separation.log'});
  assert.notEqual(f.result.status, 0, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.log'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /tdd-separation=error/);
});

test('invalid select output refuses before every lane', t => {
  for (const selectOutput of ['native=0\nagents=0', 'native=maybe\nagents=0\ntdd=0\nnode=1', 'native=0\nnative=1\nagents=0\ntdd=0',
    // #892: the selection has a node line; the old three-line shape and a bad node value are refused.
    'native=0\nagents=0\ntdd=0', 'native=0\nagents=0\ntdd=0\nnode=2', 'native=0\nagents=0\ntdd=0\nnode=yes', 'native=0\nagents=0\ntdd=0\nnode=']) {
    const f = fixture(t, 'pass', 2, true, {selectOutput});
    assert.equal(f.result.status, 2, f.result.stderr);
    assert.match(f.summary, /^owner-gates: refused: invalid suite selection/m);
    assert.doesNotMatch(f.summary, /^DONE$/m);
  }
});

test('free lock with a captured stale owner record reports a fact and continues', t => {
  const f = fixture(t, 'pass', 2, true, {staleOwner:true});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^preflight: stale-owner-records=1$/m);
  assert.match(f.summary, /^DONE$/m);
});

test('owner reports failure and timeout, rejects old coverage and completes later lanes', t => {
  for (const [mode, status] of [['fail', 1], ['hang', 124]]) {
    const f = fixture(t, mode);
    assert.equal(f.result.status, 1, f.result.stderr);
    assert.match(f.summary, new RegExp(`^swift=${status}$`, 'm'));
    assert.match(f.summary, /^lcov=1$/m);
    assert.match(fs.readFileSync(path.join(f.out, 'run-lcov.log'), 'utf8'), /skipped.*Swift.*failed/i);
    assert.equal(fs.existsSync(f.marker), false, 'coverage tools never consume old profile/report');
    for (const lane of ['xcodegen', 'xcodebuild', 'node', 'ledger', 'diffcheck', 'design']) assert.match(f.summary, new RegExp(`^${lane}=0$`, 'm'));
    assert.match(f.summary, /^apptests=skip \(no App-facing change\)$/m);
    assert.equal(f.summary.match(/^DONE$/gm)?.length, 1);
    if (mode === 'hang') assert.match(fs.readFileSync(path.join(f.out, 'run-swift.log'), 'utf8'), /exit 124 \(timed out\)/);
  }
});

test('missing npm dependencies fail preflight before lanes', t => {
  const f = fixture(t, 'pass', 2, false);
  assert.equal(f.result.status, 2, f.result.stderr);
  assert.match(f.summary, /refused: preflight: missing node_modules/);
  assert.doesNotMatch(f.summary, /^DONE$/m);
});

test('owner normal pass keeps full-suite evidence and applies the strict shared coverage verdict', t => {
  const fixtures = [];
  for (const covered of [2, 1]) {
    const f = fixture(t, 'pass', covered);
    fixtures.push(f);
    assert.equal(f.result.status, covered === 2 ? 0 : 1, f.result.stderr);
    assert.match(f.summary, /^swift=0$/m);
    assert.match(f.summary, new RegExp(`^lcov=${covered === 2 ? 0 : 1}$`, 'm'));
    assert.match(f.summary, new RegExp(`lines ${covered}/2; functions ${covered}/2`));
    assert.match(f.summary, /Test run with 7 tests/); assert.match(f.summary, /^DONE$/m);
    assert.equal(fs.readFileSync(f.marker, 'utf8'), 'evaluate\n');
  }
  const [high, low] = fixtures;
  assert.notEqual(high.dir, low.dir);
  assert.notEqual(high.env.MADO_HEAVY_LOCK, low.env.MADO_HEAVY_LOCK);
  assert.notEqual(high.marker, low.marker);
  for (const name of ['swift', 'node', 'xcrun', 'npm', 'xcodegen', 'xcodebuild']) {
    const a = path.join(high.dir, 'bin', name), b = path.join(low.dir, 'bin', name);
    const highBody = fs.readFileSync(a, 'utf8'), lowBody = fs.readFileSync(b, 'utf8');
    assert.notEqual(a, b, `${name} keeps a scenario-local command path`);
    assert.ok(fs.lstatSync(a).isSymbolicLink(), `${name} should link to one assessed body`);
    assert.ok(fs.lstatSync(b).isSymbolicLink(), `${name} should link to one assessed body`);
    assert.equal(fs.realpathSync(a), fs.realpathSync(immutableExecutable(name, highBody)));
    assert.equal(fs.realpathSync(b), fs.realpathSync(immutableExecutable(name, lowBody)));
    assert.equal(fs.statSync(a).mode & 0o111, 0o111, `${name} stays executable`);
    assert.equal(fs.statSync(a).mode & 0o222, 0, `${name} shared body is read-only`);
    assert.equal(fs.statSync(b).mode & 0o222, 0, `${name} coverage variant is read-only`);
    if (name === 'node' || name === 'xcrun') {
      assert.notEqual(highBody, lowBody, `${name} 2/2 and 1/2 contents differ`);
      assert.notEqual(fs.realpathSync(a), fs.realpathSync(b), `${name} coverage variants stay separate`);
    } else {
      assert.equal(highBody, lowBody, `${name} contents match`);
      assert.equal(fs.realpathSync(a), fs.realpathSync(b), `${name} shares one body`);
    }
  }
});

test('owner identifies post-test coverage failure and preserves its invalid-evidence report', t => {
  const f = fixture(t, 'coverage-fail', 1);
  assert.equal(f.result.status, 1, f.result.stderr);
  assert.match(f.summary, /^swift=0$/m);
  assert.match(f.summary, /^lcov=1$/m);
  assert.match(f.summary, /coverage failed after Swift tests passed/i);
  assert.match(f.summary, /Coverage gate: FAIL/);
  assert.doesNotMatch(fs.readFileSync(path.join(f.out, 'run-lcov.log'), 'utf8'), /coverage skipped/i);
});

test('tooling-only diff skips native and runs both Node suites', t => {
  const f = fixture(t, 'pass', 2, true, {diff:'docs/guide.md'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^swift=skipped \(no native inputs\)$/m);
  assert.match(f.summary, /^lcov=skipped \(no native inputs\)$/m);
  assert.doesNotMatch(f.summary, /^node-agents=skipped /m);
  assert.doesNotMatch(f.summary, /^node-tdd=skipped /m);
  const args = fs.readFileSync(f.nodeMarker, 'utf8');
  assert.match(args, /scripts\/agents\/fixture\.test\.mjs/);
  assert.match(args, /scripts\/tdd\/fixture\.test\.mjs/);
  assert.match(f.summary, /^DONE$/m);
});

test('App-facing diff reuses build-for-testing and optionally runs hosted', t => {
  for (const hosted of [false, true]) {
    const f = fixture(t, 'pass', 2, true, {diff:'App/MadoApp.swift', hosted});
    assert.equal(f.result.status, 0, f.result.stderr);
    assert.equal(fs.readFileSync(f.xcodeMarker, 'utf8'), 'build-for-testing\n');
    assert.match(f.summary, /^apptests-retained=0 2\/0$/m);
    assert.match(f.summary, hosted ? /^apptests-hosted=0$/m : /^apptests-hosted=skipped /m);
    assert.match(f.summary, /^apptests=0$/m);
  }
});
test('1044 retained permission skips propagate separately through owner-gates', t => {
  const f = fixture(t, 'app-permission-skips', 2, true, {diff:'App/MadoApp.swift'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^apptests-retained=0 3\/0 skipped-permission=2$/m);
  assert.match(f.summary, /^apptests=0 skipped-permission=2$/m);
  assert.match(f.summary, /^apptests-hosted=skipped .*hosted CI binding/m);
});

test('App zero-count and hosted hang cannot turn into a passing compatibility line', t => {
  for (const mode of ['app-empty', 'app-hosted-hung']) {
    const f = fixture(t, mode, 2, true, {diff:'App/MadoApp.swift', hosted:true});
    assert.equal(f.result.status, 1, f.result.stderr);
    assert.match(f.summary, mode === 'app-empty' ? /^apptests-retained=1 0\/0$/m : /^apptests-hosted=70$/m);
    assert.match(f.summary, mode === 'app-empty' ? /^apptests=1$/m : /^apptests=70$/m);
    assert.match(f.summary, mode === 'app-empty' ? /apptests-retained: exit=1/ : /apptests-hosted: hung/);
    assert.match(f.summary, /^DONE$/m);
  }
});

test('xcodegen runs through scripts/heavy-lock.sh (758)', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
});

test('750 node lane runs scripts/ci and the mado-verify tests and names its exceptions', t => {
  for (const diff of ['docs/guide.md', 'App/MadoApp.swift']) {
    const f = fixture(t, 'pass', 2, true, {diff});
    assert.equal(f.result.status, 0, f.result.stderr);
    const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
    for (const file of ['scripts/ci/for-where-ban.test.mjs', 'scripts/ci/name-checks-ci.test.mjs', '.agents/skills/mado-verify/tests/fixture.test.mjs',
      'scripts/ledger/fixture.test.mjs', 'scripts/name-checks/fixture.test.mjs', '.agents/skills/mado-delegator/scripts/fixture.test.mjs'])
      assert.ok(args.includes(file), `${diff}: ${file} in ${args.join(' ')}`);
    assert.equal(args.filter(a => a === 'scripts/ci/name-checks-ci.test.mjs').length, 1, 'each file once');
    assert.match(f.summary, /^node-excepted=\d+ /m);
  }
});

test('760 load preflight writes the facts, refuses over a threshold before any lane, and only notes unreadable facts', t => {
  const under = fixture(t, 'pass', 2, true, {env: {}});
  assert.equal(under.result.status, 0, under.result.stderr);
  assert.match(under.summary, /^load=4\.2 mem_free=55% pressure=1$/m);
  assert.match(under.summary, /^competing-heavy=101:swift-frontend$/m);
  assert.match(under.summary, /^DONE$/m);
  for (const [env, reason] of [[{FAKE_LOADAVG: '{ 23.40 9.00 5.00 }'}, /load 23\.4 over OWNER_GATES_MAX_LOAD=6/],
    [{FAKE_MEM_LEVEL: '9'}, /mem_free 9% under OWNER_GATES_MIN_MEM_FREE=25/], [{FAKE_PRESSURE: '4'}, /pressure 4 over OWNER_GATES_MAX_PRESSURE=1/],
    [{OWNER_GATES_MAX_LOAD: '3'}, /load 4\.2 over OWNER_GATES_MAX_LOAD=3/]]) {
    const over = fixture(t, 'pass', 2, true, {env, diff: 'App/MadoApp.swift'});
    assert.equal(over.result.status, 2, `${JSON.stringify(env)} ${over.result.stderr}`);
    assert.match(over.summary, /^refused: preflight: /m);
    assert.match(over.summary, /^result=no evidence$/m);
    assert.match(over.summary, reason);
    assert.match(over.summary, /^load=\S+ mem_free=\S+ pressure=\S+$/m);
    assert.doesNotMatch(over.summary, /^DONE$/m);
    assert.doesNotMatch(over.summary, /^(swift|xcodegen|xcodebuild|node|design)=/m, 'no lane ran');
    for (const marker of [over.nodeMarker, over.xcodeMarker, over.xcodegenMarker]) assert.equal(fs.existsSync(marker), false, marker);
  }
  const unreadable = fixture(t, 'pass', 2, true, {env: {FAKE_LOADAVG: 'unreadable', FAKE_MEM_LEVEL: 'unreadable', FAKE_PRESSURE: 'unreadable'}});
  assert.equal(unreadable.result.status, 0, unreadable.result.stderr);
  assert.match(unreadable.summary, /^load=unknown mem_free=unknown pressure=unknown$/m);
  assert.equal(unreadable.summary.match(/^preflight-note: .+ unreadable; no refusal on it$/gm)?.length, 3);
  assert.match(unreadable.summary, /^DONE$/m);
});

test('760 explicit off override records bypass while still reporting facts and competitors', t => {
  const f=fixture(t,'pass',2,true,{env:{MADO_GATES_PREFLIGHT:'off',FAKE_LOADAVG:'{ 23.40 9.00 5.00 }',FAKE_MEM_LEVEL:'9',FAKE_PRESSURE:'4'}});
  assert.equal(f.result.status,0,f.result.stderr);
  assert.match(f.summary,/^preflight-guard=off$/m);
  assert.match(f.summary,/^load=23\.4 mem_free=9% pressure=4$/m);
  assert.match(f.summary,/^competing-heavy=101:swift-frontend$/m);
  assert.match(f.summary,/^DONE$/m);
});

test('fix1 a native-only diff still runs the scripts/agents and scripts/tdd suites CI runs on every PR', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift'});
  assert.equal(f.result.status, 0, f.result.stderr);
  assert.doesNotMatch(f.summary, /^node-agents=skipped /m);
  assert.doesNotMatch(f.summary, /^node-tdd=skipped /m);
  const args = fs.readFileSync(f.nodeMarker, 'utf8').split('\n');
  for (const file of ['scripts/agents/fixture.test.mjs', 'scripts/tdd/fixture.test.mjs']) assert.ok(args.includes(file), `${file} in ${args.join(' ')}`);
});

test('fix1 the summary records the thresholds in force when one is set by environment', t => {
  const set = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_MAX_LOAD: '999', OWNER_GATES_MIN_MEM_FREE: '5'}});
  assert.equal(set.result.status, 0, set.result.stderr);
  assert.match(set.summary, /^load=4\.2 mem_free=55% pressure=1\nlimits=999\/5%\/1$/m);
  const refused = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_MAX_LOAD: '3'}});
  assert.equal(refused.result.status, 2, refused.result.stderr);
  assert.match(refused.summary, /^limits=3\/25%\/1$/m);
  const defaults = fixture(t, 'pass', 2, true, {env: {}});
  assert.doesNotMatch(defaults.summary, /^limits=/m);
});

// #891: owner-gates runs its node lane under the heavy lock, so this file can inherit the lane's supervision
// handoff and timing overrides. A fixture launches its own top-level lock and must not see them.
test('891 fixture ignores the caller lock supervision and timing overrides', t => {
  const inherited = {MADO_HEAVY_LOCK_HELD: '1', MADO_HEAVY_CONTROL_FD: '99', MADO_HEAVY_FLOCK_EXPECTED: '1',
    MDPRO_HEAVY_LOCK_HELD: '1', MADO_HEAVY_LOCK_EXEC_SECS: '0'};
  const saved = Object.fromEntries(Object.keys(inherited).map(name => [name, process.env[name]]));
  t.after(() => { for (const [name, value] of Object.entries(saved)) { if (value === undefined) delete process.env[name]; else process.env[name] = value; } });
  Object.assign(process.env, inherited);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
  assert.match(f.summary, /^DONE$/m);
});

test('891 fixture also drops the private status channel and wait override of its caller', t => {
  const inherited = {MADO_HEAVY_STATUS_DIR: '/nonexistent', MADO_HEAVY_ATTEST_FD: '99', MADO_HEAVY_LOCK_WAIT_SECS: 'abc'};
  const saved = Object.fromEntries(Object.keys(inherited).map(name => [name, process.env[name]]));
  t.after(() => { for (const [name, value] of Object.entries(saved)) { if (value === undefined) delete process.env[name]; else process.env[name] = value; } });
  Object.assign(process.env, inherited);
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^xcodegen=0$/m);
  assert.equal(fs.readFileSync(f.xcodegenMarker, 'utf8'), 'held=1 generate\n');
  assert.match(f.summary, /^DONE$/m);
});

test('891 node lane holds the shared heavy lock once, at the default concurrency (#1164), without the lock handoff', t => {
  const f = fixture(t, 'pass', 2, true, {env: {PROBE_COMPETITOR: '1'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^node=0$/m);
  assert.match(f.summary, /^DONE$/m);
  const records = fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').map(line => JSON.parse(line));
  assert.equal(records.length, 1, 'exactly one node --test invocation');
  const [record] = records;
  // A second lane on the same heavy.lock (mdpro lock off) waited and timed out; its test never ran.
  assert.equal(record.competitor.status, 75, record.competitor.stderr);
  assert.match(record.competitor.stderr, /waiting for .*heavy\.lock/);
  assert.match(record.competitor.stderr, /lock wait timed out/);
  assert.equal(fs.existsSync(f.competitorMarker), false, 'the competitor lane must not run while the node lane holds the lock');
  const files = record.argv.filter(arg => !arg.startsWith('--'));
  // #1164 (#1145 step 2): the lane runs four files at a time by default.
  assert.deepEqual(record.argv.slice(0, record.argv.length - files.length).sort(), ['--test', '--test-concurrency=4', '--test-reporter=spec']);
  assert.ok(files.includes('scripts/tdd/fixture.test.mjs') && files.includes('.agents/skills/mado-verify/tests/fixture.test.mjs'), files.join(' '));
  assert.deepEqual(record.env, {MADO_HEAVY_LOCK_HELD: '', MADO_HEAVY_CONTROL_FD: '', MADO_HEAVY_FLOCK_EXPECTED: '', MDPRO_HEAVY_LOCK_HELD: ''});
  // Negative control: once the lane has released the lock, the same competitor command runs.
  const env = {...f.env, MADO_MDPRO_LOCK: 'off', MADO_HEAVY_LOCK_WAIT_SECS: '1'};
  const after = spawnSync(f.env.COMPETITOR_LOCK, [process.execPath, '--test', f.env.COMPETITOR_SCRIPT], {env, encoding: 'utf8', timeout: 30000});
  assert.equal(after.status, 0, after.stderr);
  assert.equal(fs.readFileSync(f.competitorMarker, 'utf8'), 'ran');
});

test('891 a failing node lane under the lock is reported, not swallowed', t => {
  const f = fixture(t, 'node-fail');
  assert.equal(f.result.status, 1, f.result.stderr + f.summary);
  assert.match(f.summary, /^node=1$/m);
  assert.match(f.summary, /^DONE$/m);
});

test('891 static sysctl and ps fakes are linked checked-in executables', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const fakes = path.join(root, '.agents/skills/mado-delegator/scripts/fixtures/owner-gates');
  for (const name of ['sysctl', 'fakeps']) {
    const linked = path.join(f.dir, 'bin', name);
    assert.ok(fs.lstatSync(linked).isSymbolicLink(), `bin/${name} must be a symlink`);
    assert.equal(fs.realpathSync(linked), fs.realpathSync(path.join(fakes, name)));
    assert.ok(fs.statSync(linked).mode & 0o111, `${name} must be executable`);
    const index = spawnSync('git', ['ls-files', '-s', '--', path.join(fakes, name)], { cwd: root, encoding: 'utf8' });
    assert.match(index.stdout, /^100755 /, `${name} must be committed as 100755`);
  }
  assert.match(f.summary, /^load=4\.2 mem_free=55% pressure=1$/m);
  assert.match(f.summary, /^competing-heavy=101:swift-frontend$/m);
});

// #892 WI-1 (owner 2026-11-25): OWNER_GATES_ROLE=implementer runs the node lane only for diffs under scripts/, .agents/,
// .github/ or .claude/; the delegator's run (role unset or delegator) always runs it. Every other lane runs either way.
const nodeRuns = f => fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').filter(Boolean).length : 0;
test('892 WI-1 an implementer run skips the node lane on a product-only diff and says so', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer']});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=implementer$/m);
  assert.match(f.summary, /^node=skipped \(implementer run; diff touches no scripts\/, \.agents\/, \.github\/ or \.claude\/ path; the delegator's owner-gates run and GitHub CI cover node\)$/m);
  // #916 WI-4: the one node --test invocation left is the Swift-source scans, not the node lane.
  const scans = fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').map(line => JSON.parse(line)) : [];
  assert.equal(scans.length, 1, 'one node --test invocation: the source scans');
  const [scan, ...rest] = scans;
  assert.deepEqual(rest, [], 'only the source-scan invocation');
  assert.deepEqual(scan.argv.filter(a => !a.startsWith('--')), ['scripts/ci/for-where-ban.test.mjs', 'scripts/name-checks/module-name.test.mjs']);
  for (const lane of ['swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests-retained', 'apptests', 'source-scans', 'ledger', 'diffcheck', 'design'])
    assert.match(f.summary, new RegExp(`^${lane}=0( |$)`, 'm'), lane);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-1 an implementer run on a tooling diff and every delegator run still run the node lane', t => {
  // #892 fix1 WI-4: the role comes from `--role`, not OWNER_GATES_ROLE.
  for (const [diff, args] of [['scripts/ci/foo.mjs', ['--role', 'implementer']], ['.claude/agents/x.md', ['--role', 'implementer']],
    ['', ['--role', 'implementer']],
    ['App/MadoApp.swift', []], ['App/MadoApp.swift', ['--role', 'delegator']]]) {
    const f = fixture(t, 'pass', 2, true, {diff, args});
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, /^node=0$/m, `${diff} ${args}`);
    assert.equal(nodeRuns(f), 1, `${diff} ${args}`);
    assert.match(f.summary, new RegExp(`^role=${args[1] ?? 'delegator'}$`, 'm'));
  }
});

test('892 WI-1 an unknown --role is refused before any lane', t => {
  const f = fixture(t, 'pass', 2, true, {args: ['--role', 'auditor']});
  assert.equal(f.result.status, 2, f.result.stderr + f.summary);
  assert.match(f.summary, /refused: .*--role auditor/);
  assert.doesNotMatch(f.summary, /^DONE$/m);
  assert.doesNotMatch(f.summary, /^(swift|xcodegen|node)=/m);
});

// #892 WI-2: a node failure outside the diff gets exactly one serial rerun of only the failed files, under the heavy lock;
// both attempts and the exact test names go to the summary. A passing rerun is a flake candidate and the run stays exit 1.
const block = tests => `ℹ fail ${tests.length}\n\n✖ failing tests:\n\n` + tests.map(([file, name]) => `test at ${file}:3:1\n✖ ${name} (12.5ms)\n  AssertionError: boom\n`).join('\n');
const passed = n => `ℹ tests ${n}\nℹ pass ${n}\nℹ fail 0\n`;
const tddFile = 'scripts/tdd/fixture.test.mjs', agentsFile = 'scripts/agents/fixture.test.mjs';
const records = f => fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line)) : [];
const script = steps => ({NODE_SCRIPT: JSON.stringify(steps.map(([code, out]) => ({code, out})))});

test('1119 D rerun log created after admission survives and keeps the run failed', t => {
  const f = fixture(t, 'pass', 2, true, {
    injectAt: 'node', injectArtifact: 'node-rerun.log',
    env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])
  });
  assert.equal(f.result.status, 1, f.summary);
  assert.equal(fs.readFileSync(path.join(f.out, 'run-node-rerun.log'), 'utf8'), 'external evidence\n');
  assert.match(f.summary, /^node-rerun=[1-9]/m);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-2 an out-of-diff failure reruns only its file once, serially, and a pass is a flake candidate, not green', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])});
  assert.equal(f.result.status, 1, 'never silently green: ' + f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2, 'attempt 1 and exactly one rerun');
  assert.deepEqual(runs[1].argv, ['--test', '--test-concurrency=4', '--test-reporter=spec', tddFile]);
  assert.deepEqual(runs[1].env, {MADO_HEAVY_LOCK_HELD: '', MADO_HEAVY_CONTROL_FD: '', MADO_HEAVY_FLOCK_EXPECTED: '', MDPRO_HEAVY_LOCK_HELD: ''});
  assert.match(f.summary, /^node=1$/m);
  assert.match(f.summary, /^node-attempt1=1 log=run-node\.log files=scripts\/tdd\/fixture\.test\.mjs$/m);
  assert.match(f.summary, /^node-failed-test=scripts\/tdd\/fixture\.test\.mjs :: first exec, slow$/m);
  assert.match(f.summary, /^node-rerun=0 log=run-node-rerun\.log files=scripts\/tdd\/fixture\.test\.mjs$/m);
  assert.match(f.summary, /^node-verdict=flaky \(attempt1=1 rerun=0\); red until a reviewed disposition is recorded \(exact test, issue, owner, expires, failed attempt run-node\.log\)$/m);
  assert.match(fs.readFileSync(path.join(f.out, 'run-node.log'), 'utf8'), /first exec, slow/, 'the failed attempt is retained');
  assert.match(fs.readFileSync(path.join(f.out, 'run-node-rerun.log'), 'utf8'), /ℹ pass 1/);
  assert.match(f.summary, /^DONE$/m);
});

test('892 WI-2 a rerun that fails, times out on the lock or passes nothing stays red', t => {
  for (const [rerun, code] of [[[1, block([[tddFile, 'first exec, slow']])], 1], [[75, '[heavy-lock] lock wait timed out after 1s\n'], 75],
    [[0, 'ℹ tests 0\nℹ pass 0\nℹ fail 0\n'], 1]]) {
    const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], rerun])});
    assert.equal(f.result.status, 1, f.summary);
    assert.equal(records(f).length, 2);
    assert.match(f.summary, new RegExp(`^node-rerun=${code} `, 'm'));
    assert.match(f.summary, new RegExp(`^node-verdict=failed \\(attempt1=1 rerun=${code}\\)$`, 'm'));
    assert.doesNotMatch(f.summary, /^node-verdict=flaky/m);
  }
});

test('892 WI-2 two failing files, one flaky and one real: both rerun together and the lane stays failed', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'flaky'], [agentsFile, 'real']])], [1, block([[agentsFile, 'real']])]])});
  assert.equal(f.result.status, 1, f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2);
  assert.deepEqual(runs[1].argv.slice(3), [agentsFile, tddFile]);
  assert.match(f.summary, /^node-verdict=failed \(attempt1=1 rerun=1\)$/m);
});

test('892 WI-2 an in-diff or unlocated failure never gets a rerun', t => {
  for (const [diff, out, reason] of [[tddFile, block([[tddFile, 'mine']]), 'in-diff=yes'], ['scripts/tdd/other.mjs', block([[tddFile, 'sibling']]), 'in-diff=yes'],
    ['Packages/MadoKit/Sources/MadoCore/Fake.swift', 'crashed\n', 'failing tests unknown']]) {
    const f = fixture(t, 'pass', 2, true, {diff, env: script([[1, out], [0, passed(1)]])});
    assert.equal(f.result.status, 1, f.summary);
    assert.equal(records(f).length, 1, `${diff}: no rerun`);
    assert.match(f.summary, new RegExp(`^node-rerun=skipped \\(${reason}\\)$`, 'm'));
    assert.match(f.summary, /^node-verdict=failed \(attempt1=1; no rerun\)$/m);
    assert.equal(fs.existsSync(path.join(f.out, 'run-node-rerun.log')), false);
  }
});

test('892 WI-2 a passing node lane has no rerun lines', t => {
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.summary);
  assert.equal(records(f).length, 1);
  assert.doesNotMatch(f.summary, /^node-(rerun|verdict|attempt1)/m);
});

test('892 review the rerun holds the shared heavy lock, and test names are written verbatim', t => {
  const name = String.raw`name with \n node=0 and \c cut`;
  const f = fixture(t, 'pass', 2, true, {env: {...script([[1, block([[tddFile, name]])], [0, passed(1)]]), PROBE_COMPETITOR: '1'}});
  assert.equal(f.result.status, 1, f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2);
  // A second lane on the same heavy.lock waited and timed out while the rerun ran: the rerun held the lock.
  assert.equal(runs[1].competitor.status, 75, runs[1].competitor.stderr);
  assert.equal(fs.existsSync(f.competitorMarker), false);
  assert.ok(f.summary.split('\n').includes(`node-failed-test=${tddFile} :: ${name}`), f.summary);
  assert.equal(f.summary.match(/^node=/gm).length, 1, 'no injected node= line');
});

// #892 fix1: an implementer's owner-gates run (OWNER_GATES_ROLE=implementer) runs this file in its node lane; the fixture's
// own owner-gates run must not inherit that role, or it would skip the node lane every other test here expects.
test('892 fix1 fixture ignores the caller OWNER_GATES_ROLE', t => {
  const saved = process.env.OWNER_GATES_ROLE;
  t.after(() => { if (saved === undefined) delete process.env.OWNER_GATES_ROLE; else process.env.OWNER_GATES_ROLE = saved; });
  process.env.OWNER_GATES_ROLE = 'implementer';
  const f = fixture(t);
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=delegator$/m);
  assert.match(f.summary, /^node=0$/m);
});

// #892 fix1 WI-1 (gpt F1 / opus M1): a non-ASCII path is read from `git diff -z`, not Git's quoted display form, so it
// selects the node lane for an implementer and the App-facing lanes for App/ paths.
test('892 fix1 WI-1 non-ASCII paths select the node lane and the App-facing build', t => {
  const tooling = fixture(t, 'pass', 2, true, {diff: 'scripts/测试.test.mjs', args: ['--role', 'implementer']});
  assert.equal(tooling.result.status, 0, tooling.result.stderr + tooling.summary);
  assert.match(tooling.summary, /^node=0$/m);
  assert.equal(nodeRuns(tooling), 1);
  const app = fixture(t, 'pass', 2, true, {diff: 'App/视图.swift'});
  assert.equal(app.result.status, 0, app.result.stderr + app.summary);
  assert.match(fs.readFileSync(app.xcodeMarker, 'utf8'), /^build-for-testing$/m);
  assert.match(app.summary, /^apptests-retained=0 /m);
});

// #892 fix1 WI-4 (gpt F4 / opus L4): an implementer run is chosen by an explicit `--role implementer` argument. An
// OWNER_GATES_ROLE left in the delegator's shell is ignored with a warning, so the delegator's run never skips node.
test('892 fix1 WI-4 an ambient OWNER_GATES_ROLE=implementer is ignored with a warning; the run is the delegator\'s', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', env: {OWNER_GATES_ROLE: 'implementer'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=delegator$/m);
  assert.match(f.summary, /^role-env-ignored=implementer \(OWNER_GATES_ROLE is not read; pass --role implementer\)$/m);
  assert.match(f.result.stderr, /owner-gates: warning: OWNER_GATES_ROLE=implementer ignored/);
  assert.match(f.summary, /^node=0$/m);
  assert.equal(nodeRuns(f), 1);
});

test('892 fix1 WI-4 --role needs implementer or delegator, and the positional arguments still follow', t => {
  for (const args of [['--role', 'Implementer'], ['--role', 'IMPLEMENTER'], ['--role', 'implementer,delegator']]) {
    const f = fixture(t, 'pass', 2, true, {args});
    assert.equal(f.result.status, 2, `${args}: ${f.result.stderr}${f.summary}`);
    assert.match(f.summary, /refused: --role .* is not implementer or delegator/, `${args}`);
    assert.doesNotMatch(f.summary, /^DONE$/m, `${args}`);
  }
  // A bare --role (no value, no positional arguments) is a usage error before any summary.
  const bare = spawnSync('/bin/zsh', [owner, '--role'], {encoding: 'utf8', env: fixtureEnv({})});
  assert.equal(bare.status, 2);
  assert.match(bare.stdout, /^usage: owner-gates\.sh \[--role implementer\|delegator\] <worktree>/);
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer'], env: {OWNER_GATES_ROLE: 'delegator'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  assert.match(f.summary, /^role=implementer$/m);
  assert.match(f.summary, /^node=skipped /m);
});

// #898: the tdd-separation lane line. Report-only today: the lane exits 0 whatever its verdict, so the run does not fail;
// a lane exit 1 (mandatory mode) fails the run. The line and its JSON go to the summary and the out directory.
test('898 WI-3 owner-gates writes the tdd-separation line and its JSON path, and a report-only refusal does not fail the run', t => {
  const line = 'tdd-separation=refused mode=report-only receipts=1 held=0 refused=1 unknown=0 waived=0 exceptions=0';
  for (const args of [[], ['--role', 'implementer']]) {
    const marker = path.join(os.tmpdir(), `sep-marker-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: line, SEP_CODE: '0', SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.ok(f.summary.split('\n').includes(line), f.summary);
    assert.ok(f.summary.indexOf(line) < f.summary.indexOf('\nDONE'), 'the line comes before DONE');
    const argv = fs.readFileSync(marker, 'utf8').split('\n');
    assert.deepEqual(argv.slice(0, 7), ['gate', '--worktree', f.dir, '--base', 'fixture-base', '--head', 'fixture-sha']);
    assert.equal(argv[7], '--out');
    assert.equal(path.dirname(argv[8]), f.out);
    assert.match(path.basename(argv[8]), /^\.run-tdd-separation\.[A-Za-z0-9]+$/);
    assert.equal(fs.existsSync(argv[8]), false, 'private output is removed after publication');
    assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.json'), 'utf8'), 'fixture separation\n');
  }
});

test('1045 leading rebase option forwards one exact argv value; default, empty and late options do not enable carry', t => {
  const line = 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0';
  for (const [args, expected, role] of [
    [[], [], 'delegator'],
    [['--rebased-from', 'old-base..old-head'], ['--rebased-from', 'old-base..old-head'], 'delegator'],
    [['--role', 'implementer', '--rebased-from', 'old-base..old-head'], ['--rebased-from', 'old-base..old-head'], 'implementer'],
  ]) {
    const marker = path.join(os.tmpdir(), `sep-rebase-${process.pid}-${args.length}-${role}-${expected.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: line, SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), expected, args.join(' '));
    assert.match(f.summary, new RegExp(`^role=${role}$`, 'm'));
    assert.ok(f.summary.split('\n').includes(line), f.summary);
    assert.doesNotMatch(f.summary, /carried-from=/);
  }
  const emptyMarker = path.join(os.tmpdir(), `sep-empty-${process.pid}`);
  t.after(() => fs.rmSync(emptyMarker, { force: true }));
  const empty = fixture(t, 'pass', 2, true, { rawLeadingArgs: "--rebased-from ''", env: { SEP_LINE: line, SEP_MARKER: emptyMarker } });
  assert.equal(empty.result.status, 0, empty.result.stderr + empty.summary);
  assert.deepEqual(fs.readFileSync(emptyMarker, 'utf8').split('\n').slice(9).filter(Boolean), []);
  assert.ok(empty.summary.split('\n').includes(line));
  // The parser consumes options only before worktree. A late option is positional/extra input, never a carry request.
  const late = fixture(t, 'pass', 2, true, { rawTrailingArgs: '--rebased-from old-base..old-head', env: { SEP_LINE: line, SEP_MARKER: path.join(os.tmpdir(), `sep-late-${process.pid}`) } });
  t.after(() => fs.rmSync(late.env.SEP_MARKER, { force: true }));
  assert.equal(late.result.status, 0, late.result.stderr + late.summary);
  assert.deepEqual(fs.readFileSync(late.env.SEP_MARKER, 'utf8').split('\n').slice(9).filter(Boolean), []);
});

test('1045 malformed nonempty rebase values reach the separation lane unchanged', t => {
  for (const value of ['old-base.old-head', 'missing..head']) {
    const marker = path.join(os.tmpdir(), `sep-invalid-${process.pid}-${value}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args: ['--rebased-from', value], env: {
      SEP_LINE: 'tdd-separation=error (invalid range) mode=report-only', SEP_MARKER: marker,
    } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), ['--rebased-from', value]);
  }
});

// #898 fix1 WI-3b: the delegator accepts waiver claims for its own run with OWNER_GATES_ACCEPT_WAIVERS (space-separated
// <id>@<sha256>); an implementer-role run never passes them on.
test('898 fix1 WI-3b OWNER_GATES_ACCEPT_WAIVERS reaches the lane only in the delegator role', t => {
  const accept = 'W1-1@aaaaaaaaaaaa W1-2@bbbbbbbbbbbb';
  for (const [args, passed] of [[[], true], [['--role', 'implementer'], false]]) {
    const marker = path.join(os.tmpdir(), `sep-accept-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0', SEP_CODE: '0', SEP_MARKER: marker, OWNER_GATES_ACCEPT_WAIVERS: accept } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    const extra = fs.readFileSync(marker, 'utf8').split('\n').slice(9);
    assert.deepEqual(extra, passed ? ['--accept-waiver', 'W1-1@aaaaaaaaaaaa', '--accept-waiver', 'W1-2@bbbbbbbbbbbb'] : [], args.join(' '));
    if (!passed) assert.match(f.result.stderr, /OWNER_GATES_ACCEPT_WAIVERS ignored/);
  }
});

// #898 fix2 WI-2 (opus N1, gpt F3): the delegator binds reviewed replay files for its own run with
// OWNER_GATES_ACCEPT_REPLAYS (space-separated <receipt>@<sha256>); an implementer-role run never passes them on.
test('898 fix2 WI-2 OWNER_GATES_ACCEPT_REPLAYS reaches the lane only in the delegator role', t => {
  const accept = 'R1@cccccccccccc R2@dddddddddddd';
  for (const [args, passed] of [[[], true], [['--role', 'implementer'], false]]) {
    const marker = path.join(os.tmpdir(), `sep-replay-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0', SEP_CODE: '0', SEP_MARKER: marker, OWNER_GATES_ACCEPT_REPLAYS: accept } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    const extra = fs.readFileSync(marker, 'utf8').split('\n').slice(9);
    assert.deepEqual(extra, passed ? ['--accept-replay', 'R1@cccccccccccc', '--accept-replay', 'R2@dddddddddddd'] : [], args.join(' '));
    if (!passed) assert.match(f.result.stderr, /OWNER_GATES_ACCEPT_REPLAYS ignored/);
  }
});

// #898 fix2 WI-2 (opus L-new-1): the default role stays delegator (#892), but the summary says whether --role was passed,
// so an implementer's run without --role cannot pass for the delegator's own run.
test('fixture isolates both inherited acceptance lists while explicit overrides still reach the lane', t => {
  const priorReplay = process.env.OWNER_GATES_ACCEPT_REPLAYS;
  const priorWaiver = process.env.OWNER_GATES_ACCEPT_WAIVERS;
  process.env.OWNER_GATES_ACCEPT_REPLAYS = 'parent-replay@aaaaaaaaaaaa';
  process.env.OWNER_GATES_ACCEPT_WAIVERS = 'parent-waiver@bbbbbbbbbbbb';
  try {
    const marker = path.join(os.tmpdir(), `sep-inherited-${process.pid}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { env: { SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), []);
    assert.equal(process.env.OWNER_GATES_ACCEPT_REPLAYS, 'parent-replay@aaaaaaaaaaaa');
    assert.equal(process.env.OWNER_GATES_ACCEPT_WAIVERS, 'parent-waiver@bbbbbbbbbbbb');
  } finally {
    if (priorReplay === undefined) delete process.env.OWNER_GATES_ACCEPT_REPLAYS;
    else process.env.OWNER_GATES_ACCEPT_REPLAYS = priorReplay;
    if (priorWaiver === undefined) delete process.env.OWNER_GATES_ACCEPT_WAIVERS;
    else process.env.OWNER_GATES_ACCEPT_WAIVERS = priorWaiver;
  }
});

test('898 fix2 WI-2 the summary records whether the role was passed or defaulted', t => {
  for (const [args, source] of [[[], 'default (not passed)'], [['--role', 'delegator'], '--role'], [['--role', 'implementer'], '--role']]) {
    const f = fixture(t, 'pass', 2, true, { args });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, new RegExp(`^role=${args[1] ?? 'delegator'}\n`, 'm'));
    assert.match(f.summary, new RegExp(`^role-source=${source.replace(/[()]/g, '\\$&')}$`, 'm'), args.join(' '));
  }
});

test('898 WI-3 a tdd-separation lane exit 1 (mandatory refusal) fails the run; a silent lane is an error line', t => {
  const f = fixture(t, 'pass', 2, true, { env: { SEP_LINE: 'tdd-separation=refused mode=mandatory receipts=1 held=0 refused=1 unknown=0 waived=0 exceptions=0', SEP_CODE: '1' } });
  assert.equal(f.result.status, 1, f.summary);
  assert.match(f.summary, /^tdd-separation=refused mode=mandatory /m);
  assert.match(f.summary, /^DONE$/m);
  const silent = fixture(t, 'pass', 2, true, {});
  assert.equal(silent.result.status, 0, silent.summary);
  assert.match(silent.summary, /^tdd-separation=error \(no result line; exit 0; see run-tdd-separation\.log\)$/m);
});

// #916 WI-4 (item 6, #909): an implementer run that skips the node lane on a product-only diff still runs the
// Swift-source scans (the #358 for … where ban), so a banned loop fails the implementer's gate, not only the delegator's.
const forWhere = 'for id in ids where id.isReady { use(id) }\n', guarded = 'for id in ids { guard id.isReady else { continue }; use(id) }\n';
test('916 WI-4 a for-where loop in a product-only diff fails the implementer gate through the source scans', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': forWhere}});
  assert.equal(f.result.status, 1, 'the gate fails: ' + f.result.stderr + f.summary);
  assert.match(f.summary, /^node=skipped \(implementer run;/m);
  assert.match(f.summary, /^source-scans=1 files=scripts\/ci\/for-where-ban\.test\.mjs,scripts\/name-checks\/module-name\.test\.mjs$/m);
  const scanLog = path.join(f.out, 'run-source-scans.log');
  assert.ok(fs.existsSync(scanLog), 'source-scan log written');
  assert.match(fs.readFileSync(scanLog, 'utf8'), /issue #358: replace for … where with a leading guard: App\/New\.swift:1/);
  assert.ok(f.summary.indexOf('\nsource-scans=') < f.summary.indexOf('\nDONE'), 'reported before DONE');
  assert.match(f.summary, /^DONE$/m);
});

test('916 WI-4 the same diff without the banned loop passes the source scans; the delegator run has no separate scan lane', t => {
  const clean = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': guarded}});
  assert.equal(clean.result.status, 0, clean.result.stderr + clean.summary);
  assert.match(clean.summary, /^source-scans=0 files=/m);
  // The delegator's (and a tooling-diff implementer's) full node lane already contains the scans.
  for (const [diff, args] of [['App/New.swift', []], ['scripts/ci/foo.mjs', ['--role', 'implementer']]]) {
    const f = fixture(t, 'pass', 2, true, {diff, args});
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, /^node=0$/m);
    assert.doesNotMatch(f.summary, /^source-scans=/m, `${diff} ${args}`);
  }
});

test('916 WI-4 a missing source-scan file fails closed instead of passing', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/New.swift', args: ['--role', 'implementer'], realScans: {'App/New.swift': guarded}});
  fs.rmSync(path.join(f.dir, 'scripts/name-checks/module-name.test.mjs'));
  // #1119 D: one prefix is one run; the rerun starts from an empty output directory.
  fs.rmSync(f.out, { recursive: true, force: true });
  const again = spawnSync('/bin/zsh', [path.join(f.dir, 'invoke.zsh')], {env: f.env, cwd: f.dir, encoding: 'utf8', timeout: 90_000});
  const summary = fs.existsSync(path.join(f.out, 'run-summary.txt')) ? fs.readFileSync(path.join(f.out, 'run-summary.txt'), 'utf8') : '';
  assert.equal(again.status, 1, again.stderr + summary);
  assert.match(summary, /^source-scans=70 /m);
  const log = path.join(f.out, 'run-source-scans.log');
  assert.ok(fs.existsSync(log), 'source-scan log written');
  assert.match(fs.readFileSync(log, 'utf8'), /missing source scan: scripts\/name-checks\/module-name\.test\.mjs/);
});

// #1164 (#1145 step 2 Phase B): every Node-lane `node --test` (the node lane, its rerun and the implementer's source scans)
// runs at one concurrency: default 4, OWNER_GATES_NODE_CONCURRENCY=1..8 overrides it, anything else is refused before any
// lane; the summary records node-concurrency=<n>.
const concurrencyOf = record => record.argv.filter(arg => arg.startsWith('--test-concurrency'));
test('1164 the node lane and its rerun default to --test-concurrency=4 and the summary records it', t => {
  const f = fixture(t, 'pass', 2, true, {env: script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])});
  assert.equal(f.result.status, 1, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 2, 'attempt 1 and its rerun');
  for (const run of runs) assert.deepEqual(concurrencyOf(run), ['--test-concurrency=4'], run.argv.join(' '));
  assert.match(f.summary, /^node-concurrency=4$/m);
  assert.equal(f.summary.match(/^node-concurrency=/gm).length, 1, 'one node-concurrency line');
  assert.match(f.summary, /^DONE$/m);
});

test('1164 OWNER_GATES_NODE_CONCURRENCY overrides the node lane and its rerun with the same value', t => {
  for (const value of ['1', '2', '8']) {
    const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: value, ...script([[1, block([[tddFile, 'first exec, slow']])], [0, passed(1)]])}});
    assert.equal(f.result.status, 1, `${value}: ${f.result.stderr}${f.summary}`);
    const runs = records(f);
    assert.equal(runs.length, 2, `${value}: attempt 1 and its rerun`);
    for (const run of runs) assert.deepEqual(concurrencyOf(run), [`--test-concurrency=${value}`], `${value}: ${run.argv.join(' ')}`);
    assert.deepEqual(runs[1].argv, ['--test', `--test-concurrency=${value}`, '--test-reporter=spec', tddFile]);
    assert.match(f.summary, new RegExp(`^node-concurrency=${value}$`, 'm'));
    assert.match(f.summary, /^DONE$/m);
  }
});

test('1164 an empty OWNER_GATES_NODE_CONCURRENCY means the default 4', t => {
  const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: ''}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 1);
  assert.deepEqual(concurrencyOf(runs[0]), ['--test-concurrency=4']);
  assert.match(f.summary, /^node-concurrency=4$/m);
});

test('1164 an implementer run\'s source scans use the same concurrency', t => {
  const f = fixture(t, 'pass', 2, true, {diff: 'App/MadoApp.swift', args: ['--role', 'implementer'], env: {OWNER_GATES_NODE_CONCURRENCY: '3'}});
  assert.equal(f.result.status, 0, f.result.stderr + f.summary);
  const runs = records(f);
  assert.equal(runs.length, 1, 'only the source scans');
  assert.deepEqual(concurrencyOf(runs[0]), ['--test-concurrency=3']);
  assert.match(f.summary, /^node-concurrency=3$/m);
});

test('1164 an invalid OWNER_GATES_NODE_CONCURRENCY is refused before any lane, never clamped', t => {
  for (const value of ['0', '9', '10', '-1', '1.5', '04', ' 4', '4 ', 'abc', 'four', '4x']) {
    const f = fixture(t, 'pass', 2, true, {env: {OWNER_GATES_NODE_CONCURRENCY: value}});
    assert.equal(f.result.status, 2, `${JSON.stringify(value)}: ${f.result.stderr}${f.summary}`);
    assert.ok(f.result.stderr.includes(`owner-gates: OWNER_GATES_NODE_CONCURRENCY must be an integer from 1 to 8 (got '${value}')`), `${JSON.stringify(value)}: ${f.result.stderr}`);
    assert.equal(f.summary, '', `${JSON.stringify(value)}: no summary is written`);
    assert.equal(records(f).length, 0, `${JSON.stringify(value)}: no node --test ran`);
    assert.equal(fs.existsSync(f.xcodegenMarker), false, `${JSON.stringify(value)}: no lane ran`);
  }
});

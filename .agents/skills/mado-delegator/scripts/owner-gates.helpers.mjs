// #1170 (#1145): the shared owner-gates.sh fixture of the owner-gates test family, moved unchanged from
// owner-gates.test.mjs. The family: owner-gates.test.mjs (core lanes), owner-gates-preflight.test.mjs (#750, #760, #891),
// owner-gates-rerun.test.mjs (#892 role and rerun),
// owner-gates-role.test.mjs (#892 review and fix1), owner-gates-separation.test.mjs (#898, #1045)
// and owner-gates-scans.test.mjs (#916 source scans, #1164 concurrency). Each part runs as its own process.
// split-test-families.test.mjs keeps this module the only definition and free of test registrations.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { fixtureEnv } from '../../../../scripts/tdd/fixture-env.mjs';
import { RULES_PATH } from '../../mado-verify/scripts/app-facing-rules.mjs';

export const root = fileURLToPath(new URL('../../../..', import.meta.url));
export const owner = fileURLToPath(new URL('./owner-gates.sh', import.meta.url));
export let executableCacheDir;
export const executableCache = new Map();
export function immutableExecutable(name, body) {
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
export function fixture(t, mode = 'pass', covered = 2, npmInstalled = true, options = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'owner-bound-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  for (const rel of ['.agents/skills/mado-delegator/scripts/owner-gates.sh', '.agents/skills/mado-delegator/scripts/owner-gates-tools.mjs', 'scripts/ci/native-inputs.mjs', '.agents/skills/mado-verify/scripts/gate-policy.mjs', '.agents/skills/mado-verify/scripts/app-facing-rules.mjs', 'scripts/heavy-lock.sh', 'scripts/tdd/heavy-lock.py', 'scripts/ci/test-watchdog.mjs', 'scripts/ci/swift-test-summary.mjs', 'scripts/ci/coverage-atomic.mjs', 'scripts/tdd/unit-lane.mjs', 'scripts/tdd/status-channel.mjs', 'scripts/tdd/unit-locked.mjs', 'scripts/tdd/swift-lcov.sh']) {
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
if(process.argv[2].endsWith('owner-gates-tools.mjs')){if(process.argv[3]==='preflight'&&process.env.INJECT_AT==='preflight')require('fs').writeFileSync(process.env.INJECT_PATH,'external evidence\\n');if(process.argv[3]==='select'&&process.env.SELECT_FAIL)process.exit(2);if(process.argv[3]==='select'&&process.env.SELECT_OUTPUT){console.log(process.env.SELECT_OUTPUT);process.exit(0);}import(path.resolve(process.argv[2])).then(()=>{});const r=require('node:child_process').spawnSync(process.execPath,process.argv.slice(2),{stdio:'inherit'});process.exit(r.status);}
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
  // #1206 (D01): the selector decides on the pinned commits themselves (appFacingAtCommits, with the committed rules) and
  // checks diff.nul against the real range, so the fixture's repository holds a base commit with the rules file
  // (options.rules replaces its text) and a head commit that changes exactly DIFF_PATH ('' changes nothing). The shell's
  // fake git prints these two real commit IDs.
  const changed = options.diff ?? 'Packages/MadoKit/Sources/MadoCore/Fake.swift';
  // A fixed date keeps the IDs equal across fixtures with the same change (tests compare two runs' range lines).
  const gitEnv = { ...Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GIT_'))),
    GIT_AUTHOR_DATE: '2026-01-01T00:00:00Z', GIT_COMMITTER_DATE: '2026-01-01T00:00:00Z' };
  const realGit = (...args) => {
    const r = spawnSync('git', ['-C', dir, '--literal-pathspecs', '-c', 'user.email=fixture@example.invalid', '-c', 'user.name=Fixture',
      '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8', env: gitEnv });
    if (r.status !== 0) throw new Error(`fixture git ${args[0]} failed: ${r.stderr}`);
    return r.stdout.trim();
  };
  const rulesText = options.rules ?? fs.readFileSync(path.join(root, RULES_PATH), 'utf8');
  const place = (rel, body) => { fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true }); fs.writeFileSync(path.join(dir, rel), body); };
  if (changed !== RULES_PATH) { place(RULES_PATH, rulesText); realGit('add', '--', RULES_PATH); }
  realGit('commit', '-q', '--allow-empty', '-m', 'fixture base');
  const fakeBase = realGit('rev-parse', 'HEAD');
  // #1206 fix2: options.realRange runs the shell's rev-parse and merge-base on real git (with the shell's environment),
  // with origin/main and the main snapshot argument at the base commit.
  if (options.realRange) realGit('update-ref', 'refs/remotes/origin/main', fakeBase);
  if (changed) {
    if (changed === RULES_PATH) place(RULES_PATH, rulesText);
    else if (!fs.existsSync(path.join(dir, changed))) place(changed, 'fixture change\n');
    realGit('add', '--', changed);
  }
  // #1206 fix1: options.head({ git, place }) edits the head commit further (a gitlink, .gitmodules, repository config).
  options.head?.({ git: realGit, place });
  realGit('commit', '-q', '--allow-empty', '-m', 'fixture head');
  const fakeHead = realGit('rev-parse', 'HEAD');
  const shell = path.join(dir, 'invoke.zsh');
  const baseArg = options.realRange ? fakeBase : (options.base ?? 'fixture-base');
  fs.writeFileSync(shell, `git() { if [[ -n $REAL_RANGE && ( "$1" == rev-parse || "$1" == merge-base ) ]]; then command git "$@"; elif [[ "$1" == rev-parse ]]; then if [[ $BAD_MAIN_TIP == 1 && "$*" == *'fixture-base^{commit}'* ]]; then return 1; fi; if [[ "$*" == *'${fakeBase}^{commit}'* ]]; then print fixture-base; elif [[ "$*" == *'${fakeHead}^{commit}'* ]]; then print fixture-sha; elif [[ "$*" == *origin/main* || "$*" == *fixture-base* || "$*" == *${fakeBase}* ]]; then print ${fakeBase}; else print ${fakeHead}; fi; elif [[ "$1" == merge-base ]]; then if [[ "$2" == --is-ancestor ]]; then return 0; fi; if [[ $INJECT_AT == merge-base ]]; then print -r -- 'external evidence' > "$INJECT_PATH"; fi; print ${fakeBase}; elif [[ " $* " == *" diff --name-only "* ]]; then
  # #892 fix1: like git, -z prints raw NUL-terminated paths; without it, a path with non-ASCII bytes is quoted.
  # #1206 fix1: REAL_DIFF=1 (options.realDiff) runs the shell's own -z diff, with its arguments and environment, on the
  # fixture repository (a gitlink or a Git setting must reach the shell's list as it would in a real run).
  if [[ " $* " == *" -z "* ]]; then if [[ -n $REAL_DIFF ]]; then command git "$@"; elif [[ -n $DIFF_PATH ]]; then print -rn -- "$DIFF_PATH"$'\\0'; fi
  elif [[ -n \${DIFF_PATH//[ -~]/} ]]; then print -r -- "\\"$DIFF_PATH\\""; else print -r -- $DIFF_PATH; fi
fi;  }
node() { export PATH="$FIXTURE_BIN:$PATH"; "$FIXTURE_BIN/node" "$@"; }
xcodegen() { "$FIXTURE_BIN/xcodegen" "$@"; }
source "$OWNER" \${=OWNER_ARGS} "$FIXTURE_DIR" ${fakeHead} run ${baseArg}
`);
  if (options.rawLeadingArgs || options.rawTrailingArgs) {
    const invocation = fs.readFileSync(shell, 'utf8').replace(`source "$OWNER" \${=OWNER_ARGS} "$FIXTURE_DIR" ${fakeHead} run ${baseArg}`,
      `source "$OWNER" ${options.rawLeadingArgs ?? '${=OWNER_ARGS}'} "$FIXTURE_DIR" ${fakeHead} run ${baseArg} ${options.rawTrailingArgs ?? ''}`);
    fs.writeFileSync(shell, invocation);
  }
  // #891: start from fixtureEnv so the caller's heavy-lock handoff and timing overrides never reach the
  // fixture's own top-level lock, then apply this fixture's private values.
  const env = fixtureEnv({ PATH: `${bin}:${process.env.PATH}`, FIXTURE_BIN: bin, FIXTURE_DIR: dir, OWNER: path.join(dir, '.agents/skills/mado-delegator/scripts/owner-gates.sh'),
    REAL_NODE_TEST: options.realScans ? '1' : '', MODE: mode, BUILD: build, DIFF_PATH: changed, REAL_DIFF: options.realDiff ? '1' : '', REAL_RANGE: options.realRange ? '1' : '', SELECT_OUTPUT:options.selectOutput ?? '', BAD_MAIN_TIP: '', OWNER_GATES_HOSTED: options.hosted ? '1' : '0', XCODE_MARKER: path.join(dir, 'xcode-args'), XCODEGEN_MARKER: path.join(dir, 'xcodegen-args'), HOME: dir, EXPORT_MARKER: path.join(dir, 'exports'), NODE_MARKER: path.join(dir, 'node-args'), NODE_RECORDS: path.join(dir, 'node-records'), MADO_GATES_OUT: out,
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

// #892 WI-1 (owner 2026-11-25): OWNER_GATES_ROLE=implementer runs the node lane only for diffs under scripts/, .agents/,
// .github/ or .claude/; the delegator's run (role unset or delegator) always runs it. Every other lane runs either way.
export const nodeRuns = f => fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').filter(Boolean).length : 0;

// #892 WI-2: a node failure outside the diff gets exactly one serial rerun of only the failed files, under the heavy lock;
// both attempts and the exact test names go to the summary. A passing rerun is a flake candidate and the run stays exit 1.
export const block = tests => `ℹ fail ${tests.length}\n\n✖ failing tests:\n\n` + tests.map(([file, name]) => `test at ${file}:3:1\n✖ ${name} (12.5ms)\n  AssertionError: boom\n`).join('\n');
export const passed = n => `ℹ tests ${n}\nℹ pass ${n}\nℹ fail 0\n`;
export const tddFile = 'scripts/tdd/fixture.test.mjs', agentsFile = 'scripts/agents/fixture.test.mjs';
export const records = f => fs.existsSync(f.nodeRecords) ? fs.readFileSync(f.nodeRecords, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line)) : [];
export const script = steps => ({NODE_SCRIPT: JSON.stringify(steps.map(([code, out]) => ({code, out})))});

// #916 WI-4 (item 6, #909): an implementer run that skips the node lane on a product-only diff still runs the
// Swift-source scans (the #358 for … where ban), so a banned loop fails the implementer's gate, not only the delegator's.
export const forWhere = 'for id in ids where id.isReady { use(id) }\n', guarded = 'for id in ids { guard id.isReady else { continue }; use(id) }\n';

// #1164 (#1145 step 2 Phase B): every Node-lane `node --test` (the node lane, its rerun and the implementer's source scans)
// runs at one concurrency: default 4, OWNER_GATES_NODE_CONCURRENCY=1..8 overrides it, anything else is refused before any
// lane; the summary records node-concurrency=<n>.
export const concurrencyOf = record => record.argv.filter(arg => arg.startsWith('--test-concurrency'));

#!/usr/bin/env node
/** Run the compiled App test bundle. Optional [filter] overrides MADO_APP_FILTER.
 * Keep the same filter for receipt record/verify; env is not stored in receipts.
 * Set MADO_APP_LANE_NO_RETRY=1 for RED receipts. */
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { mkdirSync, writeFileSync, readFileSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { classifyFlaky } from "../ci/flaky-gate.mjs";
import { knownFlaky } from "../ci/known-flaky.mjs";
import { hostedTestNames, hostedTestIDs, runHostedAppLane } from "./hosted-app-lane.mjs";
import { runAttestedSync } from './status-channel.mjs';

const realSpawnSync=spawnSync;

const lock = fileURLToPath(new URL("../heavy-lock.sh", import.meta.url));
function inheritedControlStdio(env){
  if(env.MADO_HEAVY_LOCK_HELD!=='1')return undefined;
  const control=Number(env.MADO_HEAVY_CONTROL_FD);
  if(!Number.isInteger(control)||control<3||control>64)throw new Error('missing inherited heavy-lock control FD');
  const fds=[control];
  if(env.MADO_HEAVY_FLOCK_FD){
    const flock=Number(env.MADO_HEAVY_FLOCK_FD);
    if(!Number.isInteger(flock)||flock<3||flock>64)throw new Error('invalid inherited heavy-lock flock FD');
    fds.push(flock);
  }
  const stdio=['ignore','pipe','pipe'];
  for(const fd of fds){while(stdio.length<=fd)stdio.push('ignore');stdio[fd]=fd;}
  return stdio;
}
const bundle = ".build/dd-ci/Build/Products/Debug/MadoAppTests.xctest";
const crashRecords = [
  /^error: (?:Process '[^'\r\n]+' )?Exited with [^\r\n]*\bsignal\b[^\r\n]*$/i,
  /^(?:[^:\r\n]+\.swift:\d+(?::\d+)?: )?Fatal error:(?: |$)/,
  /^Test (?:Case|Suite) '.+' crashed(?: \([^\r\n]*\))?\.?$/,
  /^✘ Test .+ crashed after \d+(?:\.\d+)? seconds(?: with \d+ issues?)?\.$/,
  /^(?:[^:\r\n]+: )?(?:Segmentation fault|Bus error|Abort trap)(?:: \d+)?\s*$/i,
];
const testName = label => label.endsWith('()') ? label.slice(0, -2) : label;
const retainedPermissionReasons = new Map([
  ['issue683Round2RealSCWindowsReachTheRealFilterInitializer()', 'Screen Recording is not granted to the test host, so SCShareableContent has no real SCWindow objects'],
  ['issue683Round2CapturePNGBuildsItsFilterThroughTheFactory()', 'Screen Recording is not granted to the test host, so capturePNG cannot reach ScreenCaptureKit'],
]);

/** Shared completeness and failure parser. Importing this module never launches native tests. */
export function parseAppResult(run, selection = null) {
  const stdout = run.stdout ?? "", stderr = run.stderr ?? "";
  const output = `${stdout}\n${stderr}`;
  const clean = output.replace(/\x1b\[[0-9;]*m/g, '').replace(/\r/g, '');
  const rootDone = (/Test Suite 'All tests' (?:passed|failed) at /.test(clean) ||
    (selection !== null && /Test Suite 'Selected tests' (?:passed|failed) at /.test(clean))) &&
    /Executed \d+ tests?, with \d+ failures? \(\d+ unexpected\)/.test(clean);
  const rootFailures = [...clean.matchAll(/Executed \d+ tests?, with (\d+) failures? \((\d+) unexpected\)/g)]
    .some(match => Number(match[1]) || Number(match[2]));
  const starts = [...clean.matchAll(/^◇ Test run started\.$/gm)];
  const summaries = [...clean.matchAll(/^[✔✘] Test run with (\d+) tests? in \d+ suites? (passed|failed) after .+ seconds(?:\.| with (\d+) issues?\.)$/gm)];
  const passed = [...clean.matchAll(/^✔ Test (?!run with ).+ passed after /gm)].length;
  const failures = [...clean.matchAll(/^✘ Test (?!run with )(.+) failed after /gm)];
  const failureNames = failures.map(match => testName(match[1]));
  const failed = failures.length;
  const skipped = [...clean.matchAll(/^➜ Test .+ skipped(?::| after |\.)/gm)].length;
  const count = summaries.length === 1 ? Number(summaries[0][1]) : 0;
  const issues = [...clean.matchAll(/^✘ Test (.+) recorded an issue at (.+)$/gm)]
    .map(match => ({ name: testName(match[1]), signature: match[2] }));
  const issueRecords = clean.split('\n').filter(line => line.startsWith('✘') && line.includes('recorded an issue'));
  const unattributedIssues = issueRecords.length !== issues.length || issues.some(issue => !failureNames.includes(issue.name)) ||
    (summaries.length === 1 && Number(summaries[0][3] ?? 0) !== issues.length);
  const crash = clean.split('\n').some(line => crashRecords.some(record => record.test(line)));
  const selected = selection === null ? null : selectionComplete(clean, selection);
  const xctFailed = selected?.failed ?? 0;
  // A filtered XCTest-only selection still starts and completes the Swift root,
  // but has no Swift test bodies. Quarantine-only parsing keeps its old contract.
  const emptySwiftAllowed = selection?.allowEmptySwift === true &&
    !selection.retained.some(row => row.kind === 'swift') && count === 0;
  let reliable = !(run.error || run.signal || crash || (selection === null && rootFailures) ||
    (selection === null ? !rootDone : !selected.complete) || starts.length !== 1 || summaries.length !== 1 || (!count && !emptySwiftAllowed) ||
    passed + failed + skipped !== count || (summaries[0]?.[2] === "failed") !== (failed > 0) ||
    ![0, 1].includes(run.status) || (run.status === 0) !== (failed + xctFailed === 0));
  const skippedPermission = reliable && failed + xctFailed === 0 ? selected?.skippedPermission ?? 0 : 0;
  return { reliable, status: reliable ? run.status : 70, output, skippedPermission,
    count: count + (selected?.count ?? 0), passed: passed + (selected?.passed ?? 0),
    failed: failed + xctFailed, skipped: skipped + (selected?.skipped ?? 0), xctFailed,
    failureNames: [...failureNames, ...(selected?.failureNames ?? [])], issues, unattributedIssues };
}

const quarantineFile = fileURLToPath(new URL("./app-quarantine.json", import.meta.url));
const swiftID = /^[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)+(?:\/[A-Za-z_]\w*)*\((?:[A-Za-z_]\w*:)*\)$/;
const xctID = /^[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\/[A-Za-z_]\w*$/;
const shortXCTestID = id => id.slice(id.lastIndexOf('.') + 1);
const swiftLabel = id => id.includes('/') ? id.slice(id.lastIndexOf('/') + 1) : id.slice(id.indexOf('.') + 1);
const terminalLabel = label => label.replace(/ with \d+ test cases?$/, '');

function loadQuarantine(filename) {
  const list = JSON.parse(readFileSync(filename, 'utf8'));
  if (!Array.isArray(list)) throw new Error('quarantine must be an array');
  const ids = new Set();
  for (const entry of list) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry) ||
        typeof entry.id !== 'string' || !(swiftID.test(entry.id) || xctID.test(entry.id)))
      throw new Error('quarantine id must be an exact supported XCTest Class/method or Swift Testing Module.func() identifier');
    if (!Number.isSafeInteger(entry.issue) || entry.issue <= 0)
      throw new Error('quarantine issue must be a positive safe integer');
    if (typeof entry.reason !== 'string' || !entry.reason.trim()) throw new Error('quarantine reason must be nonblank');
    if (typeof entry.owner !== 'string' || !entry.owner.trim()) throw new Error('quarantine owner must be nonblank');
    const expiry = typeof entry.expires === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(entry.expires)
      ? new Date(`${entry.expires}T00:00:00.000Z`) : null;
    if (!expiry || !Number.isFinite(expiry.getTime()) || expiry.toISOString().slice(0, 10) !== entry.expires)
      throw new Error('quarantine expires must be a real ISO calendar date (YYYY-MM-DD)');
    // An expiry stays valid through its stated UTC date, independent of runner TZ.
    if (entry.expires < new Date().toISOString().slice(0, 10))
      throw new Error(`quarantine expired ${entry.expires}: ${entry.id} (owner=${entry.owner})`);
    if (ids.has(entry.id)) throw new Error(`quarantine duplicate id ${entry.id}`);
    ids.add(entry.id);
  }
  return list;
}

// Discovery uses the frameworks' complete runtime trees, without running test bodies.
// Keep this helper here: it is tooling compiled into a temporary directory, never App code.
const inventorySource = `
import Foundation
import XCTest
import Testing
import Darwin
@main struct AppLaneInventory {
 static func main() async {
  guard CommandLine.arguments.count == 2,
    dlopen(CommandLine.arguments[1], RTLD_NOW | RTLD_GLOBAL) != nil else {
    fputs("app-lane inventory: bundle load failed\\n", stderr); exit(70)
  }
  print("APP_LANE_INVENTORY_BEGIN")
  func walk(_ node: XCTest) {
   if let suite = node as? XCTestSuite { for child in suite.tests { walk(child) } }
   else { print("XCT_ID=" + node.name) }
  }
  walk(XCTestSuite.default)
  var args = __CommandLineArguments_v0()
  args.listTests = true
  let status: CInt = await __swiftPMEntryPoint(passing: args)
  guard status == 0 else { exit(70) }
  print("APP_LANE_INVENTORY_END")
 }
}
`;

function inventoryRows(output) {
  const lines = output.trim().split('\n').map(line => line.replace(/\r$/, ''));
  if (lines.shift() !== 'APP_LANE_INVENTORY_BEGIN' || lines.pop() !== 'APP_LANE_INVENTORY_END')
    throw new Error('inventory is incomplete or unframed');
  const rows = lines.map(line => {
    const xct = /^XCT_ID=-\[([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*) ([A-Za-z_]\w*)\]$/.exec(line);
    if (xct) return { kind: 'xctest', id: `${xct[1]}/${xct[2]}`, label: shortXCTestID(`${xct[1]}/${xct[2]}`) };
    if (swiftID.test(line)) return { kind: 'swift', id: line, label: swiftLabel(line) };
    throw new Error(`inventory unsupported identifier ${line}`);
  });
  if (!rows.length || new Set(rows.map(row => row.id)).size !== rows.length ||
      new Set(rows.map(row => `${row.kind}:${row.label}`)).size !== rows.length)
    throw new Error('inventory is empty, duplicated or ambiguous');
  return rows;
}

export function discoverInventory(spawn, env, bundlePath) {
  // Start the execution deadline only after heavy-lock admits the command.
  // The parent has no spawn timeout, so queue wait uses heavy-lock's own budget.
  const boundedCommand = `
const admitted = Date.now();
const { spawn, spawnSync } = require('node:child_process');
let child, exited = false, closed = false, status = 70, stopping = false, finished = false;
let deadline, poll, escalation, drain;
const snapshot = (timeout = 250) => {
  const probe = spawnSync('/bin/ps', ['-axo', 'pid=,ppid=,pgid=,stat='], {
    encoding: 'utf8', timeout, killSignal: 'SIGKILL', maxBuffer: 16 * 1024 * 1024
  });
  if (probe.error || probe.status !== 0) throw new Error('cannot inspect discovery process group');
  return { probe: probe.pid, rows: probe.stdout.trim().split('\\n').map(line => {
    const [pid, parent, group, state] = line.trim().split(/\\s+/);
    return { pid: Number(pid), parent: Number(parent), group: Number(group), state };
  }) };
};
let initial, group;
try {
  // The one startup snapshot runs while the lock and interpreters are still
  // starting, so it gets 5 s (#705 T4); polling snapshots keep 250 ms.
  initial = snapshot(5000); group = initial.rows.find(row => row.pid === process.pid)?.group;
  if (!group) throw new Error('cannot identify discovery process group');
} catch (error) {
  process.stderr.write('app-lane inventory startup failed: ' + error.message + '\\n');
  process.exit(70);
}
// The local heavy-lock manager gives discovery its own worker group. Protect
// this supervisor and its ancestor chain while inspecting native members.
const protectedPids = new Set([process.pid]);
for (let pid = process.ppid; pid && !protectedPids.has(pid);) {
  protectedPids.add(pid); pid = initial.rows.find(row => row.pid === pid)?.parent;
}
const members = () => {
  let current;
  try { current = snapshot(); } catch { return null; }
  return current.rows.filter(row => row.group === group && !protectedPids.has(row.pid) &&
    row.pid !== current.probe && !row.state?.startsWith('Z'));
};
const groupAlive = () => {
  if (!stopping && (!exited || !closed)) return true;
  const active = members();
  return active === null || active.length > 0;
};
const signalGroup = signal => {
  // If inspection fails, retain failure state and at least stop the known
  // child; the manager still owns every member of this unchanged group.
  const active = members() ?? (child?.pid ? [{ pid: child.pid }] : []);
  for (const member of active) try { process.kill(member.pid, signal); }
  catch (error) { if (error.code !== 'ESRCH') process.stderr.write('app-lane inventory signal failed: ' + error.message + '\\n'); }
};
const finish = code => {
  if (finished) return;
  finished = true;
  clearTimeout(deadline); clearInterval(poll); clearTimeout(escalation); clearTimeout(drain);
  // Native descendants own only these private pipes, never the outer capture.
  // Destroy them at the finite drain bound even if an OS task resists KILL.
  child?.stdout?.destroy(); child?.stderr?.destroy(); child?.unref();
  process.exitCode = code;
};
const check = () => {
  if (finished || groupAlive()) return;
  if (stopping) finish(70);
  else if (exited && closed) finish(status);
};
const stop = reason => {
  if (finished || stopping) return;
  stopping = true;
  process.stderr.write('app-lane inventory command failed: ' + reason + '\\n');
  signalGroup('SIGTERM');
  escalation = setTimeout(() => { signalGroup('SIGKILL'); check(); }, 250);
  drain = setTimeout(() => {
    if (groupAlive()) process.stderr.write('app-lane inventory group survived KILL; closing capture\\n');
    finish(70);
  }, 750);
  check();
};
process.on('SIGTERM', () => stop('cancelled by SIGTERM'));
process.on('SIGINT', () => stop('cancelled by SIGINT'));
// A hard-killed caller closes its capture reader. Cleanup must survive EPIPE.
process.stdout.on('error', () => stop('capture receiver closed'));
process.stderr.on('error', () => stop('capture receiver closed'));
poll = setInterval(check, 10);
child = spawn(process.argv[2], process.argv.slice(3), { stdio: ['ignore', 'pipe', 'pipe'] });
child.stdout.on('data', data => process.stdout.write(data));
child.stderr.on('data', data => process.stderr.write(data));
child.on('error', error => stop(error.message));
child.on('exit', (code, signal) => {
  exited = true; status = signal || code === null ? 70 : code;
  if (signal) stop('command exited with ' + signal);
  check();
});
child.on('close', () => { closed = true; check(); });
deadline = setTimeout(() => stop('execution timeout'), Math.max(1, Number(process.argv[1]) - (Date.now() - admitted)));
`;
  const checked = (args, locked = true) => {
    const options = { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, env };
    const workerEnv = { ...env, MADO_HEAVY_LOCK_DRAIN_SECS: '0.25', MADO_HEAVY_LOCK_KILL_GRACE_SECS: '0.25',
      MADO_HEAVY_LOCK_EXEC_SECS: '300' };
    const launch=spawn===realSpawnSync?runAttestedSync:spawn;
    const run = locked
      ? launch(lock, [process.execPath, '-e', boundedCommand, '120000', ...args], { ...options, env: workerEnv,
          ...(workerEnv.MADO_HEAVY_LOCK_HELD==='1'?{stdio:inheritedControlStdio(workerEnv)}:{}) })
      : spawn(args[0], args.slice(1), { ...options, timeout: 120000 });
    if (run.error || run.signal || run.status !== 0) throw new Error(`inventory command failed: ${run.error?.message ?? run.stderr ?? run.signal ?? run.status}`);
    return run.stdout ?? '';
  };
  const platform = checked(['xcrun', '--show-sdk-platform-path'], false).trim();
  if (!path.isAbsolute(platform) || platform.includes('\n')) throw new Error('inventory invalid SDK platform path');
  const frameworks = path.join(platform, 'Developer/Library/Frameworks');
  const privateFrameworks = path.join(platform, 'Developer/Library/PrivateFrameworks');
  const libraries = path.join(platform, 'Developer/usr/lib');
  const directory = mkdtempSync(path.join(tmpdir(), 'mado-app-inventory-'));
  try {
    const source = path.join(directory, 'Inventory.swift'), executable = path.join(directory, 'inventory');
    writeFileSync(source, inventorySource);
    checked(['xcrun', 'swiftc', '-parse-as-library', '-F', frameworks, '-L', libraries, '-lXCTestSwiftSupport',
      ...[frameworks, privateFrameworks, libraries].flatMap(p => ['-Xlinker', '-rpath', '-Xlinker', p]), source, '-o', executable]);
    const binary = path.join(path.resolve(bundlePath), 'Contents/MacOS', path.basename(bundlePath, '.xctest'));
    return inventoryRows(checked([executable, binary]));
  } finally { rmSync(directory, { recursive: true, force: true }); }
}

function selectionComplete(clean, selection) {
  const { inventory, retained } = selection;
  const known = new Map(inventory.map(row => [`${row.kind}:${row.label}`, row.id]));
  const expected = new Set(retained.map(row => row.id));
  const started = new Set(), finished = new Set();
  const permissionSkips = new Set();
  const totals = { count: 0, passed: 0, failed: 0, skipped: 0, failureNames: [] };
  const suites = [];
  let pendingSuite = null, roots = 0, invalid = false;
  const resolve = (kind, label) => known.get(`${kind}:${kind === 'xctest' ? shortXCTestID(label) : terminalLabel(label)}`);
  const begin = (kind, label) => {
    const id = resolve(kind, label);
    if (!id || !expected.has(id) || started.has(id)) invalid = true;
    started.add(id);
  };
  const finish = (kind, label, state, reason = null) => {
    const skipped = state === 'skipped';
    if (selection.requireExecuted && skipped) {
      const expectedReason = kind === 'swift' && selection.allowRetainedPermissionSkips
        ? retainedPermissionReasons.get(label) : undefined;
      if (expectedReason === undefined || reason !== expectedReason) invalid = true;
      else permissionSkips.add(label);
    }
    const id = resolve(kind, label);
    if (!id || !expected.has(id) || finished.has(id) || (!skipped && !started.has(id))) invalid = true;
    finished.add(id);
    if (kind === 'xctest') {
      totals.count++;
      totals[state]++;
      if (state === 'failed') totals.failureNames.push(shortXCTestID(label));
      for (const suite of suites) {
        suite.count++;
        if (skipped) suite.skipped++;
        if (state === 'failed') suite.failed++;
      }
      if (state === 'failed' && suites.length) suites.at(-1).directFailed++;
    }
  };
  for (const line of clean.split('\n')) {
    const suiteStart = /^Test Suite '(.+)' started at /.exec(line);
    const suiteEnd = /^Test Suite '(.+)' (passed|failed) at /.exec(line);
    const summary = /^\s*Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures? \((\d+) unexpected\)/.exec(line);
    if (suiteStart) {
      if (pendingSuite) invalid = true;
      if (!suites.length) {
        if (!['All tests', 'Selected tests'].includes(suiteStart[1])) invalid = true;
        roots++;
      }
      suites.push({ name: suiteStart[1], count: 0, skipped: 0, failed: 0, directFailed: 0, childFailures: 0, childUnexpected: 0 });
    } else if (suiteEnd) {
      if (pendingSuite) invalid = true;
      pendingSuite = suites.pop();
      if (pendingSuite?.name !== suiteEnd[1]) invalid = true;
      if ((suiteEnd[2] === 'failed') !== ((pendingSuite?.failed ?? 0) > 0)) invalid = true;
    } else if (summary) {
      const assertionFailures = Number(summary[3]), unexpected = Number(summary[4]);
      if (!pendingSuite || Number(summary[1]) !== pendingSuite.count ||
          Number(summary[2] ?? 0) !== pendingSuite.skipped || unexpected > assertionFailures ||
          // XCTest counts failed assertions, which can exceed failed test cases.
          assertionFailures < pendingSuite.failed || (assertionFailures === 0) !== (pendingSuite.failed === 0) ||
          (pendingSuite.directFailed === 0 ? assertionFailures !== pendingSuite.childFailures :
            assertionFailures < pendingSuite.childFailures + pendingSuite.directFailed) ||
          // Thrown XCTest errors are unexpected failures, still attributed to
          // failed cases. Preserve the subset and enclosing-suite totals.
          (pendingSuite.directFailed === 0 ? unexpected !== pendingSuite.childUnexpected :
            unexpected < pendingSuite.childUnexpected ||
              unexpected - pendingSuite.childUnexpected > assertionFailures - pendingSuite.childFailures)) invalid = true;
      if (suites.length) {
        suites.at(-1).childFailures += assertionFailures;
        suites.at(-1).childUnexpected += unexpected;
      }
      pendingSuite = null;
    }
    const xct = /^Test Case '-\[([^\]\r\n]+) ([A-Za-z_]\w*)\]' (started\.|(passed|failed|skipped) \()/.exec(line);
    if (xct) {
      if (!suites.length || pendingSuite) invalid = true;
      const label = `${xct[1]}/${xct[2]}`;
      if (xct[3] === 'started.') begin('xctest', label);
      else finish('xctest', label, xct[4]);
    }
    const swiftStart = /^◇ Test (?!run started\.|case passing )(.+) started\.$/.exec(line);
    const swiftCase = /^◇ Test case passing .+ to (.+) started\.$/.exec(line);
    if (swiftCase) {
      const id = resolve('swift', swiftCase[1]);
      if (!id || !expected.has(id) || !started.has(id) || finished.has(id)) invalid = true;
    }
    const swiftEnd = /^[✔✘] Test (?!run with )(.+) (?:passed|failed) after /.exec(line);
    const swiftSkip = /^➜ Test (.+?) skipped(?:: "([^"]*)"| after |\.)/.exec(line);
    if (swiftStart) begin('swift', swiftStart[1]);
    if (swiftEnd) finish('swift', swiftEnd[1], 'passed');
    if (swiftSkip) finish('swift', swiftSkip[1], 'skipped', swiftSkip[2]);
  }
  if (permissionSkips.size !== 0 &&
      (permissionSkips.size !== retainedPermissionReasons.size ||
       [...retainedPermissionReasons.keys()].some(name => !permissionSkips.has(name)))) invalid = true;
  return { ...totals, skippedPermission: permissionSkips.size, complete: !invalid && roots === 1 && !suites.length && !pendingSuite &&
    finished.size === expected.size && [...started].every(id => finished.has(id)) };
}

function nativeSpawn(env, spawnSync, inclusion = null, bundlePath = bundle) {
  const options = { encoding: "utf8", maxBuffer: 16 * 1024 * 1024, timeout: 2100000,
    env: { ...env, SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH: "1" },
    ...(env.MADO_HEAVY_LOCK_HELD==='1'?{stdio:inheritedControlStdio(env)}:{}) };
  const launch=spawnSync===realSpawnSync?runAttestedSync:spawnSync;
  if (inclusion !== null) return launch(lock, ["xcrun", "xctest", "-XCTest", inclusion.join(','), bundlePath], options);
  return launch(lock, ["xcrun", "xctest", bundlePath], options);
}

/** One attempt, plus at most one strictly authorized retry. Inject only the process boundary. */
function runAppLaneBody({ spawn = spawnSync, env = process.env, argv = [], recordAttempt = () => {}, onResult = () => {},
  evidencePath = '.build/app-lane-attempt1.log', quarantinePath = quarantineFile,
  derivedDataPath = env.MADO_APP_DERIVED_DATA_PATH ?? '.build/dd-ci',
  bundlePath = path.join(derivedDataPath, 'Build/Products/Debug/MadoAppTests.xctest'), stdout = s => process.stdout.write(s), stderr = s => process.stderr.write(s) } = {}) {
  const filter = argv[0] ?? env.MADO_APP_FILTER;
  let expression;
  try {
    if (argv.length > 1 || (filter !== undefined && !filter.trim())) throw new Error('expected one nonblank filter');
    if (filter !== undefined) expression = new RegExp(filter);
  } catch (error) {
    stderr(`usage: node scripts/tdd/app-lane.mjs [filter]; or set MADO_APP_FILTER for record and verify: ${error.message}\n`);
    return 64;
  }
  if (argv[0] === undefined && filter !== undefined)
    stderr(`app-lane: using MADO_APP_FILTER=${JSON.stringify(filter)}; unset MADO_APP_FILTER before a full run\n`);
  let quarantine, selection = null;
  try {
    quarantine = loadQuarantine(quarantinePath);
    if (quarantine.length || expression) {
      const inventory = discoverInventory(spawn, env, bundlePath);
      for (const entry of quarantine) if (!inventory.some(row => row.id === entry.id)) {
        stderr(`app-lane quarantine warning: missing inventory id=${entry.id} issue=#${entry.issue}\n`);
        throw new Error(`inventory does not contain quarantined id ${entry.id}`);
      }
      const retained = inventory.filter(row => !quarantine.some(entry => entry.id === row.id) &&
        (!expression || expression.test(row.id)));
      if (expression && !retained.length) throw new Error('filter has no matching runnable tests');
      if (!expression && !retained.some(row => row.kind === 'swift')) throw new Error('unsupported quarantine: no remaining Swift Testing tests; retain at least one Swift Testing test');
      selection = { inventory, retained, allowEmptySwift: Boolean(expression), requireExecuted: Boolean(expression),
        allowRetainedPermissionSkips: filter === '^MadoAppTests\\.' };
      for (const entry of quarantine) stdout(`app-lane quarantine skip=${entry.id} issue=#${entry.issue}\n`);
      if (!quarantine.length) stdout('app-lane quarantine none\n');
    } else stdout('app-lane quarantine none\n');
  } catch (error) {
    stderr(`app-lane quarantine: ${error.message}\n`); return 70;
  }
  // Keep exceptions visible even when every executed test passes. Report only
  // after the complete quarantine and selection have been validated.
  for (const entry of quarantine)
    stdout(`app-lane quarantine owner=${entry.owner} expires=${entry.expires} id=${entry.id}\n`);
  for (const entry of knownFlaky)
    stdout(`app-lane known-flaky test=${entry.name} issue=#${entry.issue}\n`);
  const execute = () => {
    recordAttempt();
    const run = nativeSpawn(env, spawn, selection?.retained.map(row => row.id) ?? null, bundlePath);
    stdout(run.stdout ?? ''); stderr(run.stderr ?? '');
    return { run, parsed: parseAppResult(run, selection) };
  };
  let attempt = execute();
  if (attempt.parsed.failed) stdout(`\napp-lane: first-attempt failures: ${attempt.parsed.failureNames.join(', ')}\n`);
  if (attempt.parsed.status !== 0) {
    try {
      mkdirSync(path.dirname(evidencePath), { recursive: true });
      writeFileSync(evidencePath, attempt.parsed.output);
    } catch (error) {
      stderr(`app-lane: cannot preserve first-attempt evidence ${evidencePath}: ${error.message}\n`);
      return 70;
    }
    // Classification still uses its strict default parser. Normalize only an already
    // verified selected result; raw evidence above remains byte-for-byte unchanged.
    const forGate = selection && attempt.parsed.reliable ? { ...attempt.run,
      stdout: (attempt.run.stdout ?? '').replaceAll("Test Suite 'Selected tests'", "Test Suite 'All tests'"),
      stderr: (attempt.run.stderr ?? '').replaceAll("Test Suite 'Selected tests'", "Test Suite 'All tests'") } : attempt.run;
    const gate = selection && (!attempt.parsed.reliable || attempt.parsed.xctFailed > 0) ? { decision: 'fail' } : classifyFlaky(forGate);
    if (env.MADO_APP_LANE_NO_RETRY !== '1' && gate.decision === 'retry-eligible') {
      stdout(`app-lane: known flaky ${gate.names.join(', ')} (${gate.issues.map(issue => `#${issue}`).join(', ')}); retrying once\n`);
      attempt = execute();
    }
  }
  const final = attempt.parsed;
  onResult(final);
  if (!final.reliable) stderr('app-lane: no reliable completed App test result; environment failure\n');
  else {
    const diagnostic = filter === undefined ? '' : `app-lane filter=${JSON.stringify(filter).slice(1, -1)}\n`;
    stdout(`\n${diagnostic}Tests run: ${final.count}, Failures: ${final.failed}, Errors: 0, Skipped: ${final.skipped}\n`);
    if (final.skippedPermission === 2) stdout('skipped-permission=2\n');
  }
  return final.status;
}
/** Optional current-run machine evidence. Initialize before argument/quarantine
 * validation so an early return cannot reuse an earlier successful result. */
export function runAppLane(options = {}) {
  const env = options.env ?? process.env;
  const destination = env.MADO_APP_RESULT_PATH;
  if (!destination) return runAppLaneBody(options);
  const record = { version: 1, runId: env.MADO_APP_RESULT_ID ?? '', complete: false,
    attempts: 0, status: null, filter: options.argv?.[0] ?? env.MADO_APP_FILTER ?? null,
    retryEnabled: env.MADO_APP_LANE_NO_RETRY !== '1',
    defaultQuarantine: path.resolve(options.quarantinePath ?? quarantineFile) === path.resolve(quarantineFile) };
  const save = () => {
    mkdirSync(path.dirname(destination), { recursive: true });
    writeFileSync(destination, JSON.stringify(record) + '\n');
  };
  const errorOut = options.stderr ?? (text => process.stderr.write(text));
  try { save(); }
  catch (error) { errorOut(`app-lane: cannot initialize structured result evidence: ${error.message}\n`); return 70; }
  let status;
  try { status = runAppLaneBody({ ...options, recordAttempt: () => { record.attempts++; },
    onResult: result => { if (result.skippedPermission === 2) record.skippedPermission = 2; } }); }
  catch (error) { errorOut(`app-lane: process execution failed: ${error.message}\n`); status = 70; }
  record.complete = true;
  record.status = status;
  try { save(); }
  catch (error) { errorOut(`app-lane: cannot finalize structured result evidence: ${error.message}\n`); return 70; }
  return status;
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) process.exitCode = runCompleteAppLane({ argv: process.argv.slice(2) });

/** Combined public CLI lane: retained tests plus focused hosted integration tests. */
export function runCompleteAppLane(options = {}) {
  const env = options.env ?? process.env;
  const stdout = options.stdout ?? (s => process.stdout.write(s));
  const stderr = options.stderr ?? (s => process.stderr.write(s));
  const spawn = options.spawn ?? spawnSync;
  const filter = options.argv?.[0] ?? env.MADO_APP_FILTER;
  const derivedDataPath = options.derivedDataPath ?? env.MADO_APP_DERIVED_DATA_PATH ?? '.build/dd-ci';
  const bundlePath = options.bundlePath ?? path.join(derivedDataPath, 'Build/Products/Debug/MadoAppTests.xctest');
  const record = { version: 1, runId: env.MADO_APP_RESULT_ID ?? '', complete: false,
    attempts: 0, status: null, filter: filter ?? null, retryEnabled: env.MADO_APP_LANE_NO_RETRY !== '1',
    defaultQuarantine: path.resolve(options.quarantinePath ?? quarantineFile) === path.resolve(quarantineFile),
    groups: {} };
  const save = () => {
    if (!env.MADO_APP_RESULT_PATH) return;
    mkdirSync(path.dirname(env.MADO_APP_RESULT_PATH), {recursive:true});
    writeFileSync(env.MADO_APP_RESULT_PATH, JSON.stringify(record) + '\n');
  };
  let status = 70, count = 0, failed = 0, skipped = 0, skippedPermission = 0;
  try {
    save();
    if ((options.argv?.length ?? 0) > 1 || (filter !== undefined && !filter.trim()))
      throw Object.assign(new Error('expected one nonblank filter'), {appUsage:true});
    let expression;
    try { expression = filter === undefined ? null : new RegExp(filter); }
    catch (error) { error.appUsage = true; throw error; }
    // Reject malformed configuration before discovery can load any native code.
    const quarantine = loadQuarantine(options.quarantinePath ?? quarantineFile);
    const selected = hostedTestNames.filter((name, index) => !expression || expression.test(hostedTestIDs[index]));
    let retained = true;
    if (expression) {
      const inventory = discoverInventory(spawn, env, bundlePath);
      retained = inventory.some(row => expression.test(row.id));
      if (!retained && !selected.length) throw new Error('filter has no matching runnable tests');
    }
    // Migrated tests are not silently excluded: their quarantine requires an
    // explicit hosted policy later.
    if (!retained && quarantine.length) throw new Error('hosted-only selection does not support an unvalidated quarantine');
    status = 0;
    if (retained) {
      const childEnv = {...env}; delete childEnv.MADO_APP_RESULT_PATH;
      let output = '';
      const unhosted = runAppLane({...options, env:childEnv, bundlePath,
        recordAttempt:() => {record.attempts++;}, stdout:s => {output += s; stdout(s.replace(/^Tests run:.*\n/gm,''));}});
      record.groups.unhosted = unhosted;
      const totals = /Tests run: (\d+), Failures: (\d+), Errors: 0, Skipped: (\d+)/.exec(output);
      if (totals) { count += Number(totals[1]); failed += Number(totals[2]); skipped += Number(totals[3]); }
      if (/^skipped-permission=2$/m.test(output) && unhosted === 0) skippedPermission = 2;
      if (unhosted !== 0) status = unhosted;
    }
    if (selected.length && (status === 0 || status === 1)) {
      record.attempts = Math.max(record.attempts, 1);
      const hosted = runHostedAppLane({...options, env, selected,
        stdout:s => stdout(s.replace(/^hosted-app-lane Tests run:[^\n]*\n/gm, '')), stderr});
      record.groups.hosted = hosted.status;
      count += hosted.count; failed += hosted.failed ?? 0; skipped += hosted.skipped ?? 0;
      if (hosted.status !== 0) status = hosted.status;
    }
    if (status === 0 || status === 1) {
      if (filter !== undefined) stdout(`app-lane filter=${JSON.stringify(filter).slice(1,-1)}\n`);
      stdout(`Tests run: ${count}, Failures: ${failed}, Errors: 0, Skipped: ${skipped}\n`);
    }
  } catch (error) {
    stderr(`${error.appUsage ? 'usage: node scripts/tdd/app-lane.mjs [filter]' : 'app-lane combined'}: ${error.message}\n`); status = error.appUsage ? 64 : 70;
  }
  record.complete = true; record.status = status;
  if (status === 0 && skippedPermission === 2) record.skippedPermission = 2;
  try { save(); } catch (error) {stderr(`app-lane: cannot save combined evidence: ${error.message}\n`); return 70;}
  return status;
}

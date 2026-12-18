// #1140 WI-1: the App groups planner. Real inputs: the recorded f3f411bf inventory, this checkout's AppTests sources,
// the checked-in rule and app-lane's hosted list. Synthetic inputs only where a case needs a source the repo lacks.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, writeFileSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { buildPlan, validatePlan, loadRule, validateRule, readSources, sourceFileFor, groupForFile, labelOf, exactFilter,
  groupFilter, RULE_PATH } from './app-groups.mjs';
import { hostedTestIDs, hostedTestNames } from '../tdd/hosted-app-lane.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const SHA = 'f3f411bfffe3a48070d887de963766572571eae8';
const fixture = JSON.parse(readFileSync(new URL('./fixtures/app-groups/inventory-f3f411bf.json', import.meta.url), 'utf8'));
const inventory = fixture.rows.map(row => row.id);
// Lazy, so each test reports its own failure instead of one import-time error.
let cachedSources, cachedRule;
const realSources = () => (cachedSources ??= readSources(root));
const realRule = () => (cachedRule ??= loadRule());
const plan = (overrides = {}) =>
  buildPlan({ sha: SHA, inventory, hosted: hostedTestIDs, rule: realRule(), sources: realSources(), ...overrides });
const members = entry => [...entry.regular, ...entry.hosted];
const sorted = list => [...list].sort();

test('the recorded f3f411bf inventory is the real enumerated shape', () => {
  assert.equal(fixture.source, SHA);
  assert.equal(inventory.length, 1183);
  assert.equal(new Set(inventory).size, inventory.length);
  assert.ok(inventory.every(id => id.startsWith('MadoAppTests.')));
  assert.equal(hostedTestIDs.length, 8);
});

test('the plan partitions every enumerated and hosted test exactly once into the 541/650 candidate', () => {
  const result = plan();
  assert.equal(result.mode, 'two-group');
  assert.equal(result.groups.length, 2);
  const all = result.groups.flatMap(members);
  assert.equal(all.length, 1191);
  assert.equal(new Set(all).size, 1191, 'disjoint');
  assert.deepEqual(sorted(all), sorted([...inventory, ...hostedTestIDs]), 'complete, nothing unknown');
  assert.deepEqual(result.groups.map(entry => [entry.regular.length, entry.hosted.length]), [[533, 8], [650, 0]]);
  assert.deepEqual(result.groups[0].hosted, hostedTestIDs, 'every hosted test in group 1');
  assert.deepEqual(result.defaulted, []);
  // The candidate the owner chose (gpt-imple-2 wave 7, 541/650 by whole file): spot-check its #600 and #507 owners.
  const groupOfLabel = label => result.groups.find(entry => members(entry).some(id => labelOf(id) === label))?.group;
  assert.equal(groupOfLabel('issue507FolderPathsComplete(legacyScanner:)'), 2);
  assert.equal(groupOfLabel('issue393RunsInsideRealAppWithLiveDispatchAndActivation()'), 1);
  assert.doesNotThrow(() => validatePlan(result, { sha: SHA }));
});

test('whole files stay together: every regular test of one source file lands in one group', () => {
  const result = plan();
  const byFile = new Map();
  for (const row of result.assignments.filter(row => row.via !== 'hosted')) {
    assert.ok(row.file, `${row.id} maps to a file`);
    byFile.set(row.file, new Set([...(byFile.get(row.file) ?? []), row.group]));
  }
  assert.ok(byFile.size > 150);
  for (const [file, groups] of byFile) assert.equal(groups.size, 1, `${file} split across groups`);
});

test('the plan is deterministic: input order and repetition do not change membership or order', () => {
  const first = plan(), again = plan();
  assert.deepEqual(again, first);
  const reversed = plan({ inventory: [...inventory].reverse() });
  for (const [index, entry] of first.groups.entries()) {
    assert.deepEqual(sorted(reversed.groups[index].regular), sorted(entry.regular));
    assert.deepEqual(reversed.groups[index].hosted, entry.hosted);
  }
  // Within a group the plan keeps the enumerated order.
  const positions = first.groups[1].regular.map(id => inventory.indexOf(id));
  assert.deepEqual(positions, [...positions].sort((a, b) => a - b));
});

test('a test in an unlisted file joins its Issue<n> neighbours, else the default group, and is reported', () => {
  const extra = {
    ...realSources(),
    'AppTests/Issue600ScanSchedulingTests.swift': '@Test func issue600SchedulesTheScan() {}\n',
    'AppTests/Issue507NewAliasTests.swift': '@Test func issue507NewAliasCase() {}\n',
    'AppTests/BrandNewTests.swift': 'struct BrandNew { @Test func brandNewCase(value:) {} }\n',
  };
  const added = ['MadoAppTests.issue600SchedulesTheScan()', 'MadoAppTests.issue507NewAliasCase()', 'MadoAppTests.BrandNew/brandNewCase(value:)'];
  const result = plan({ inventory: [...inventory, ...added], sources: extra });
  const where = id => result.assignments.find(row => row.id === id);
  assert.deepEqual([where(added[0]).group, where(added[0]).via], [1, 'issue 600']);
  assert.deepEqual([where(added[1]).group, where(added[1]).via], [2, 'issue 507']);
  assert.deepEqual([where(added[2]).group, where(added[2]).via], [realRule().defaultGroup, 'default']);
  assert.deepEqual(result.defaulted, [{ id: added[2], file: 'AppTests/BrandNewTests.swift', reason: 'file not listed in the rule' }]);
  assert.equal(result.groups.flatMap(members).length, 1194, 'nothing dropped');
});

test('a test whose declaration is missing or ambiguous goes to the default group and is reported, never dropped', () => {
  const ghost = 'MadoAppTests.Ghost/ghostCase()';
  const twice = { ...realSources(), 'AppTests/TwinA.swift': 'func sharedName() {}\n', 'AppTests/TwinB.swift': 'func sharedName() {}\n' };
  const result = plan({ inventory: [...inventory, ghost, 'MadoAppTests.sharedName()'], sources: twice });
  const reasons = Object.fromEntries(result.defaulted.map(row => [row.id, row.reason]));
  assert.equal(reasons[ghost], 'declaration not found');
  assert.equal(reasons['MadoAppTests.sharedName()'], 'declared in 2 files');
  for (const id of [ghost, 'MadoAppTests.sharedName()'])
    assert.equal(result.groups[realRule().defaultGroup - 1].regular.includes(id), true);
});

test('the enclosing type resolves a name that several files declare', () => {
  const twice = { 'AppTests/One.swift': 'struct SuiteOne { @Test func same() {} }\n', 'AppTests/Two.swift': 'extension SuiteTwo { func same() {} }\n' };
  assert.deepEqual(sourceFileFor('MadoAppTests.SuiteTwo/same()', twice), { file: 'AppTests/Two.swift', reason: null });
  assert.deepEqual(sourceFileFor('MadoAppTests.Outer/SuiteOne/same()', twice), { file: 'AppTests/One.swift', reason: null });
  assert.equal(sourceFileFor('MadoAppTests.same()', twice).file, null);
  // XCTest IDs map by class and method.
  assert.deepEqual(sourceFileFor('MadoAppTests.Legacy/testOld', { 'AppTests/L.swift': 'final class Legacy: XCTestCase { func testOld() {} }' }),
    { file: 'AppTests/L.swift', reason: null });
});

test('labels match what the lane logs print', () => {
  assert.equal(labelOf('MadoAppTests.AccessProbeLaunchTests/collectsSequentialFolderPicksUntilCancel()'), 'collectsSequentialFolderPicksUntilCancel()');
  assert.equal(labelOf('MadoAppTests.zoomItemsDisabledInGrid()'), 'zoomItemsDisabledInGrid()');
  assert.equal(labelOf('MadoAppTests.Legacy/testOld'), 'Legacy/testOld');
  assert.equal(labelOf(hostedTestIDs[2]), hostedTestNames[2]);
  assert.throws(() => labelOf('not an id'), /unsupported test ID/);
});

test('the exact filter selects precisely the group, through the same RegExp test app-lane applies', () => {
  const result = plan();
  for (const entry of result.groups) {
    const expression = new RegExp(groupFilter(result, entry.group));
    const chosen = [...inventory, ...hostedTestIDs].filter(id => expression.test(id));
    assert.deepEqual(sorted(chosen), sorted(members(entry)));
  }
  // Anchored and escaped: a prefix, suffix or dot wildcard never matches.
  const expression = new RegExp(exactFilter(['MadoAppTests.a.b()']));
  assert.equal(expression.test('MadoAppTests.a.b()'), true);
  for (const id of ['MadoAppTests.aXb()', 'XMadoAppTests.a.b()', 'MadoAppTests.a.b()x']) assert.equal(expression.test(id), false);
});

test('a single-group plan (diagnostic dispatch) holds everything in group 1', () => {
  const result = plan({ mode: 'single' });
  assert.equal(result.groups.length, 1);
  assert.equal(members(result.groups[0]).length, 1191);
  assert.doesNotThrow(() => validatePlan(result));
});

test('the planner refuses duplicates, empty or malformed input', () => {
  assert.throws(() => plan({ inventory: [...inventory, inventory[0]] }), /duplicate test ID/);
  assert.throws(() => plan({ inventory: [] }), /enumerated no regular tests/);
  assert.throws(() => plan({ inventory: [...inventory, hostedTestIDs[0]], hosted: hostedTestIDs }), /duplicate|hosted ID/);
  assert.throws(() => plan({ sha: 'abc' }), /40-hex/);
  assert.throws(() => plan({ mode: 'three-group' }), /mode/);
  assert.throws(() => plan({ quarantined: ['MadoAppTests.nope()'] }), /quarantined IDs missing/);
  assert.throws(() => plan({ inventory: [...inventory, 'MadoAppTests.Other/zoomItemsDisabledInGrid()'] }), /share one log label/);
});

test('plan validation refuses a tampered plan: missing, duplicated, unknown or split-hosted members', () => {
  const good = plan();
  const tamper = change => { const copy = structuredClone(good); change(copy); return copy; };
  assert.throws(() => validatePlan(tamper(p => p.groups[1].regular.pop())), /partition the inventory/);
  assert.throws(() => validatePlan(tamper(p => p.groups[1].regular.push(p.groups[0].regular[0]))), /partition the inventory/);
  assert.throws(() => validatePlan(tamper(p => p.groups[1].regular.push('MadoAppTests.unknown()'))), /partition the inventory/);
  assert.throws(() => validatePlan(tamper(p => p.groups[1].hosted.push(p.groups[0].hosted.pop()))), /one group/);
  assert.throws(() => validatePlan(tamper(p => { p.groups[1].hosted = p.groups[0].hosted; p.groups[0].hosted = []; })), /hostedGroup/);
  assert.throws(() => validatePlan(good, { sha: '0'.repeat(40) }), /plan is for/);
  assert.throws(() => validatePlan(tamper(p => { p.kind = 'other'; })), /version 1/);
});

test('the checked-in rule is valid and the rule validator refuses broken rules', () => {
  assert.equal(validateRule(JSON.parse(readFileSync(RULE_PATH, 'utf8'))).groups, 2);
  assert.equal(realRule().hostedGroup, 1);
  const broken = change => { const copy = structuredClone(realRule()); change(copy); return copy; };
  assert.throws(() => validateRule(broken(r => { r.version = 2; })), /version 1/);
  assert.throws(() => validateRule(broken(r => { r.hostedGroup = 3; })), /hostedGroup/);
  assert.throws(() => validateRule(broken(r => { r.files['AppTests/../App/X.swift'] = 1; })), /not an AppTests Swift path/);
  assert.throws(() => validateRule(broken(r => { r.files['AppTests/A.swift'] = 0; })), /names group/);
  assert.throws(() => validateRule(broken(r => { for (const key of Object.keys(r.files)) if (r.files[key] === 2) r.files[key] = 1; })), /without files/);
  assert.equal(groupForFile('AppTests/Issue1011CaptureBarMenuTests.swift', realRule()).via, 'file');
  assert.equal(groupForFile(null, realRule()).via, 'default');
});

test('the CLI plans from a recorded inventory and serves outputs, check and filter', () => {
  const dir = mkdtempSync(path.join(tmpdir(), 'app-groups-cli-'));
  const out = path.join(dir, 'plan.json');
  const cli = args => spawnSync(process.execPath, [fileURLToPath(new URL('./app-groups.mjs', import.meta.url)), ...args],
    { encoding: 'utf8', cwd: root });
  const made = cli(['plan', '--out', out, '--sha', SHA, '--mode', 'two-group', '--root', root,
    '--inventory', fileURLToPath(new URL('./fixtures/app-groups/inventory-f3f411bf.json', import.meta.url))]);
  assert.equal(made.status, 0, made.stderr);
  assert.match(made.stdout, /group 1: 533 regular, 8 hosted/);
  assert.match(made.stdout, /group 2: 650 regular, 0 hosted/);
  const outputs = cli(['outputs', '--plan', out]);
  assert.equal(outputs.status, 0, outputs.stderr);
  assert.match(outputs.stdout, /^groups=\[1,2\]$/m);
  assert.match(outputs.stdout, /^mode=two-group$/m);
  assert.match(outputs.stdout, /^plan_sha256=[0-9a-f]{64}$/m);
  assert.equal(cli(['check', '--plan', out, '--sha', SHA, '--group', '2']).status, 0);
  assert.notEqual(cli(['check', '--plan', out, '--sha', '0'.repeat(40), '--group', '2']).status, 0);
  assert.notEqual(cli(['check', '--plan', out, '--group', '3']).status, 0);
  const filter = cli(['filter', '--plan', out, '--group', '1']);
  assert.equal(filter.status, 0);
  assert.equal(filter.stdout, groupFilter(JSON.parse(readFileSync(out, 'utf8')), 1));
  const single = path.join(dir, 'single.json');
  assert.equal(cli(['plan', '--out', single, '--sha', SHA, '--mode', 'single', '--root', root,
    '--inventory', fileURLToPath(new URL('./fixtures/app-groups/inventory-f3f411bf.json', import.meta.url))]).status, 0);
  assert.match(cli(['outputs', '--plan', single]).stdout, /^groups=\[1\]$/m);
  assert.notEqual(cli(['filter', '--plan', single, '--group', '1']).status, 0, 'single runs the unfiltered lane');
  mkdirSync(path.join(dir, 'x'));
  writeFileSync(path.join(dir, 'x', 'bad.json'), '{}');
  assert.notEqual(cli(['outputs', '--plan', path.join(dir, 'x', 'bad.json')]).status, 0);
});

import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const skill = fileURLToPath(new URL('../', import.meta.url));
const script = name => path.join(skill, 'scripts', name);
const mandatoryNames = ['diffcheck', 'swift', 'lcov', 'xcodegen', 'xcodebuild', 'apptests', 'node', 'ledger', 'design', 'source-scans'];
const gates = (overrides = {}) => mandatoryNames.map(name => ({ name, command: name, exitCode: overrides[name] ?? 0,
  ...(name === 'apptests' ? { keyLine: 'Tests run: 2, Failures: 0, Errors: 0, Skipped: 0' } : {}) }));
function run(cmd, args, cwd, input) {
  return spawnSync(cmd, args, { cwd, encoding: 'utf8', input });
}
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-verify-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  for (const args of [['init', '-q'], ['config', 'user.email', 'fixture@example.invalid'], ['config', 'user.name', 'Fixture']]) assert.equal(run('git', args, dir).status, 0);
  fs.writeFileSync(path.join(dir, 'sample.test.swift'), 'func testOne() { #expect(true) }\n');
  const rules = path.join(dir, '.agents/skills/mado-verify/scripts/app-facing-rules.json');
  fs.mkdirSync(path.dirname(rules), { recursive: true });
  fs.writeFileSync(rules, JSON.stringify({ version: 1, rules: [{ type: 'prefix', path: 'AppTests/' }, { type: 'exact', path: 'project.yml' }] }));
  run('git', ['add', 'sample.test.swift', '.agents'], dir); run('git', ['commit', '-qm', 'base'], dir);
  const base = run('git', ['rev-parse', 'HEAD'], dir).stdout.trim();
  run('git', ['update-ref', 'refs/remotes/origin/main', base], dir);
  return { dir, base, head: () => run('git', ['rev-parse', 'HEAD'], dir).stdout.trim(), commit: () => { run('git', ['add', 'sample.test.swift'], dir); run('git', ['commit', '-qm', 'change'], dir); } };
}

test('integrity scan reports assertion removal, skips, retry, timeout, exit and counts', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), 'func testOne() { #expect(true == true); XCTSkip(); .disabled("reason"); retry(); exit(0) }\nfunc testTwo() {}\n');
  f.commit();
  const r = run('node', [script('test-integrity.mjs'), '--base', f.base], f.dir);
  assert.equal(r.status, 0, r.stderr);
  const report = JSON.parse(r.stdout);
  for (const type of ['assertion-removed', 'skip', 'retry', 'exit-zero']) assert.ok(report.hits.some(x => x.type === type), type);
  assert.equal(report.testCounts.before, 1); assert.equal(report.testCounts.after, 2);
  assert.ok(report.receipts.some(x => x.status === 'MISSING-RED'));
});

test('integrity scan ignores a non-test script whose name contains test', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'test-integrity.mjs'), 'const retry = 1;\n');
  run('git', ['add', 'test-integrity.mjs'], f.dir); run('git', ['commit', '-qm', 'script'], f.dir);
  const r = run('node', [script('test-integrity.mjs'), '--base', f.base], f.dir);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).hits.length, 0);
});

test('integrity counts Swift Testing declarations and ignores budget increases', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test func a() {}\n@Test("x") func b() {}\n@Test(.timeLimit(.seconds(40))) func c() {}\n// @Test func ignored() {}\nlet sample = "@Test func ignoredAgain() {}"\n');
  f.commit();
  const r = run('node', [script('test-integrity.mjs'), '--base', f.base], f.dir);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).testCounts.after, 3);
});

test('integrity flags real weakening and ignores comments and process timeouts', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test(.timeLimit(.seconds(20))) func a() { #expect(value) }\n');
  f.commit();
  const before = f.head();
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test(.disabled("reason")) func a() { }\n// timeout and skip in a comment\nspawnSync(cmd, [], { timeout: 3000 })\n');
  f.commit();
  const r = run('node', [script('test-integrity.mjs'), '--base', before], f.dir);
  assert.equal(r.status, 0, r.stderr);
  const types = JSON.parse(r.stdout).hits.map(hit => hit.type);
  assert.ok(types.includes('assertion-removed'));
  assert.ok(types.includes('skip'));
  assert.ok(types.includes('timeout'));
  assert.equal(JSON.parse(r.stdout).hits.some(hit => /comment|spawnSync/.test(hit.text)), false);
});

test('integrity groups matching findings with every location', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test func a() {}\n@Test func a() {}\n');
  f.commit(); const before = f.head();
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test(.disabled("reason")) func a() {}\n@Test(.disabled("reason")) func a() {}\n');
  f.commit();
  const r = run('node', [script('test-integrity.mjs'), '--base', before], f.dir);
  assert.equal(r.status, 0, r.stderr);
  const skipped = JSON.parse(r.stdout).hits.filter(hit => hit.type === 'skip');
  assert.equal(skipped.length, 1);
  assert.deepEqual(skipped[0].locations.map(x => x.line), [1, 2]);
});

test('integrity catches a shortened test timeout and enabled flip', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test(.enabled(if: true)) func a() {}\ntest("a", { timeout: 1000 }, fn)\n');
  f.commit(); const before = f.head();
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), '@Test(.enabled(if: false)) func a() {}\ntest("a", { timeout: 500 }, fn)\n');
  f.commit();
  const r = run('node', [script('test-integrity.mjs'), '--base', before], f.dir);
  assert.equal(r.status, 0, r.stderr);
  const types = JSON.parse(r.stdout).hits.map(hit => hit.type);
  assert.ok(types.includes('skip'));
  assert.ok(types.includes('timeout'));
});

test('evidence renderer scans privacy and record writer requires a real comment URL', t => {
  const f = fixture(t);
  const data = { issue: 648, task: 'i648', branch: 'test', head: f.base, mainTip: f.base, mergeBase: f.base, gates: gates(), integrity: 'none', byType: [{ behavior: 'tool', expected: 'pass', actual: 'pass', result: 'PASS' }], notVerified: ['none'] };
  const source = path.join(f.dir, 'input.json'); fs.writeFileSync(source, JSON.stringify(data));
  const rendered = run('node', [script('evidence.mjs'), 'render', source], f.dir);
  assert.equal(rendered.status, 0, rendered.stderr);
  assert.match(rendered.stdout, /<!-- mado-verify issue=648 task=i648 head=/);
  assert.match(rendered.stdout, /#### NOT VERIFIED/);
  data.integrity = '/Users/private-name'; fs.writeFileSync(source, JSON.stringify(data));
  assert.notEqual(run('node', [script('evidence.mjs'), 'render', source], f.dir).status, 0);
  data.integrity = 'none'; fs.writeFileSync(source, JSON.stringify(data));
  assert.notEqual(run('node', [script('evidence.mjs'), 'record', source], f.dir).status, 0);
  data.commentUrl = 'https://github.com/anzchy/mado/issues/648#issuecomment-123'; fs.writeFileSync(source, JSON.stringify(data));
  assert.equal(run('node', [script('evidence.mjs'), 'record', source], f.dir).status, 0);
  assert.equal(JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${f.base}.json`))).head, f.base);
});

function check(f, head, extra = ['--issue', '648']) {
  return run('node', [script('evidence.mjs'), 'check', '--head', head, ...extra], f.dir);
}
function recordAttempt(f, data) {
  const source = path.join(f.dir, '.build/input.json');
  fs.mkdirSync(path.dirname(source), { recursive: true });
  fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head: f.head(), mainTip: f.base, mergeBase: f.base, integrity: 'none', byType: [], notVerified: ['none'], commentUrl: 'https://github.com/anzchy/mado/issues/648#issuecomment-9', gates: gates(), ...data }));
  const r = run('node', [script('evidence.mjs'), 'record', source], f.dir);
  return r;
}
function recordFor(f, data) {
  const r = recordAttempt(f, data);
  assert.equal(r.status, 0, r.stderr);
}

test('manual check passes on a complete record for the head, also via --worktree and a SHA prefix', t => {
  const f = fixture(t);
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), 'func testTwo() {}\n'); f.commit();
  recordFor(f, {});
  const ok = check(f, f.head());
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, new RegExp(`^OK head=${f.head()} issue=648 comment=https://github\\.com/anzchy/mado/issues/648#issuecomment-9$`, 'm'));
  const other = fs.mkdtempSync(path.join(os.tmpdir(), 'mado-check-cwd-')); t.after(() => fs.rmSync(other, { recursive: true, force: true }));
  const remote = run('node', [script('evidence.mjs'), 'check', '--head', f.head().slice(0, 9), '--issue', '648', '--worktree', f.dir], other);
  assert.equal(remote.status, 0, remote.stderr);
});

test('manual check at the worktree HEAD applies the clean-tree check and says so', t => {
  const f = fixture(t);
  recordFor(f, {});
  const ok = check(f, f.head());
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, /^case=at-head /m);
});

test('manual check after a rebase: the audited head record still passes once the worktree HEAD moved on', t => {
  const f = fixture(t);
  recordFor(f, {});
  const old = f.head();
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), 'func testTwo() {}\n'); f.commit();
  const moved = check(f, old);
  assert.equal(moved.status, 0, moved.stderr);
  assert.match(moved.stdout, new RegExp(`^case=head-moved worktree HEAD ${f.head()} is not ${old}`, 'm'));
  assert.match(moved.stdout, new RegExp(`^OK head=${old} issue=648 `, 'm'));
  fs.appendFileSync(path.join(f.dir, 'sample.test.swift'), '// dirty, but the worktree is no longer at the audited head\n');
  assert.equal(check(f, old).status, 0);
});

test('manual check fails when there is no record for the head', t => {
  const f = fixture(t);
  recordFor(f, {});
  const old = f.head();
  fs.writeFileSync(path.join(f.dir, 'sample.test.swift'), 'func testTwo() {}\n'); f.commit();
  const missing = check(f, f.head());
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /no mado-verify record/);
  const forged = path.join(f.dir, '.build/mado-verify', `${f.head()}.json`);
  fs.writeFileSync(forged, JSON.stringify({ ...JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${old}.json`), 'utf8')), head: old }));
  assert.match(check(f, f.head()).stderr, /record head/);
});

test('manual check fails on a failed or missing gate', t => {
  const f = fixture(t);
  recordFor(f, { gates: gates({ swift: 1 }) });
  const failed = check(f, f.head());
  assert.equal(failed.status, 1);
  assert.match(failed.stderr, /failed swift: 1/);
  recordFor(f, { gates: gates().slice(1) });
  assert.match(check(f, f.head()).stderr, /missing diffcheck/);
});

test('1043 product-only evidence binds source-scans while tooling evidence may skip it', t => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.dir, 'App'));
  fs.writeFileSync(path.join(f.dir, 'App/Mado.swift'), 'struct Mado {}\n');
  assert.equal(run('git', ['add', 'App/Mado.swift'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'product change'], f.dir).status, 0);
  const productGates = gates().filter(g => g.name !== 'source-scans').map(g => g.name === 'node' ? { ...g, scopeSkip: 'implementer product-only diff' } : g);
  recordFor(f, { role: 'implementer', gates: productGates });
  const missing = check(f, f.head());
  assert.equal(missing.status, 1, missing.stderr);
  assert.match(missing.stderr, /source-scans.*product-only diff/);
  recordFor(f, { role: 'implementer', gates: [...productGates, { name: 'source-scans', command: 'source scans', exitCode: 1 }] });
  const failed = check(f, f.head());
  assert.equal(failed.status, 1, failed.stderr);
  assert.match(failed.stderr, /source-scans.*product-only diff/);
  recordFor(f, { role: 'implementer', gates: [...productGates, { name: 'source-scans', command: 'source scans', exitCode: 0 }] });
  assert.equal(check(f, f.head()).status, 0);

  assert.equal(run('git', ['update-ref', 'refs/remotes/origin/main', f.head()], f.dir).status, 0);
  fs.mkdirSync(path.join(f.dir, '.agents'), { recursive: true });
  fs.writeFileSync(path.join(f.dir, '.agents/tool.mjs'), 'export const tool = true;\n');
  assert.equal(run('git', ['add', '.agents/tool.mjs'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'tooling change'], f.dir).status, 0);
  recordFor(f, { gates: gates() });
  assert.equal(check(f, f.head()).status, 0);
});

test('1043 fix1 checks source-scans from the diff, execution evidence, and role', t => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.dir, 'App'));
  fs.writeFileSync(path.join(f.dir, 'App/Mado.swift'), 'struct Mado {}\n');
  assert.equal(run('git', ['add', 'App/Mado.swift'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'product change'], f.dir).status, 0);
  const scan = { name: 'source-scans', command: 'node --test source-scans', exitCode: 0, keyLine: 'pass 12' };
  const recorded = (list, role = 'implementer') => { recordFor(f, { role, gates: list }); return check(f, f.head()); };
  const withoutScan = gates().filter(g => g.name !== 'source-scans');
  const skipMessages = ['source-scans=skipped', 'source-scans lane skipped', 'skipped (not run)', 'lane skipped', 'skip'];
  const textualSkips = skipMessages.flatMap(message => ['command', 'keyLine'].map(field =>
    [...withoutScan, { ...scan, [field]: message }]));
  for (const list of [withoutScan, [...withoutScan, { ...scan, exitCode: 1 }],
    [...withoutScan, { ...scan, scopeSkip: 'not run' }],
    [...withoutScan, { ...scan, notVerified: 'not run' }], ...textualSkips]) {
    const result = recorded(list);
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr, /source-scans.*product-only diff/);
  }
  assert.equal(recorded([...withoutScan, scan]).status, 0);
  assert.equal(recorded([...withoutScan, { ...scan, keyLine: 'tests 12, pass 10, fail 0, skipped 2' }]).status, 0);
  assert.equal(recorded([...withoutScan, { ...scan, keyLine: 'ℹ skipped 2' }]).status, 0);
  const nonImplementer = recorded(gates().map(g => g.name === 'node' ? { ...g, scopeSkip: 'not run' } : g), 'delegator');
  assert.equal(nonImplementer.status, 1);
  assert.match(nonImplementer.stderr, /node scope skip refused/);
  assert.equal(run('git', ['update-ref', 'refs/remotes/origin/main', f.head()], f.dir).status, 0);
  fs.mkdirSync(path.join(f.dir, '.agents'), { recursive: true });
  fs.writeFileSync(path.join(f.dir, '.agents/tool.mjs'), 'export const tool = true;\n');
  assert.equal(run('git', ['add', '.agents/tool.mjs'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'tooling change'], f.dir).status, 0);
  assert.equal(recorded([...withoutScan, { ...scan, exitCode: 1 }]).status, 0);
  assert.equal(run('git', ['update-ref', 'refs/remotes/origin/main', f.head()], f.dir).status, 0);
  fs.appendFileSync(path.join(f.dir, 'App/Mado.swift'), 'struct More {}\n');
  fs.writeFileSync(path.join(f.dir, '.agents/another.mjs'), 'export const another = true;\n');
  assert.equal(run('git', ['add', 'App/Mado.swift', '.agents/another.mjs'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'mixed change'], f.dir).status, 0);
  assert.equal(recorded(withoutScan).status, 0);
});

test('1043 fix1 rechecks pre-916 implementer evidence without a scan entry', t => {
  const f = fixture(t);
  fs.mkdirSync(path.join(f.dir, 'App'));
  fs.writeFileSync(path.join(f.dir, 'App/Mado.swift'), 'struct Mado {}\n');
  assert.equal(run('git', ['add', 'App/Mado.swift'], f.dir).status, 0);
  assert.equal(run('git', ['commit', '-qm', 'product change'], f.dir).status, 0);
  recordFor(f, { role: 'implementer', gates: gates().filter(g => g.name !== 'source-scans').map(g =>
    g.name === 'node' ? { ...g, scopeSkip: 'product-only diff' } : g) });
  const file = path.join(f.dir, '.build/mado-verify', `${f.head()}.json`);
  const old = JSON.parse(fs.readFileSync(file, 'utf8'));
  old.recordedAt = '2026-11-27T14:25:19.000Z';
  fs.writeFileSync(file, JSON.stringify(old));
  assert.equal(check(f, f.head()).status, 0);
  old.recordedAt = '2026-11-27T14:25:20.000Z';
  fs.writeFileSync(file, JSON.stringify(old));
  assert.match(check(f, f.head()).stderr, /missing source-scans for product-only diff/);
});

test('manual check fails on a missing or foreign commentUrl', t => {
  const f = fixture(t);
  recordFor(f, {});
  const file = path.join(f.dir, '.build/mado-verify', `${f.head()}.json`);
  const record = JSON.parse(fs.readFileSync(file, 'utf8'));
  for (const commentUrl of [undefined, '', 'https://github.com/anzchy/mado/issues/649#issuecomment-9', 'https://example.com/x',
    'https://github.com/someone/mado/issues/648#issuecomment-9', 'https://github.com/anzchy/other/issues/648#issuecomment-9']) {
    fs.writeFileSync(file, JSON.stringify({ ...record, commentUrl }));
    const r = check(f, f.head());
    assert.equal(r.status, 1, String(commentUrl));
    assert.match(r.stderr, /commentUrl/);
  }
});

test('record refuses a comment URL from another repository with the same issue number', t => {
  const f = fixture(t);
  const source = path.join(f.dir, '.build/input.json');
  fs.mkdirSync(path.dirname(source), { recursive: true });
  for (const commentUrl of ['https://github.com/someone/mado/issues/648#issuecomment-9', 'https://github.com/anzchy/picsee-fork/issues/648#issuecomment-9']) {
    fs.writeFileSync(source, JSON.stringify({ issue: 648, task: 'i648', branch: 'test', head: f.head(), integrity: 'none', byType: [], notVerified: ['none'], commentUrl, gates: gates() }));
    const r = run('node', [script('evidence.mjs'), 'record', source], f.dir);
    assert.notEqual(r.status, 0, commentUrl);
    assert.match(r.stderr, /anzchy\/mado/);
  }
});

test('manual check requires --issue and fails when the record is for another issue', t => {
  const f = fixture(t);
  recordFor(f, {});
  const none = check(f, f.head(), []);
  assert.equal(none.status, 1);
  assert.match(none.stderr, /--issue/);
  const wrong = check(f, f.head(), ['--issue', '649']);
  assert.equal(wrong.status, 1);
  assert.match(wrong.stderr, /record is for issue #648, not #649/);
  assert.equal(check(f, f.head(), ['--issue', 'x']).status, 1);
  assert.equal(check(f, f.head(), ['--issue', '648']).status, 0);
});

test('manual check fails on tracked changes and on bad usage', t => {
  const f = fixture(t);
  recordFor(f, {});
  fs.appendFileSync(path.join(f.dir, 'sample.test.swift'), '// dirty\n');
  assert.match(check(f, f.head()).stderr, /tracked changes/);
  assert.equal(run('node', [script('evidence.mjs'), 'check'], f.dir).status, 1);
  assert.equal(run('node', [script('evidence.mjs'), 'check', '--head', 'zzz'], f.dir).status, 1);
});

// #901: the briefed worktree is a task worktree named <issue>-<slug>, never the pane home.
const taskTarget = (f, slug = 'target') => path.join(path.dirname(f.dir), `651-${path.basename(f.dir)}-${slug}`);
test('mark-target writes complete dispatch identity', t => {
  const f = fixture(t), target = taskTarget(f);
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  assert.equal(run('git', ['worktree', 'add', '-q', '-b', 'task/651-feature', target], f.dir).status, 0);
  const handoff = path.join(f.dir, 'round-handoff.md');
  const r = run('node', [script('mark-target.mjs'), f.dir, target, '651', 'i651-20261111-a', handoff], f.dir);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify/target-worktree'))), { worktree: fs.realpathSync(target), branch: 'task/651-feature', issue: 651, task: 'i651-20261111-a', handoff });
});

test('manual check requires the apptests gate; a recorded skip is exit 0 with the summary line', t => {
  const f = fixture(t);
  recordFor(f, { gates: gates().filter(g => g.name !== 'apptests') });
  assert.match(check(f, f.head()).stderr, /missing apptests/);
  fs.mkdirSync(path.join(f.dir, 'docs'), { recursive: true });
  fs.writeFileSync(path.join(f.dir, 'docs/note.md'), 'scope-only change\n');
  run('git', ['add', 'docs/note.md'], f.dir); run('git', ['commit', '-qm', 'docs'], f.dir);
  recordFor(f, { gates: gates().map(g => g.name === 'apptests' ? { ...g, keyLine: 'apptests=skip (no App-facing change)' } : g) });
  assert.equal(check(f, f.head()).status, 0);
});
test('1044 evidence records and renders retained permission skips with hosted CI binding', t => {
  const f = fixture(t);
  const app = {name:'apptests', command:'retained App lane', exitCode:0, skippedPermission:2,
    keyLine:'Tests run: 1023, Failures: 0, Errors: 0, Skipped: 2; skipped-permission=2; hosted CI binding'};
  recordFor(f, {gates:gates().map(g => g.name === 'apptests' ? app : g)});
  const record = JSON.parse(fs.readFileSync(path.join(f.dir,'.build/mado-verify',`${f.head()}.json`)));
  assert.equal(record.lanes.apptests.status,'skipped-permission');
  assert.equal(check(f,f.head()).status,0);
  const input = path.join(f.dir,'.build/input.json');
  const rendered = run('node',[script('evidence.mjs'),'render',input],f.dir);
  assert.match(rendered.stdout,/skipped-permission=2; hosted CI binding/);
  const saved = fs.readFileSync(path.join(f.dir,'.build/mado-verify',`${f.head()}.json`),'utf8');
  for(const broken of [{...app,exitCode:70},{...app,skippedPermission:3},{...app,keyLine:'Tests run: 1023, Failures: 0, Errors: 0, Skipped: 0'}]) {
    assert.notEqual(recordAttempt(f,{gates:gates().map(g => g.name === 'apptests' ? broken : g)}).status,0);
    assert.equal(fs.readFileSync(path.join(f.dir,'.build/mado-verify',`${f.head()}.json`),'utf8'),saved);
  }
});

test('direct scope skips are recorded as scope skips, not executed lanes', t => {
  const f = fixture(t);
  recordFor(f, { gates: gates().map(g => g.name === 'swift' ? { ...g, scopeSkip: 'no native inputs' } : g) });
  const record = JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${f.head()}.json`)));
  assert.equal(record.lanes.swift.status, 'scope-skip');
  assert.equal(check(f, f.head()).status, 0);
});

test('a Codex apptests NOT VERIFIED entry passes the check with a warning; other gates cannot use it', t => {
  const f = fixture(t);
  const reason = 'Codex sandbox: NSApp.isActive=false keyWindow=nil';
  recordFor(f, { gates: gates().map(g => g.name === 'apptests' ? { ...g, exitCode: 70, notVerified: reason } : g) });
  const ok = check(f, f.head());
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(ok.stdout, /apptests NOT VERIFIED: Codex sandbox/);
  assert.match(ok.stdout, /owner-gates/);
  const saved = fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${f.head()}.json`), 'utf8');
  assert.match(recordAttempt(f, { gates: gates().map(g => g.name === 'apptests' ? { ...g, exitCode: 70, notVerified: '' } : g) }).stderr, /incomplete gates cannot replace existing complete record/);
  for (const exitCode of [1, 2, 65]) {
    const failed = recordAttempt(f, { gates: gates().map(g => g.name === 'apptests' ? { ...g, exitCode, notVerified: reason } : g) });
    assert.equal(failed.status, 1, `exit ${exitCode}`);
    assert.match(failed.stderr, /incomplete gates cannot replace existing complete record/);
  }
  assert.match(recordAttempt(f, { gates: gates().map(g => g.name === 'swift' ? { ...g, exitCode: 1, notVerified: reason } : g) }).stderr, /incomplete gates cannot replace existing complete record/);
  assert.equal(fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${f.head()}.json`), 'utf8'), saved);
});

test('direct NOT VERIFIED App lane is recorded as not-verified provenance', t => {
  const f = fixture(t);
  recordFor(f, { gates: gates().map(g => g.name === 'apptests'
    ? { ...g, exitCode: 70, notVerified: 'no key window' } : g) });
  const record = JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify', `${f.head()}.json`)));
  assert.equal(record.lanes.apptests.status, 'not-verified');
  assert.equal(check(f, f.head()).status, 0);
});

test('mark-target prefers an explicit task branch over the worktree current branch', t => {
  // #901: a worktree on another named branch is refused, so the explicit branch applies to a detached task worktree.
  const f = fixture(t), target = taskTarget(f);
  t.after(() => fs.rmSync(target, { recursive: true, force: true }));
  assert.equal(run('git', ['worktree', 'add', '-q', '--detach', target], f.dir).status, 0);
  const handoff = path.join(f.dir, 'round-handoff.md');
  const r = run('node', [script('mark-target.mjs'), f.dir, target, '651', 'i651-a', handoff, 'tooling/651-task'], f.dir);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(fs.readFileSync(path.join(f.dir, '.build/mado-verify/target-worktree'))).branch, 'tooling/651-task');
  const bad = run('node', [script('mark-target.mjs'), f.dir, target, '651', 'i651-a', handoff, 'bad..branch'], f.dir);
  assert.notEqual(bad.status, 0);
  assert.match(bad.stderr, /invalid branch/);
});

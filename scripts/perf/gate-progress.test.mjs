import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFileSync, closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { snapshot } from './gate-progress.mjs';
import { gateExitCode, summaryLine } from '../../.agents/skills/mado-verify/scripts/tdd-separation.mjs';

const head = '0123456789abcdef0123456789abcdef01234567';
const header = `head=${head}\n`;
const early = header + 'swift=0\nlcov=0\n';
const path = name => fileURLToPath(new URL(name, import.meta.url));
function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'mado-progress-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, 'summary.txt');
  const run = (name, ...args) => spawnSync(process.execPath, [path(name), file, '--head', head, ...args],
    { encoding: 'utf8', timeout: 5000 });
  function read(status = 0, ...args) {
    const result = run('./gate-progress.mjs', ...args);
    assert.equal(result.status, status, result.stderr);
    return JSON.parse(result.stdout.trim().split('\n').at(-1));
  }
  return { file, read, rows: () => run('../agents/gates-rows.mjs').stdout };
}

test('CLI only reports complete records, never replaces formal evidence or writes into a running summary', t => {
  const { file, read, rows } = fixture(t);
  assert.equal(read().state, 'waiting');
  let bytes = '';
  for (const [append, state, swift, lcov] of [
    ['', 'waiting', 'pending', 'pending'],
    [header.slice(0, 15), 'waiting', 'pending', 'pending'],
    [header.slice(15) + 'role=delegator\nload=4 mem_free=48% pressure=1\nswift=0', 'running', 'pending', 'pending'],
    ['\nlcov=0', 'running', 'pass', 'pending'],
    ['\nPackage: totals\n', 'running', 'pass', 'pass'],
    ['node=1\n', 'running', 'pass', 'pass'],
    ['DONE\n', 'done', 'pass', 'pass'],
  ]) {
    appendFileSync(file, append);
    bytes += append;
    const view = read();
    assert.equal(view.diagnosticOnly, true);
    assert.equal(view.state, state);
    assert.equal(view.swift, swift);
    assert.equal(view.lcov, lcov);
    assert.deepEqual(view.failures, bytes.includes('node=1') ? { node: 1 } : {});
    if (state !== 'waiting') {
      assert.equal(view.head, head);
      if (state === 'done') assert.match(rows(), /node-tooling \| FAIL/);
      else assert.doesNotMatch(rows(), /\| PASS \|/);
    }
    assert.equal(readFileSync(file, 'utf8'), bytes);
  }
});

function invalid(text, expected) {
  const view = snapshot(text, expected);
  assert.equal(view.state, 'invalid', text);
  assert.equal(view.swift, 'invalid');
  assert.equal(view.lcov, 'invalid');
}

test('full SHA comparison rejects every one-character mismatch and malformed or absent identity', () => {
  for (let i = 0; i < head.length; i++) {
    const other = head.slice(0, i) + (head[i] === '0' ? '1' : '0') + head.slice(i + 1);
    invalid(early, other);
    assert.equal(snapshot(early.replace(head, other), other).swift, 'pass');
  }
  for (const bad of ['', head.slice(0, 7), head.slice(0, 39), head + 'a', 'z'.repeat(40)]) {
    invalid(early, bad);
    invalid(early.replace(head, bad), head);
  }
  invalid(early, undefined);
  invalid('swift=0\nlcov=0\n', head);
});

test('ambiguous, malformed, refused and post-DONE records invalidate the snapshot', () => {
  for (const line of ['head=' + head, 'head=' + 'a'.repeat(40), ' head = ' + head,
    'swift=0', 'swift=1', ' swift = 0', 'lcov=0', 'lcov=1', 'lcov = 0',
    'node=0\nnode=0', 'design=1\n design = 0', 'DONE\nDONE', 'DONE\nnode=1',
    'owner-gates: refused: dirty', 'refused: preflight: load', 'result=no evidence']) {
    invalid(early + line + '\n', head);
  }
  for (const line of ['swift=0junk', 'lcov=00', 'swift=pass', 'lcov=-1', 'swift=', 'node=0 trailing']) {
    invalid(header + line + '\n', head);
  }
});

test('Swift failure, coverage-only failure and native skip remain distinct', () => {
  for (const [records, swift, lcov, failures] of [
    ['swift=0\nlcov=1\n', 'pass', 'fail', { lcov: 1 }],
    ['swift=70\nswift: failed=unknown\nlcov=1\n', 'fail', 'fail', { swift: 70, lcov: 1 }],
    ['swift=skipped (no native inputs)\nlcov=skipped (no native inputs)\n', 'skipped', 'skipped', {}],
  ]) {
    const view = snapshot(header + records, head);
    assert.deepEqual([view.swift, view.lcov, view.failures], [swift, lcov, failures]);
  }
});

test('each later failure stays visible through reruns, successful lanes and DONE', t => {
  const { file, read } = fixture(t);
  const failures = ['xcodegen=1', 'xcodebuild=1', 'apptests-retained=1 4/3', 'apptests-hosted=1',
    'apptests=1', 'node=1', 'source-scans=70 files=unavailable', 'ledger=1', 'diffcheck=1', 'design=1'];
  for (const lines of [...failures.map(line => [line]), failures]) {
    const expected = Object.fromEntries(lines.map(line => {
      const [name, code] = line.split('=');
      return [name, parseInt(code, 10)];
    }));
    let bytes = early + lines.join('\n') + '\n';
    writeFileSync(file, bytes);
    assert.deepEqual(read().failures, expected);
    const end = (expected.node ? 'node-rerun=0 log=again\nnode-verdict=flaky (attempt1=1 rerun=0)\n' : '') +
      (expected.design ? '' : 'design=0\n') + 'DONE\n';
    appendFileSync(file, end);
    assert.deepEqual(read().failures, expected);
    assert.equal(readFileSync(file, 'utf8'), bytes + end);
  }
  const view = snapshot(early + 'apptests-retained=0 4/0 skipped-permission=2\napptests=0 skipped-permission=2\n' +
    'apptests-hosted=skipped (OWNER_GATES_HOSTED=0; hosted CI binding)\nsource-scans=0 files=a,b\n' +
    'node=skipped (implementer run)\ntdd-separation=error (report-only)\nDONE\n', head);
  assert.equal(view.state, 'done');
  assert.deepEqual(view.failures, {});
  assert.match(view.advisory, /error/);
});

test('a rewrite discards old passes and a watch timeout leaves the writer free to finish', t => {
  const { file, read } = fixture(t);
  writeFileSync(file, early);
  assert.equal(read().swift, 'pass');
  writeFileSync(file, early.replace(head, 'b'.repeat(40)));
  assert.equal(read(2).state, 'invalid');
  writeFileSync(file, header + 'swift=0');
  const partial = read();
  assert.equal(partial.swift, 'pending');
  assert.deepEqual(read(), partial);
  const writer = openSync(file, 'a');
  t.after(() => closeSync(writer));
  const timedOut = read(124, '--watch', '30');
  assert.equal(timedOut.state, 'timeout');
  assert.equal(timedOut.swift, 'pending');
  appendFileSync(writer, '\nlcov=0\nDONE\n');
  assert.equal(read(0, '--watch', '1000').state, 'done');
  assert.equal(readFileSync(file, 'utf8'), early + 'DONE\n');
});

test('only the SHA value may vary in case, never a header, lane or duplicate key', () => {
  assert.equal(snapshot(early.replace(head, head.toUpperCase()), head).swift, 'pass');
  assert.equal(snapshot(early, head.toUpperCase()).lcov, 'pass');
  invalid(early + 'HEAD=' + 'b'.repeat(40) + '\nDONE\n', head);
  for (const key of ['head', 'swift', 'lcov']) {
    invalid(early.replace(key + '=', key.toUpperCase() + '='), head);
    invalid(early + key.toUpperCase() + '=1\n', head);
  }
  for (const key of ['nOde', 'AppTests-hosted', 'LEDGER', 'xcodeBuild', 'Source-Scans']) {
    invalid(early + key + '=1\nDONE\n', head);
  }
});

function checkFailures(records, expected) {
  for (const end of ['', 'DONE\n']) {
    const view = snapshot(header + records + end, head);
    assert.equal(view.state, end ? 'done' : 'running', records);
    assert.deepEqual(view.failures, expected, records);
  }
}

test('#1124 every owner-gates lane reports nonzero exits through reruns and DONE', () => {
  const writer = readFileSync(path('../../.agents/skills/mado-delegator/scripts/owner-gates.sh'), 'utf8');
  const lanes = new Set();
  for (const line of writer.split('\n')) {
    if (/^\s*#/.test(line)) continue;
    for (const [, name] of line.matchAll(/(?:^|[\s;&|])lane_result\s+(\S+)/g)) {
      assert.match(name, /^[a-z][a-z0-9-]*$/, line);
      lanes.add(name);
    }
  }
  assert.ok(lanes.has('swift') && lanes.has('apptests') && lanes.has('design'));
  const expected = {};
  let records = '';
  for (const name of lanes) {
    const value = name === 'apptests-retained' ? '65 0/0' : name === 'source-scans' ? '70 files=unavailable' : '1';
    records += `${name}=${value}\n`;
    expected[name] = parseInt(value, 10);
  }
  checkFailures(records, expected);
  checkFailures(records + 'node-rerun=0 log=second.log files=a\n', expected);
  checkFailures('swift=0\nlcov=0\napptests=skip (no App-facing change)\n' +
    'node=skipped (implementer run)\nsource-scans=0 files=a,b\n', {});
});

test('#1124 unfamiliar failures exclude writer metadata, reruns and numeric test names', () => {
  const facts = 'load=4 mem_free=48% pressure=1\ncompeting-heavy=7\nrole-env-ignored=4 (ignored)\n' +
    'node-excepted=8 (a, b)\nnode-attempt1=1 log=first.log files=a\n' +
    'node-failed-test=7\nnode-failed-test=7\nswift: failed=1\n';
  checkFailures('newlane=1\nfuture-lane=255\nother=0\n' + facts + 'node-rerun=1\n',
    { newlane: 1, 'future-lane': 255 });
  checkFailures('node-audit=2\n' + facts + 'node-rerun=0\nnode=1\n', { 'node-audit': 2, node: 1 });
  checkFailures('future-check=70 files=unavailable\n', { 'future-check': 70 });
  for (const record of ['newlane=1\nnewlane=0', 'other=0\nother=0', 'Newlane=1', ' future-lane = 1']) {
    invalid(header + record + '\n', head);
  }
});

test('#1124 TDD summaries follow gateExitCode for every mode, verdict and required flag', () => {
  for (const mode of ['report-only', 'mandatory']) {
    for (const verdict of ['pass', 'skipped', 'error', 'refused', 'unknown']) {
      for (const required of [true, false, undefined]) {
        const report = { mode, verdict, required, reason: 'fixture mode=report-only required=no',
          counts: { receipts: 1, held: 0, refused: 0, unknown: 0, waived: 0, exceptions: 0 } };
        const record = summaryLine(report);
        const code = gateExitCode(report, mode, required);
        checkFailures(record + '\n', code ? { 'tdd-separation': code } : {});
        assert.equal(snapshot(header + record + '\nDONE\n', head).advisory, record.slice('tdd-separation='.length));
      }
    }
  }
  checkFailures('tdd-separation=error (no result line; exit 70; see p-tdd-separation.log)\n', { 'tdd-separation': 70 });
});

test('#1124 pending stages account for source scans only when node is skipped', () => {
  const pending = records => snapshot(early + records, head).pending;
  assert.deepEqual(pending(''), ['xcodegen', 'xcodebuild', 'apptests-retained', 'apptests-hosted',
    'apptests', 'node', 'tdd-separation', 'ledger', 'diffcheck', 'design']);
  assert.equal(pending('node=0\n').includes('source-scans'), false);
  assert.equal(pending('node=skipped (implementer run)\n').includes('source-scans'), true);
  assert.equal(pending('node=skipped (implementer run)\nsource-scans=70 files=unavailable\n').includes('source-scans'), false);
  assert.deepEqual(pending('design=0\nDONE\n'), pending('').filter(stage => stage !== 'design'));
});

test('#1124 one watch revokes prior passes on rewrite and reports a later failure through DONE', async t => {
  const { spawn } = await import('node:child_process');
  const { once } = await import('node:events');
  const { renameSync } = await import('node:fs');
  const { createInterface } = await import('node:readline');
  const { file } = fixture(t);
  writeFileSync(file, early);
  const child = spawn(process.execPath, [path('./gate-progress.mjs'), file, '--head', head, '--watch', '15000']);
  const closed = once(child, 'close');
  t.after(() => { if (child.exitCode === null) child.kill(); });
  const output = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  async function check(state, stage, failures) {
    const { value, done } = await output.next();
    assert.equal(done, false, 'watch ended early');
    const view = JSON.parse(value);
    assert.deepEqual([view.state, view.swift, view.lcov, view.failures], [state, stage, stage, failures]);
    assert.equal(view.diagnosticOnly, true);
    assert.ok(Array.isArray(view.pending), 'unobserved stages should be listed');
    assert.ok(view.pending.includes('design'));
  }
  await check('running', 'pass', {});
  appendFileSync(file, 'xcodegen=0\nfuture-lane=7');
  await check('running', 'pass', {});
  appendFileSync(file, '\n');
  await check('running', 'pass', { 'future-lane': 7 });
  const mandatory = summaryLine({ verdict: 'error', mode: 'mandatory', reason: 'failed' });
  appendFileSync(file, mandatory + '\n');
  await check('running', 'pass', { 'future-lane': 7, 'tdd-separation': 1 });
  assert.equal(readFileSync(file, 'utf8'), early + 'xcodegen=0\nfuture-lane=7\n' + mandatory + '\n');
  writeFileSync(file + '.new', header + 'swift=0');
  renameSync(file + '.new', file);
  await check('running', 'pending', {});
  appendFileSync(file, '\nlcov=0\nnode=1\n');
  await check('running', 'pass', { node: 1 });
  appendFileSync(file, 'DONE\n');
  await check('done', 'pass', { node: 1 });
  assert.deepEqual(await closed, [0, null]);
  assert.equal(readFileSync(file, 'utf8'), early + 'node=1\nDONE\n');
});

// #1164, #1151 audit M1 (#1145): owner-gates writes the Node version facts (#1151) and the Node-lane concurrency (#1164)
// as key=value lines; they are writer context, never lane results, so a green run reports no failure.
test('#1164 node-version, node-declared, node-version-warning and node-concurrency are context, not lanes', () => {
  const lanes = 'swift=0\nlcov=0\nxcodegen=0\nxcodebuild=0\napptests-retained=0 2/0\napptests-hosted=0\napptests=0\n';
  const tail = 'node=0\ntdd-separation=pass mode=report-only\nledger=0\ndiffcheck=0\ndesign=0\nDONE\n';
  for (const facts of [
    'node-version=v24.15.0\nnode-declared=22\nnode-version-warning=node v24.15.0 is major 24 but .nvmrc declares 22 (CI uses .nvmrc\'s major); warning only (#1151)\nnode-concurrency=4\n',
    'node-version=missing\nnode-declared=22\nnode-version-warning=no readable node --version on PATH; .nvmrc declares 22; warning only (#1151)\nnode-concurrency=8\n',
    'node-version=v22.11.0\nnode-declared=22\nnode-concurrency=1\n',
  ]) {
    const view = snapshot(header + lanes + facts + tail, head);
    assert.equal(view.state, 'done', facts);
    assert.deepEqual(view.failures, {}, facts);
    assert.deepEqual(view.pending, [], facts);
  }
});

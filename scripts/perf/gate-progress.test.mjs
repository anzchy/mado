import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFileSync, closeSync, mkdtempSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { snapshot } from './gate-progress.mjs';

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

test('one watch revokes prior passes on rewrite and reports a later failure through DONE', async t => {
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
  }
  await check('running', 'pass', {});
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

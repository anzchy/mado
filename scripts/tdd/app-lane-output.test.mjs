// #1140 fix1: the App lane's own lines (filter, count) must never land inside the test stream it relays. Hosted run
// 50346652523 attempt 1 split `◇ Test captureHelperWindowsDefaultOthersUnchanged() started.` in App group 2's log:
// the lane wrote the child's stderr on process.stderr and its own lines on process.stdout; both are asynchronous
// pipes on macOS, so with `2>&1 | tee` the later, small stdout writes overtook the queued tail of the stderr write.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { startedLabels } from '../ci/app-union.mjs';
import { fixtureEnv } from './fixture-env.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const fragment = readFileSync(path.join(here, '../ci/fixtures/app-union/interleaved-50346652523-1-group-2.log'), 'utf8');
const filterLine = fragment.split('\n').find(line => line.startsWith('app-lane filter='));
// What the lane wrote there: runAppLaneBody's `\n<filter>\n` (its count line stripped by the complete lane), then the
// complete lane's own filter and count lines.
const injected = `\n${filterLine}\n${filterLine}\nTests run: 650, Failures: 0, Errors: 0, Skipped: 0\n`;
const SPLIT = 'captureHelperWindowsDefaultOthersUnchanged()';
const lineIntact = line => !/◇|✔ Test|✘ Test/.test(line) || /^(?:◇ Test .+ started\.|✔ Test .+ passed after [\d.]+ seconds\.|◇ Test run started\.|✔ Test run with \d+ tests? in \d+ suites? passed after [\d.]+ seconds\.)$/.test(line);

function temp(t) {
  const dir = mkdtempSync(path.join(tmpdir(), 'app-lane-output-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

/** Run `script` with stdout and stderr on one pipe whose reader starts late, as `{ … } 2>&1 | tee` does on a busy runner. */
function sharedSlowPipe(dir, script, env = {}) {
  const out = path.join(dir, 'out.log');
  // When the node lane itself runs under the heavy lock, its HELD handoff must not reach this fixture (#705).
  const base = fixtureEnv({ MADO_APP_FILTER: undefined, MADO_APP_RESULT_PATH: undefined });
  const r = spawnSync('bash', ['-c', '"$NODE" "$SCRIPT" 2>&1 | { sleep 0.5; cat; } > "$OUT"; exit ${PIPESTATUS[0]}'],
    { env: { ...base, NODE: process.execPath, SCRIPT: script, OUT: out, ...env }, encoding: 'utf8', timeout: 60000 });
  assert.ifError(r.error);
  return { status: r.status, stderr: r.stderr, out: readFileSync(out, 'utf8') };
}

test('the real group 2 fragment is the test stream with exactly the lane\'s three writes inside one started line', () => {
  assert.equal(fragment.split(injected).length, 2, 'the lane writes appear once, verbatim');
  const restored = fragment.replace(injected, '');
  assert.match(restored, /^◇ Test captureHelperWindowsDefaultOthersUnchanged\(\) started\.$/m);
  assert.ok(restored.split('\n').every(lineIntact));
  assert.ok(startedLabels(restored).includes(SPLIT));
  // As recorded, the verifier cannot see that start: it must stay that way (no guessing across split lines).
  assert.ok(!startedLabels(fragment).includes(SPLIT));
});

test('the lane writers keep program order across stdout and stderr on a shared pipe, also when it is non-blocking', t => {
  const dir = temp(t);
  const script = path.join(dir, 'writers.mjs');
  const big = Array.from({ length: 3000 }, (_, i) => `◇ Test stream${i}${'x'.repeat(40)}() started.\n`).join('');
  writeFileSync(script, `import { laneStdout, laneStderr } from ${JSON.stringify(new URL('./lane-output.mjs', import.meta.url).href)};
if (process.env.TOUCH === '1') process.stdout.write('');
laneStdout('head\\n'); laneStderr(${JSON.stringify(big)}); laneStdout('app-lane filter=x\\nTests run: 3000, Failures: 0, Errors: 0, Skipped: 0\\n');
`);
  for (const touch of ['0', '1']) {
    const r = sharedSlowPipe(dir, script, { TOUCH: touch });
    assert.equal(r.status, 0, r.stderr);
    // Compact verdicts: the outputs are hundreds of kilobytes.
    const expected = `head\n${big}app-lane filter=x\nTests run: 3000, Failures: 0, Errors: 0, Skipped: 0\n`;
    assert.equal(r.out.length, expected.length, `touch=${touch}: length`);
    assert.equal(r.out.indexOf('app-lane filter=x'), expected.indexOf('app-lane filter=x'), `touch=${touch}: lane line position`);
    assert.equal(r.out === expected, true, `touch=${touch}: program order`);
  }
});

test('App lane run on a shared pipe: the real fragment\'s tests stay whole and the lane lines come after the stream', t => {
  const dir = temp(t);
  const restored = fragment.replace(injected, '').trimEnd().split('\n');
  const realTests = restored.filter(line => /^[◇✔] Test /.test(line));
  const real = realTests.filter(line => line.startsWith('◇')).map(line => /^◇ Test (.+) started\.$/.exec(line)[1]);
  // Enough further tests (long names) that the relayed stream is larger than the pipe, as on the runner.
  const padding = Array.from({ length: 400 }, (_, i) => [`◇ Test streamFiller${i}${'x'.repeat(300)}() started.`,
    `✔ Test streamFiller${i}${'x'.repeat(300)}() passed after 0.001 seconds.`]).flat();
  // The fragment opens with the last line of an earlier test, so the summary counts finished tests.
  const total = realTests.filter(line => line.startsWith('✔')).length + 400;
  const stream = ['◇ Test run started.', ...realTests, ...padding, `✔ Test run with ${total} tests in 0 suites passed after 0.001 seconds.`, ''].join('\n');
  const baseline = readFileSync(path.join(here, 'fixtures/i411-baseline.txt'), 'utf8');
  writeFileSync(path.join(dir, 'stream.txt'), stream);
  writeFileSync(path.join(dir, 'xctest-part.txt'), baseline.slice(0, baseline.indexOf('◇ Test run started.')));
  // A fake xcrun on PATH, as in app-lane.test.mjs: XCTest output on stdout, the Swift Testing stream on stderr.
  writeFileSync(path.join(dir, 'xcrun'), `#!${process.execPath}\nconst fs=require('node:fs');const d=${JSON.stringify(dir)};\n` +
    `fs.writeSync(1,fs.readFileSync(d+'/xctest-part.txt'));fs.writeSync(2,fs.readFileSync(d+'/stream.txt'));\n`, { mode: 0o755 });
  const launcher = path.join(dir, 'lane.mjs');
  writeFileSync(launcher, `import { runAppLane } from ${JSON.stringify(new URL('./app-lane.mjs', import.meta.url).href)};\n` +
    `process.exitCode = runAppLane({ evidencePath: ${JSON.stringify(path.join(dir, 'attempt1.log'))} });\n`);
  // The lane launches xctest through heavy-lock.sh: give it a private lock (as app-lane.test.mjs does), never the
  // machine lock the node lane already holds.
  const r = sharedSlowPipe(dir, launcher, { PATH: `${dir}:${process.env.PATH}`, MADO_APP_LANE_NO_RETRY: '1',
    MADO_HEAVY_LOCK: path.join(dir, 'heavy.lock'), MADO_MDPRO_LOCK: 'off' });
  assert.equal(r.status, 0, r.out.slice(-300));
  assert.equal(r.out.includes(stream), true, 'the relayed test stream is contiguous');
  const lines = r.out.trimEnd().split('\n');
  assert.equal(lines.filter(line => !lineIntact(line)).length, 0, 'every test line is whole');
  assert.match(lines.at(-1), new RegExp(`^Tests run: ${total}, Failures: 0, Errors: 0, Skipped: 0$`));
  assert.ok(r.out.lastIndexOf('◇ Test') < r.out.indexOf('Tests run:'), 'the count line follows the whole stream');
  const labels = startedLabels(r.out);
  for (const label of real) assert.ok(labels.includes(label), label);
  assert.ok(labels.includes(SPLIT));
});

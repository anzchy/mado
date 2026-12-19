// #668: the macOS device-tools step is bounded, so a hung device tool fails the job instead of eating its budget.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');

const jobBlock = id => workflow.match(new RegExp(`^  ${id}:\\n([\\s\\S]*?)(?=^  [a-z][a-z0-9-]*:\\n)`, 'm'))?.[1];

// #1148 (#1145 1a): the step moved from the native-gated package-tests to ledger-check, the ungated macOS job, so it runs
// on every pull request. The #668 properties are unchanged.
test('#668 Test macOS device tools has a step-level two-minute timeout and is never allowed to fail quietly', () => {
  const job = jobBlock('ledger-check');
  assert.ok(job, 'ledger-check job exists');
  assert.match(job, /^    runs-on: macos-26$/m);
  assert.doesNotMatch(job, /^    if:/m, 'the job runs for every pull request class');
  const step = job.split(/^      - name: /m).find(entry => entry.startsWith('Test macOS device tools\n'));
  assert.ok(step, 'the device-tools step exists');
  assert.match(step, /^        timeout-minutes: 2$/m);
  assert.match(step, /^        run: node --test scripts\/device\/tests\/macos\.test\.cjs$/m);
  assert.doesNotMatch(step, /continue-on-error|^        if:/m, 'a timeout or failure fails the job');
});

test('1148 the device-tools step left package-tests, so it runs once per native PR', () => {
  const job = jobBlock('package-tests');
  assert.ok(job, 'package-tests job exists');
  assert.doesNotMatch(job, /Test macOS device tools|scripts\/device\/tests\/macos\.test\.cjs/);
});

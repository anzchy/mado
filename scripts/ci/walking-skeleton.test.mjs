import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { verdict } from './walking-skeleton.mjs';

const nativeRun = { CHANGES: 'success', NATIVE: 'true', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'success',
  APP_JOB: 'success', UNSIGNED_BUILD: 'success', APP_TEST_STEP: 'success', APP_RETRIED: 'false', APP_FORMAL: 'true', APP_DIAGNOSTIC: 'false', EVENT_NAME: 'push' };
const skippedRun = { CHANGES: 'success', NATIVE: 'false', LEDGER: 'success', AGENTS: 'success', PACKAGE: 'skipped',
  APP_JOB: 'skipped', UNSIGNED_BUILD: '', APP_TEST_STEP: '' };
const ok = env => verdict(env).ok;
const unsuccessful = ['failure', 'cancelled', 'skipped', '', undefined, 'neutral'];

test('native run requires successful App tests and distinguishes direct from retry success', () => {
  for (const event of ['pull_request', 'push']) {
    const direct = verdict({ ...nativeRun, EVENT_NAME: event });
    assert.equal(direct.ok, true);
    assert.equal(direct.formalAppEvidence, true);
    assert.match(direct.reason, /passed directly/);
    const retried = verdict({ ...nativeRun, EVENT_NAME: event, APP_RETRIED: 'true' });
    assert.equal(retried.ok, true);
    assert.equal(retried.formalAppEvidence, true);
    assert.match(retried.reason, /passed after the one automatic retry/);
  }
});

test('App assertion failure after a successful unsigned build fails the required check', () => {
  for (const retried of ['false', 'true']) {
    const result = verdict({ ...nativeRun, APP_JOB: 'failure', APP_RETRIED: retried });
    assert.equal(result.ok, false);
    assert.equal(result.formalAppEvidence, false);
  }
});

test('every required native result must succeed on PR and main, including App job and run step', () => {
  for (const event of ['pull_request', 'push']) {
    for (const key of ['CHANGES', 'LEDGER', 'PACKAGE', 'APP_JOB', 'UNSIGNED_BUILD', 'APP_TEST_STEP']) {
      for (const value of unsuccessful) {
        const result = verdict({ ...nativeRun, EVENT_NAME: event, [key]: value });
        assert.equal(result.ok, false, `${event}: ${key}=${value}`);
        assert.equal(result.formalAppEvidence, false, `${event}: ${key}=${value}`);
      }
    }
  }
});

test('missing or invalid retry reporting cannot claim a direct App pass', () => {
  for (const value of ['', undefined, 'unknown', 'TRUE']) {
    const result = verdict({ ...nativeRun, APP_RETRIED: value });
    assert.equal(result.ok, false, String(value));
    assert.equal(result.formalAppEvidence, false);
  }
});

test('app_tests=false manual dispatch is explicitly diagnostic with tests not run', () => {
  const diagnostic = { ...nativeRun, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false', APP_TEST_STEP: 'skipped' };
  const result = verdict(diagnostic);
  assert.equal(result.ok, true);
  assert.equal(result.formalAppEvidence, false);
  assert.match(result.reason, /tests not run/);
  for (const event of ['pull_request', 'push', '', undefined]) {
    assert.equal(ok({ ...diagnostic, EVENT_NAME: event }), false, String(event));
  }
  for (const input of ['true', '', undefined]) {
    assert.equal(ok({ ...diagnostic, APP_TESTS: input }), false, String(input));
  }
  for (const key of ['APP_JOB', 'UNSIGNED_BUILD', 'PACKAGE', 'CHANGES', 'LEDGER']) {
    for (const value of unsuccessful) assert.equal(ok({ ...diagnostic, [key]: value }), false, `${key}=${value}`);
  }
  for (const value of ['success', 'failure', 'cancelled', '', undefined]) {
    assert.equal(ok({ ...diagnostic, APP_TEST_STEP: value }), false, `step=${value}`);
  }
  assert.equal(ok({ ...diagnostic, APP_RETRIED: 'true' }), false);
});

test('ledger check or classifier not succeeding fails docs-only as well as native runs', () => {
  for (const base of [nativeRun, skippedRun]) {
    for (const result of unsuccessful) {
      assert.equal(ok({ ...base, LEDGER: result }), false, `ledger=${result}`);
      assert.equal(ok({ ...base, CHANGES: result }), false, `changes=${result}`);
    }
  }
});

test('docs-only run passes only when every native job and App execution skipped', () => {
  const result = verdict(skippedRun);
  assert.equal(result.ok, true);
  assert.equal(result.formalAppEvidence, false);
  assert.equal(ok({ ...skippedRun, APP_TEST_STEP: 'skipped' }), true);
  for (const key of ['PACKAGE', 'APP_JOB']) {
    for (const value of ['success', 'failure', 'cancelled', '', undefined]) {
      assert.equal(ok({ ...skippedRun, [key]: value }), false, `${key}=${value}`);
    }
  }
  for (const key of ['UNSIGNED_BUILD', 'APP_TEST_STEP']) {
    for (const value of ['success', 'failure', 'cancelled']) {
      assert.equal(ok({ ...skippedRun, [key]: value }), false, `${key}=${value}`);
    }
  }
  assert.equal(ok({ ...skippedRun, APP_RETRIED: 'true' }), false);
});

test('a missing or unexpected classifier output fails', () => {
  for (const native of ['', undefined, 'TRUE', 'yes']) {
    assert.equal(ok({ ...nativeRun, NATIVE: native }), false, String(native));
    assert.equal(ok({ ...skippedRun, NATIVE: native }), false, String(native));
  }
});

test('CLI exit status and summary follow App execution evidence', () => {
  const script = fileURLToPath(new URL('./walking-skeleton.mjs', import.meta.url));
  const run = env => spawnSync(process.execPath, [script], { env: { PATH: process.env.PATH, ...env }, encoding: 'utf8' });
  const pass = run(nativeRun);
  assert.equal(pass.status, 0);
  assert.match(pass.stdout, /walking-skeleton: PASS.*passed directly/);
  assert.match(pass.stdout, /formal App evidence: true/);
  const fail = run({ ...nativeRun, APP_JOB: 'failure', APP_TEST_STEP: 'failure' });
  assert.equal(fail.status, 1);
  assert.match(fail.stdout, /walking-skeleton: FAIL/);
  assert.match(fail.stdout, /formal App evidence: false/);
  const diagnostic = run({ ...nativeRun, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false', APP_TEST_STEP: 'skipped' });
  assert.equal(diagnostic.status, 0);
  assert.match(diagnostic.stdout, /tests not run/);
  assert.match(diagnostic.stdout, /formal App evidence: false/);
});

// M1/M2: structured provenance, not job success or free-text retry guesses.
test('structured evidence is required and diagnostic dispatches cannot claim formal App success', () => {
  for (const value of ['', undefined, 'false']) assert.equal(verdict({...nativeRun,APP_FORMAL:value}).ok,false);
  for (const patch of [{APP_FILTER:'passing'},{APP_REPEAT:'2'},{APP_FORMAL:'false',APP_DIAGNOSTIC:'true',APP_RETRIED:'unknown'}]) {
    const r=verdict({...nativeRun,EVENT_NAME:'workflow_dispatch',...patch});
    assert.equal(r.ok,true);assert.equal(r.formalAppEvidence,false);assert.match(r.reason,/diagnostic/);
  }
  assert.equal(verdict({...nativeRun,APP_FORMAL:'false',APP_DIAGNOSTIC:'true'}).ok,false);
});

// #1149 (#1145 1b): the Agent skill tests job (the .agents tests) blocks merge through Walking skeleton on every event.
test('1149 WI-3 Agent skill tests must succeed on native, docs-only and diagnostic runs', () => {
  const diagnostic = { ...nativeRun, EVENT_NAME: 'workflow_dispatch', APP_TESTS: 'false', APP_TEST_STEP: 'skipped' };
  for (const base of [nativeRun, skippedRun, diagnostic]) {
    assert.equal(ok({ ...base, AGENTS: 'success' }), true);
    for (const value of unsuccessful) {
      const result = verdict({ ...base, AGENTS: value });
      assert.equal(result.ok, false, `agents=${value}`);
      assert.equal(result.formalAppEvidence, false, `agents=${value}`);
      assert.match(result.reason, /Agent skill tests/, `agents=${value}`);
    }
  }
  assert.match(verdict({ ...nativeRun, AGENTS: 'success' }).facts, /\bagents=success\b/);
});

// The verdict script binds from the trusted base only after merge; the head workflow's own minimum and the strict
// fallback require the job until then, as the App minimum does.
test('1149 WI-3 ci.yml wires Agent skill tests into Walking skeleton: needs, env, head minimum and strict fallback', () => {
  const ci = fs.readFileSync(fileURLToPath(new URL('../../.github/workflows/ci.yml', import.meta.url)), 'utf8');
  const job = /\n  walking-skeleton:\n([\s\S]*?)(?=\n  [A-Za-z0-9_-]+:\n|$)/.exec(ci)?.[1] ?? '';
  const needs = /^    needs: \[(.*)\]$/m.exec(job)?.[1].split(',').map(s => s.trim()) ?? [];
  assert.ok(needs.includes('agents-tests'), `needs: ${needs}`);
  assert.match(job, /^ {10}AGENTS: \$\{\{ needs\.agents-tests\.result \}\}$/m);
  const script = job.slice(job.indexOf('run: |'));
  const minimum = script.indexOf('if [ "$AGENTS" != success ]; then');
  const trusted = script.indexOf('if [ -f trusted/scripts/ci/walking-skeleton.mjs ]; then');
  assert.ok(minimum >= 0 && trusted > minimum, 'head minimum for AGENTS before the trusted verdict');
  assert.match(script.slice(minimum, trusted), /exit 1/);
  const loop = /for result in ([^;]*); do/.exec(script.slice(trusted))?.[1] ?? '';
  assert.ok(loop.split(/\s+/).includes('"$AGENTS"'), `strict fallback loop: ${loop}`);
});

test('#1157: MacUI runs inside package-tests, so PACKAGE alone gates and MACUI is not read', () => {
  assert.equal(verdict({ ...nativeRun, MACUI: 'failure' }).ok, true);
  assert.equal(verdict({ ...nativeRun, PACKAGE: 'failure', MACUI: 'success' }).reason, 'package tests did not succeed');
  assert.doesNotMatch(verdict(nativeRun).facts, /macui/i);
});

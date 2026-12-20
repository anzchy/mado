import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// Exercise the real CLI tests in both runner contexts; their synthetic events must stay independent.
for (const eventName of ['push', 'pull_request']) {
  test(`reuse CLI suite passes on a ${eventName} runner`, () => {
    const env = Object.fromEntries(Object.entries(process.env)
      .filter(([key]) => !key.startsWith('GITHUB_')));
    delete env.NODE_TEST_CONTEXT;
    Object.assign(env, { GITHUB_EVENT_NAME: eventName, GITHUB_REF: 'refs/heads/main',
      GITHUB_SHA: 'c'.repeat(40), GITHUB_HEAD_REF: '', GITHUB_EVENT_PATH: '/synthetic-runner-event' });
    const result = spawnSync(process.execPath, ['--test', '--test-reporter=tap',
      fileURLToPath(new URL('./agent-tooling-reuse.test.mjs', import.meta.url))],
    { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    assert.match(result.stdout, /^# fail 0$/m);
    assert.match(result.stdout, /^# skipped 0$/m);
  });
}

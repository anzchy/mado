import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fresh } from './fixtures/fresh-codex/harness.mjs';

// Interpose only agent-list status. All pane reads and writes still use the existing fake herdr.
function startup(f, sequence) {
  const link = path.join(f.dir, 'bin', 'herdr');
  const delegate = fs.realpathSync(link);
  fs.unlinkSync(link);
  fs.writeFileSync(link, `#!/usr/bin/env node
const fs = require('node:fs');
const { spawnSync } = require('node:child_process');
const file = process.env.MADO_FIXTURE_STATE;
const state = JSON.parse(fs.readFileSync(file, 'utf8'));
if (process.argv.slice(2).join(' ') === 'agent list' && state.events.includes('send-new') && !state.events.includes('agent-prompt')) {
  const sequence = JSON.parse(process.env.MADO_STARTUP_SEQUENCE);
  const index = state.startupLists || 0;
  state.status = sequence[Math.min(index, sequence.length - 1)];
  state.startupLists = index + 1;
  fs.writeFileSync(file, JSON.stringify(state));
}
const result = spawnSync(process.execPath, [${JSON.stringify(delegate)}, ...process.argv.slice(2)], { env: process.env, encoding: 'utf8' });
process.stdout.write(result.stdout || ''); process.stderr.write(result.stderr || ''); process.exit(result.status ?? 1);
`, { mode: 0o755 });
  // The harness's env is private; use a global fixture file inherited by the wrapper instead.
  fs.writeFileSync(path.join(f.dir, 'sequence.json'), JSON.stringify(sequence));
  fs.writeFileSync(link, fs.readFileSync(link, 'utf8').replace('JSON.parse(process.env.MADO_STARTUP_SEQUENCE)',
    `JSON.parse(fs.readFileSync(${JSON.stringify(path.join(f.dir, 'sequence.json'))}, 'utf8'))`));
}

test('#1193 startup working then done reaches the fresh idle composer and sends once', t => {
  const f = fresh(t, {}, {}, { MADO_FRESH_STARTUP_WAIT_SECS: '0.4' });
  startup(f, ['working', 'done', 'idle']);
  const result = f.start();
  assert.equal(result.status, 0, result.stderr + result.stdout);
  assert.equal(f.count('send-new'), 1);
  assert.equal(f.state().prompts, 1);
  assert.ok(f.state().startupLists >= 2);
});

test('#1193 startup working beyond the wait refuses without prompting', t => {
  const f = fresh(t, {}, {}, { MADO_FRESH_STARTUP_WAIT_SECS: '0.12' });
  startup(f, ['working']);
  const result = f.start();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /working.*wait|wait.*working/i);
  assert.equal(f.state().prompts, 0);
});

test('#1193 genuinely busy session is refused before /new', t => {
  const f = fresh(t, {}, { status: 'working', phase: 'old' }, { MADO_FRESH_STARTUP_WAIT_SECS: '0.12' });
  const result = f.start();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /agent is working, not idle/);
  assert.equal(f.count('send-new'), 0);
});

test('#1193 rerun on an idle fresh session prompts without a second /new', t => {
  const f = fresh(t, { emptyPane: 'real-wrapped-idle' }, { phase: 'empty' });
  const result = f.start();
  assert.equal(result.status, 0, result.stderr + result.stdout);
  assert.equal(f.count('send-new'), 0);
  assert.equal(f.state().prompts, 1);
  assert.match(result.stdout, /reused-fresh=1/);
});

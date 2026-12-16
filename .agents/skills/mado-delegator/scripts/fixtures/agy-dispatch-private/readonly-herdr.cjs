#!/usr/bin/env bun
// A faster CLI runtime for this test's unchanged offline Herdr simulator.
// Each invocation still starts an independent process and reads its own state file.
const fs = require('node:fs');
const path = require('node:path');

if (process.env.MADO_FIXTURE_AGY_TRACE) {
  fs.appendFileSync(process.env.MADO_FIXTURE_AGY_TRACE, JSON.stringify({
    pid: process.pid,
    argv: process.argv.slice(2),
    runtime: process.execPath,
  }) + '\n');
}

require(path.join(__dirname, '..', 'dispatch-agy-audit', 'fake-herdr-pane.cjs'));

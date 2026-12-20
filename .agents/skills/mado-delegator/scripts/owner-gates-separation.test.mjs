// #1170: owner-gates.sh tdd-separation lane (#898, #1045) and its acceptance lists. Part of the owner-gates family,
// split from owner-gates.test.mjs; the shared fixture is in owner-gates.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  fixture, passed
} from './owner-gates.helpers.mjs';

// #898: the tdd-separation lane line. Report-only today: the lane exits 0 whatever its verdict, so the run does not fail;
// a lane exit 1 (mandatory mode) fails the run. The line and its JSON go to the summary and the out directory.
test('898 WI-3 owner-gates writes the tdd-separation line and its JSON path, and a report-only refusal does not fail the run', t => {
  const line = 'tdd-separation=refused mode=report-only receipts=1 held=0 refused=1 unknown=0 waived=0 exceptions=0';
  for (const args of [[], ['--role', 'implementer']]) {
    const marker = path.join(os.tmpdir(), `sep-marker-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: line, SEP_CODE: '0', SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.ok(f.summary.split('\n').includes(line), f.summary);
    assert.ok(f.summary.indexOf(line) < f.summary.indexOf('\nDONE'), 'the line comes before DONE');
    const argv = fs.readFileSync(marker, 'utf8').split('\n');
    assert.deepEqual(argv.slice(0, 7), ['gate', '--worktree', f.dir, '--base', 'fixture-base', '--head', 'fixture-sha']);
    assert.equal(argv[7], '--out');
    assert.equal(path.dirname(argv[8]), f.out);
    assert.match(path.basename(argv[8]), /^\.run-tdd-separation\.[A-Za-z0-9]+$/);
    assert.equal(fs.existsSync(argv[8]), false, 'private output is removed after publication');
    assert.equal(fs.readFileSync(path.join(f.out, 'run-tdd-separation.json'), 'utf8'), 'fixture separation\n');
  }
});

test('1045 leading rebase option forwards one exact argv value; default, empty and late options do not enable carry', t => {
  const line = 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0';
  for (const [args, expected, role] of [
    [[], [], 'delegator'],
    [['--rebased-from', 'old-base..old-head'], ['--rebased-from', 'old-base..old-head'], 'delegator'],
    [['--role', 'implementer', '--rebased-from', 'old-base..old-head'], ['--rebased-from', 'old-base..old-head'], 'implementer'],
  ]) {
    const marker = path.join(os.tmpdir(), `sep-rebase-${process.pid}-${args.length}-${role}-${expected.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: line, SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), expected, args.join(' '));
    assert.match(f.summary, new RegExp(`^role=${role}$`, 'm'));
    assert.ok(f.summary.split('\n').includes(line), f.summary);
    assert.doesNotMatch(f.summary, /carried-from=/);
  }
  const emptyMarker = path.join(os.tmpdir(), `sep-empty-${process.pid}`);
  t.after(() => fs.rmSync(emptyMarker, { force: true }));
  const empty = fixture(t, 'pass', 2, true, { rawLeadingArgs: "--rebased-from ''", env: { SEP_LINE: line, SEP_MARKER: emptyMarker } });
  assert.equal(empty.result.status, 0, empty.result.stderr + empty.summary);
  assert.deepEqual(fs.readFileSync(emptyMarker, 'utf8').split('\n').slice(9).filter(Boolean), []);
  assert.ok(empty.summary.split('\n').includes(line));
  // The parser consumes options only before worktree. A late option is positional/extra input, never a carry request.
  const late = fixture(t, 'pass', 2, true, { rawTrailingArgs: '--rebased-from old-base..old-head', env: { SEP_LINE: line, SEP_MARKER: path.join(os.tmpdir(), `sep-late-${process.pid}`) } });
  t.after(() => fs.rmSync(late.env.SEP_MARKER, { force: true }));
  assert.equal(late.result.status, 0, late.result.stderr + late.summary);
  assert.deepEqual(fs.readFileSync(late.env.SEP_MARKER, 'utf8').split('\n').slice(9).filter(Boolean), []);
});

test('1045 malformed nonempty rebase values reach the separation lane unchanged', t => {
  for (const value of ['old-base.old-head', 'missing..head']) {
    const marker = path.join(os.tmpdir(), `sep-invalid-${process.pid}-${value}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args: ['--rebased-from', value], env: {
      SEP_LINE: 'tdd-separation=error (invalid range) mode=report-only', SEP_MARKER: marker,
    } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), ['--rebased-from', value]);
  }
});

// #898 fix1 WI-3b: the delegator accepts waiver claims for its own run with OWNER_GATES_ACCEPT_WAIVERS (space-separated
// <id>@<sha256>); an implementer-role run never passes them on.
test('898 fix1 WI-3b OWNER_GATES_ACCEPT_WAIVERS reaches the lane only in the delegator role', t => {
  const accept = 'W1-1@aaaaaaaaaaaa W1-2@bbbbbbbbbbbb';
  for (const [args, passed] of [[[], true], [['--role', 'implementer'], false]]) {
    const marker = path.join(os.tmpdir(), `sep-accept-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0', SEP_CODE: '0', SEP_MARKER: marker, OWNER_GATES_ACCEPT_WAIVERS: accept } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    const extra = fs.readFileSync(marker, 'utf8').split('\n').slice(9);
    assert.deepEqual(extra, passed ? ['--accept-waiver', 'W1-1@aaaaaaaaaaaa', '--accept-waiver', 'W1-2@bbbbbbbbbbbb'] : [], args.join(' '));
    if (!passed) assert.match(f.result.stderr, /OWNER_GATES_ACCEPT_WAIVERS ignored/);
  }
});

// #898 fix2 WI-2 (opus N1, gpt F3): the delegator binds reviewed replay files for its own run with
// OWNER_GATES_ACCEPT_REPLAYS (space-separated <receipt>@<sha256>); an implementer-role run never passes them on.
test('898 fix2 WI-2 OWNER_GATES_ACCEPT_REPLAYS reaches the lane only in the delegator role', t => {
  const accept = 'R1@cccccccccccc R2@dddddddddddd';
  for (const [args, passed] of [[[], true], [['--role', 'implementer'], false]]) {
    const marker = path.join(os.tmpdir(), `sep-replay-${process.pid}-${args.length}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { args, env: { SEP_LINE: 'tdd-separation=pass mode=report-only receipts=0 held=0 refused=0 unknown=0 waived=0 exceptions=0', SEP_CODE: '0', SEP_MARKER: marker, OWNER_GATES_ACCEPT_REPLAYS: accept } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    const extra = fs.readFileSync(marker, 'utf8').split('\n').slice(9);
    assert.deepEqual(extra, passed ? ['--accept-replay', 'R1@cccccccccccc', '--accept-replay', 'R2@dddddddddddd'] : [], args.join(' '));
    if (!passed) assert.match(f.result.stderr, /OWNER_GATES_ACCEPT_REPLAYS ignored/);
  }
});

// #898 fix2 WI-2 (opus L-new-1): the default role stays delegator (#892), but the summary says whether --role was passed,
// so an implementer's run without --role cannot pass for the delegator's own run.
test('fixture isolates both inherited acceptance lists while explicit overrides still reach the lane', t => {
  const priorReplay = process.env.OWNER_GATES_ACCEPT_REPLAYS;
  const priorWaiver = process.env.OWNER_GATES_ACCEPT_WAIVERS;
  process.env.OWNER_GATES_ACCEPT_REPLAYS = 'parent-replay@aaaaaaaaaaaa';
  process.env.OWNER_GATES_ACCEPT_WAIVERS = 'parent-waiver@bbbbbbbbbbbb';
  try {
    const marker = path.join(os.tmpdir(), `sep-inherited-${process.pid}`);
    t.after(() => fs.rmSync(marker, { force: true }));
    const f = fixture(t, 'pass', 2, true, { env: { SEP_MARKER: marker } });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.deepEqual(fs.readFileSync(marker, 'utf8').split('\n').slice(9).filter(Boolean), []);
    assert.equal(process.env.OWNER_GATES_ACCEPT_REPLAYS, 'parent-replay@aaaaaaaaaaaa');
    assert.equal(process.env.OWNER_GATES_ACCEPT_WAIVERS, 'parent-waiver@bbbbbbbbbbbb');
  } finally {
    if (priorReplay === undefined) delete process.env.OWNER_GATES_ACCEPT_REPLAYS;
    else process.env.OWNER_GATES_ACCEPT_REPLAYS = priorReplay;
    if (priorWaiver === undefined) delete process.env.OWNER_GATES_ACCEPT_WAIVERS;
    else process.env.OWNER_GATES_ACCEPT_WAIVERS = priorWaiver;
  }
});

test('898 fix2 WI-2 the summary records whether the role was passed or defaulted', t => {
  for (const [args, source] of [[[], 'default (not passed)'], [['--role', 'delegator'], '--role'], [['--role', 'implementer'], '--role']]) {
    const f = fixture(t, 'pass', 2, true, { args });
    assert.equal(f.result.status, 0, f.result.stderr + f.summary);
    assert.match(f.summary, new RegExp(`^role=${args[1] ?? 'delegator'}\n`, 'm'));
    assert.match(f.summary, new RegExp(`^role-source=${source.replace(/[()]/g, '\\$&')}$`, 'm'), args.join(' '));
  }
});

test('898 WI-3 a tdd-separation lane exit 1 (mandatory refusal) fails the run; a silent lane is an error line', t => {
  const f = fixture(t, 'pass', 2, true, { env: { SEP_LINE: 'tdd-separation=refused mode=mandatory receipts=1 held=0 refused=1 unknown=0 waived=0 exceptions=0', SEP_CODE: '1' } });
  assert.equal(f.result.status, 1, f.summary);
  assert.match(f.summary, /^tdd-separation=refused mode=mandatory /m);
  assert.match(f.summary, /^DONE$/m);
  const silent = fixture(t, 'pass', 2, true, {});
  assert.equal(silent.result.status, 0, silent.summary);
  assert.match(silent.summary, /^tdd-separation=error \(no result line; exit 0; see run-tdd-separation\.log\)$/m);
});

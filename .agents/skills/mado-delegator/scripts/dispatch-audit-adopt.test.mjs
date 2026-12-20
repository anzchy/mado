// #1170: dispatch-audit.sh adopt (#1020 A, R and fix1). Part of the dispatch-audit family, split from
// dispatch-audit.test.mjs; the shared fixtures are in dispatch-audit.helpers.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  listFake, scenario, adoptBase, adoptArgs, adopt, editFake, setStatus, recordPath, reportOf, ISO, secs,
  ADOPT_USAGE, assertAdoptRefused, rng1020, esc1020, REFUSALS_1020, seedPlaceholders, CONTROLS_1020, flat1020,
  lines1020
} from './dispatch-audit.helpers.mjs';

test('i1020 A1 adopt gpt, then opus: a manual entry each, the other kept, done only when both', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const a = adopt(s, { only: 'gpt', reason: 'w1:p5 working, prompt lost' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(a.status, 1, a.stderr + a.stdout);
  assert.deepEqual(a.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`,
    `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: w1:p5 working, prompt lost)`]);
  assert.match(a.stderr, /^NOT DONE i930-r1: opus-auditor not acknowledged \(not dispatched for this head\)$/m);
  let rec = s.record();
  assert.equal(rec.done, false);
  assert.equal(rec.task, 'i930-r1');
  assert.equal(rec.head, s.head);
  assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' });
  const gpt = rec.auditors['gpt-auditor'];
  const args = adoptBase(s);
  assert.deepEqual({ ...gpt, dispatched_at: 'T', acked_at: 'T' }, { pane: 'w1:p5', request: args[args.indexOf('--gpt-request') + 1],
    report: reportOf(s, 'gpt-auditor'), head: s.head, dispatched_at: 'T', acked: true, acked_at: 'T', manual: true,
    manual_reason: 'w1:p5 working, prompt lost' });
  assert.match(gpt.dispatched_at, ISO);
  assert.equal(gpt.acked_at, gpt.dispatched_at);
  assert.ok(t0 <= secs(gpt.dispatched_at) && secs(gpt.dispatched_at) <= t1, `${gpt.dispatched_at} not in [${t0}, ${t1}]`);

  setStatus(s, { opus: 'working' });
  const b = adopt(s, { only: 'opus', reason: 'r2' });
  assert.equal(b.status, 0, b.stderr + b.stdout);
  assert.deepEqual(b.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: opus-auditor ${reportOf(s, 'opus-auditor')}`,
    `adopted i930-r1 @ ${s.head}: opus-auditor acknowledged by hand (manual: r2)`,
    `dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.doesNotMatch(b.stderr, /NOT DONE/);
  rec = s.record();
  assert.deepEqual(rec.auditors['gpt-auditor'], gpt, 'adopting opus-auditor changed the gpt-auditor entry');
  assert.equal(rec.auditors['opus-auditor'].manual, true);
  assert.equal(rec.auditors['opus-auditor'].manual_reason, 'r2');
  assert.equal(rec.auditors['opus-auditor'].pane, 'w1:p6');
  assert.equal(rec.done, true);
});

test('i1020 A2 both working, no --only: done in one run, one clock second for both entries, inside the run', t => {
  const s = scenario(t);
  s.env.TZ = 'Asia/Shanghai'; // a local-time stamp ending in Z would fall outside the bracket
  setStatus(s, { gpt: 'working', opus: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const r = adopt(s, { reason: 'r' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  assert.deepEqual(r.stdout.trim().split('\n'), [
    `record: ${recordPath(s)}`,
    `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`,
    `report: opus-auditor ${reportOf(s, 'opus-auditor')}`,
    `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: r)`,
    `adopted i930-r1 @ ${s.head}: opus-auditor acknowledged by hand (manual: r)`,
    `dispatched i930-r1 @ ${s.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  const rec = s.record();
  assert.equal(rec.done, true);
  const stamps = new Set();
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const e = rec.auditors[name];
    assert.equal(e.manual, true, name);
    assert.match(e.dispatched_at, ISO, name);
    assert.equal(e.acked_at, e.dispatched_at, name);
    assert.ok(t0 <= secs(e.dispatched_at) && secs(e.dispatched_at) <= t1, `${name} ${e.dispatched_at} not in [${t0}, ${t1}]`);
    stamps.add(e.dispatched_at);
  }
  assert.equal(stamps.size, 1, 'one clock read for the run');
});

test('i1020 A3 the adopt order does not change the record: gpt;opus, opus;gpt and one run agree', t => {
  const normal = s => {
    const rec = JSON.parse(JSON.stringify(s.record()).split(s.dir).join('<dir>').split(s.head).join('<head>'));
    for (const e of Object.values(rec.auditors)) {
      assert.equal(e.acked_at, e.dispatched_at);
      e.dispatched_at = 'T';
      e.acked_at = 'T';
    }
    return rec;
  };
  const results = [];
  for (const order of [['gpt', 'opus'], ['opus', 'gpt'], [null]]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working', opus: 'working' });
    let last;
    for (const only of order) last = adopt(s, { only: only ?? undefined, reason: 'same reason' });
    assert.equal(last.status, 0, `${order}: ${last.stderr}${last.stdout}`);
    results.push(normal(s));
  }
  assert.deepEqual(results[1], results[0]);
  assert.deepEqual(results[2], results[0]);
});

test('i1020 A3b adopting opus-auditor after a normal gpt-auditor dispatch keeps the normal entry as it is', t => {
  const s = scenario(t, { opus: { neverStarts: true } });
  assert.equal(s.run('--only', 'gpt').status, 1);
  const normalGpt = s.record().auditors['gpt-auditor'];
  assert.equal(normalGpt.acked, true);
  assert.ok(!('manual' in normalGpt));
  // Adversary gap 2: the failed opus entry carries an old dispatched_at; adopt must not keep it.
  const seeded = s.record();
  seeded.auditors['opus-auditor'].dispatched_at = '2026-01-01T00:00:00Z';
  fs.writeFileSync(recordPath(s), JSON.stringify(seeded));
  setStatus(s, { opus: 'working' });
  const t0 = Math.floor(Date.now() / 1000);
  const r = adopt(s, { only: 'opus' });
  const t1 = Math.ceil(Date.now() / 1000);
  assert.equal(r.status, 0, r.stderr + r.stdout);
  const rec = s.record();
  const op = rec.auditors['opus-auditor'];
  assert.equal(op.acked_at, op.dispatched_at);
  assert.ok(t0 <= secs(op.dispatched_at) && secs(op.dispatched_at) <= t1, `${op.dispatched_at} not in [${t0}, ${t1}]`);
  assert.deepEqual(rec.auditors['gpt-auditor'], normalGpt);
  assert.equal(rec.auditors['opus-auditor'].manual, true);
  assert.ok(!('reason' in rec.auditors['opus-auditor']), 'the old not-acknowledged reason was kept');
  assert.equal(rec.done, true);
});

test('i1020 A4 an adopted entry has the normal acknowledged entry\'s keys plus manual and manual_reason, the reason verbatim', t => {
  const x = scenario(t);
  assert.equal(x.run().status, 0);
  const keys = Object.keys(x.record().auditors['gpt-auditor']);
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const reason = 'pane "w1:p5" — working since 10:02; it\'s $HOME `x`';
  const r = adopt(s, { reason });
  assert.equal(r.status, 0, r.stderr + r.stdout);
  for (const name of ['gpt-auditor', 'opus-auditor']) {
    const e = s.record().auditors[name];
    assert.deepEqual(Object.keys(e).sort(), [...keys, 'manual', 'manual_reason'].sort(), name);
    assert.strictEqual(e.manual, true);
    assert.strictEqual(e.acked, true);
    assert.equal(e.manual_reason, reason);
    assert.match(e.head, /^[0-9a-f]{40}$/);
  }
  assert.ok(r.stdout.includes(`(manual: ${reason})`), r.stdout);
});

test('i1020 A4b a report through a symlinked directory is recorded and printed with its real path', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const link = path.join(s.dir, 'mado');
  fs.symlinkSync(s.herdrDir, link);
  const args = adoptBase(s);
  const at = args.indexOf('--gpt-report') + 1;
  args[at] = args[at].replace(s.herdrDir, link);
  const r = s.runArgs(adoptArgs(s, { args, only: 'gpt' }));
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.match(r.stdout, new RegExp(`^report: gpt-auditor ${esc1020(reportOf(s, 'gpt-auditor'))}$`, 'm'));
  assert.equal(s.record().auditors['gpt-auditor'].report, reportOf(s, 'gpt-auditor'));
  assert.notEqual(args[at], reportOf(s, 'gpt-auditor'));
});

test('i1020 A5 adopt only reads herdr: one agent list per run, no key, no prompt, no rename', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const runs = [adopt(s, { only: 'gpt' }), adopt(s, { only: 'opus' })];
  assert.deepEqual(runs.map(r => r.status), [1, 0], runs.map(r => r.stderr).join('\n'));
  const s2 = scenario(t);
  setStatus(s2, { gpt: 'working', opus: 'working' });
  assert.equal(adopt(s2).status, 0);
  for (const [x, n] of [[s, 2], [s2, 1]]) {
    assert.deepEqual(x.gptS().events, Array(n).fill('agent-list'));
    assert.equal(x.gptS().prompts, 0);
    assert.deepEqual(x.opusS().events, []);
    assert.equal(x.opusS().prompts, 0);
    assert.equal(x.gptS().name, 'gpt-auditor');
    assert.equal(x.opusS().name, 'opus-auditor');
    assert.equal(x.gptS().status, 'working');
    assert.equal(x.opusS().status, 'working');
  }
});

test('i1020 A6 a given pane is looked up by pane (the name may be lost); without it the name must be unique', t => {
  const s = scenario(t);
  editFake(s, 'gpt', st => { st.name = 'gpt-renamed'; st.status = 'working'; });
  assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor/, /no unique|not unique|unambiguous/i], { label: 'A6b' });
  const r = adopt(s, { only: 'gpt', gptPane: 'w1:p5' });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  assert.equal(s.record().auditors['gpt-auditor'].pane, 'w1:p5');
  assert.equal(s.record().auditors['gpt-auditor'].manual, true);

  const o = scenario(t);
  editFake(o, 'opus', st => { st.name = 'opus-x'; st.status = 'working'; });
  assertAdoptRefused(o, () => adopt(o, { only: 'opus' }), [/opus-auditor/, /no unique|not unique|unambiguous/i], { label: 'A6c' });
  const ro = adopt(o, { only: 'opus', opusPane: 'w1:p6' });
  assert.equal(ro.status, 1, ro.stderr + ro.stdout);
  assert.equal(o.record().auditors['opus-auditor'].pane, 'w1:p6');
});

test('i1020 A7 a record for another head or another task is replaced; its acknowledgments never carry over', t => {
  for (const variant of ['head', 'task']) {
    const s = scenario(t);
    fs.mkdirSync(s.records, { recursive: true });
    const old = { pane: 'w1:p6', request: '/x', report: '/y', head: variant === 'head' ? '0'.repeat(40) : s.head,
      dispatched_at: '2026-01-01T00:00:00Z', acked: true, acked_at: '2026-01-01T00:00:00Z' };
    fs.writeFileSync(recordPath(s), JSON.stringify({ task: variant === 'task' ? 'other' : 'i930-r1', worktree: s.wt, branch: 'task/930-demo',
      head: old.head, auditors: { 'gpt-auditor': { ...old, pane: 'w1:p5' }, 'opus-auditor': old }, done: true }));
    setStatus(s, { gpt: 'working' });
    const r = adopt(s, { only: 'gpt' });
    assert.equal(r.status, 1, `${variant}: ${r.stderr}${r.stdout}`);
    const rec = s.record();
    assert.equal(rec.task, 'i930-r1', variant);
    assert.equal(rec.head, s.head, variant);
    assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' }, variant);
    assert.equal(rec.auditors['gpt-auditor'].manual, true, variant);
    assert.equal(rec.done, false, variant);
  }
});

test('i1020 R1 each refusal names its case and changes nothing (record absent, or same bytes and mtime)', t => {
  for (const row of REFUSALS_1020) {
    for (const seeded of row.seeded ? [false, true] : [false]) {
      const s = scenario(t);
      setStatus(s, { gpt: 'working', opus: 'working', ...(row.status ?? {}) });
      if (seeded) seedPlaceholders(s);
      row.prep?.(s);
      assertAdoptRefused(s, () => row.run(s), row.re, { usage: row.usage, label: `${row.name}${seeded ? ' (record present)' : ''}` });
    }
  }
});

test('i1020 R1b no --only and one auditor not working: refused, and the working one gets no entry either', t => {
  for (const seeded of [false, true]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working', opus: 'idle' });
    if (seeded) seedPlaceholders(s);
    assertAdoptRefused(s, () => adopt(s), [/opus-auditor .*idle/], { label: `R1b seeded=${seeded}` });
    if (!seeded) assert.equal(fs.existsSync(recordPath(s)), false);
  }
});

test('i1020 R2 a failing or missing herdr refuses (exit 2), never NOT DONE', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const bin = path.join(s.dir, 'bin-fail');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'herdr'), '#!/bin/bash\necho boom >&2\nexit 1\n', { mode: 0o755 });
  const path0 = s.env.PATH;
  s.env.PATH = `${bin}:${path0}`;
  let r = assertAdoptRefused(s, () => adopt(s), [/herdr agent list failed: boom/], { label: 'R2a' });
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  const empty = path.join(s.dir, 'bin-none');
  fs.mkdirSync(empty);
  for (const tool of ['git', 'python3', 'bash', 'dirname', 'env']) {
    const found = spawnSync('/usr/bin/which', [tool], { encoding: 'utf8', env: { PATH: path0 } }).stdout.trim();
    if (found) fs.symlinkSync(found, path.join(empty, tool));
  }
  s.env.PATH = empty;
  r = assertAdoptRefused(s, () => adopt(s), [/herdr agent list unavailable: (FileNotFoundError|OSError)/], { label: 'R2b' });
  assert.doesNotMatch(r.stderr, /NOT DONE/);
  s.env.PATH = path0;
});

test('i1020 R3 accepted iff every target is working, unacknowledged, with no stale report; refusals write nothing (seed 1020)', t => {
  const rand = rng1020(1020);
  const pick = list => list[Math.floor(rand() * list.length)];
  const STATUSES = ['working', 'idle', 'done', 'blocked', null, 'unknown'];
  for (let trial = 0; trial < 24; trial++) {
    const bias = trial % 2 === 0;
    const draw = {
      gpt: bias ? 'working' : pick(STATUSES), opus: bias ? 'working' : pick(STATUSES), only: pick([null, 'gpt', 'opus']),
      prior: pick(['absent', 'gptManual', 'opusNormal', 'otherHead']),
      gptReport: bias ? pick(['missing', 'missing', 'future']) : pick(['missing', 'stale', 'future']),
      opusReport: bias ? pick(['missing', 'missing', 'future']) : pick(['missing', 'stale', 'future']),
      reason: bias ? 'r' : pick(['r', 'r', '  ']),
    };
    const label = `seed 1020 trial ${trial} ${JSON.stringify(draw)}`;
    const s = scenario(t);
    const priorEntry = (name, h) => ({ pane: name === 'gpt-auditor' ? 'w1:p5' : 'w1:p6', request: '/r', report: reportOf(s, name), head: h,
      dispatched_at: '2026-01-01T00:00:00Z', acked: true, acked_at: '2026-01-01T00:00:00Z' });
    if (draw.prior === 'gptManual') {
      setStatus(s, { gpt: 'working' });
      assert.equal(adopt(s, { only: 'gpt' }).status, 1, label);
    } else if (draw.prior !== 'absent') {
      fs.mkdirSync(s.records, { recursive: true });
      const h = draw.prior === 'otherHead' ? 'f'.repeat(40) : s.head;
      const auditors = draw.prior === 'otherHead'
        ? { 'gpt-auditor': priorEntry('gpt-auditor', h), 'opus-auditor': priorEntry('opus-auditor', h) }
        : { 'gpt-auditor': { head: h, acked: false, reason: 'x' }, 'opus-auditor': priorEntry('opus-auditor', h) };
      fs.writeFileSync(recordPath(s), JSON.stringify({ task: 'i930-r1', worktree: s.wt, branch: 'task/930-demo', head: h, auditors, done: draw.prior === 'otherHead' }));
    }
    const priorRec = fs.existsSync(recordPath(s)) ? s.record() : null;
    setStatus(s, { gpt: draw.gpt, opus: draw.opus });
    const now = Math.floor(Date.now() / 1000);
    for (const [name, kind] of [['gpt-auditor', draw.gptReport], ['opus-auditor', draw.opusReport]]) {
      if (kind === 'missing') continue;
      fs.writeFileSync(reportOf(s, name), 'Report-Task: i930-r1\n');
      const m = kind === 'stale' ? now - 1 : now + 5;
      fs.utimesSync(reportOf(s, name), m, m);
    }
    const targets = draw.only === null ? ['gpt', 'opus'] : [draw.only];
    const ackedBefore = short => draw.prior === 'gptManual' ? short === 'gpt' : draw.prior === 'opusNormal' ? short === 'opus' : false;
    const refuse = draw.reason.trim() === '' || targets.some(x => draw[x] !== 'working' || ackedBefore(x) || draw[`${x}Report`] === 'stale');
    const run = () => adopt(s, { only: draw.only ?? undefined, reason: draw.reason });
    if (refuse) {
      assertAdoptRefused(s, run, [], { label });
      continue;
    }
    const r = run();
    const rec = s.record();
    const full = { gpt: 'gpt-auditor', opus: 'opus-auditor' };
    for (const x of targets) {
      const e = rec.auditors[full[x]];
      assert.equal(e.acked, true, label);
      assert.equal(e.manual, true, label);
      assert.equal(e.acked_at, e.dispatched_at, label);
      assert.ok(secs(e.dispatched_at) >= now, `${label}: ${e.dispatched_at} is older than the run`);
    }
    for (const x of ['gpt', 'opus'].filter(y => !targets.includes(y))) {
      const e = rec.auditors[full[x]];
      if (priorRec && draw.prior !== 'otherHead') assert.deepEqual(e, priorRec.auditors[full[x]], label);
      else assert.equal(e.acked, false, label);
      assert.ok(!(e.acked && e.manual && draw[x] !== 'working' && draw.prior !== 'gptManual'), label);
    }
    const done = rec.auditors['gpt-auditor'].acked === true && rec.auditors['opus-auditor'].acked === true;
    assert.equal(rec.done, done, label);
    assert.equal(r.status, done ? 0 : 1, `${label}\n${r.stderr}${r.stdout}`);
  }
});

test('i1020 R4 adopting an acknowledged auditor again is refused and changes nothing, after adopt or after a normal dispatch', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  assert.equal(adopt(s).status, 0);
  for (const only of [undefined, 'gpt', 'opus']) {
    assertAdoptRefused(s, () => adopt(s, { only }), [new RegExp(`already acknowledged i930-r1 at ${s.head}`)], { label: `again ${only}` });
  }
  const n = scenario(t);
  assert.equal(n.run().status, 0);
  setStatus(n, { gpt: 'working', opus: 'working' });
  assertAdoptRefused(n, () => adopt(n), [/already acknowledged/], { label: 'after normal' });
  assert.ok(!('manual' in n.record().auditors['gpt-auditor']));
});

test('i1020 R5 a report older than the adopt second is refused; missing or newer is accepted and left untouched', t => {
  for (const [kind, offset] of [['missing', null], ['now-1', -1], ['now-60', -60], ['now+5', 5]]) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    if (offset !== null) {
      fs.writeFileSync(file, 'Report-Task: i930-r1\n');
      const m = Math.floor(Date.now() / 1000) + offset;
      fs.utimesSync(file, m, m);
    }
    const before = offset === null ? null : { bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs };
    if (offset !== null && offset < 0) {
      assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor report .* is older than/], { label: kind });
      continue;
    }
    const r = adopt(s, { only: 'gpt' });
    assert.equal(r.status, 1, `${kind}: ${r.stderr}${r.stdout}`);
    assert.equal(s.record().auditors['gpt-auditor'].report, file, kind);
    if (before) assert.deepEqual({ bytes: fs.readFileSync(file, 'utf8'), mtimeMs: fs.statSync(file).mtimeMs }, before, kind);
    else assert.equal(fs.existsSync(file), false, kind);
  }
});

test('i1020 R5b stale guard over seeded offsets: refused iff the report is older than the adopt second (seed 1020)', t => {
  const rand = rng1020(10201);
  for (let i = 0; i < 8; i++) {
    const sign = i % 2 === 0 ? -1 : 1;
    const offset = sign < 0 ? -(1 + Math.floor(rand() * 3600)) : 5 + Math.floor(rand() * 3595);
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    fs.writeFileSync(file, 'x\n');
    const m = Math.floor(Date.now() / 1000) + offset;
    fs.utimesSync(file, m, m);
    if (offset < 0) assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/older than/], { label: `offset ${offset}` });
    else assert.equal(adopt(s, { only: 'gpt' }).status, 1, `offset ${offset}`);
  }
});

test('i1020 R6 no option skips the pane read: unknown, duplicate or valueless options are a usage error before herdr', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  for (const extra of [['--force', 'x'], ['--skip-check', 'x'], ['--acked', 'true'], ['--manual', 'true'], ['--reason', 'again'], ['--gpt-cwd', s.dir], ['--reason']]) {
    assertAdoptRefused(s, () => adopt(s, { only: 'gpt', extra }), [], { usage: true, label: extra.join(' ') });
    assert.deepEqual(s.gptS().events, [], extra.join(' '));
  }
  assert.equal(fs.existsSync(recordPath(s)), false);
});

test('i1020 R7 (coverage) adopt usage: no task, an option as task, an unsafe task, a missing option, a bad --only', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const args = adoptArgs(s, { only: 'gpt' });
  const noReport = args.filter((a, i) => a !== '--gpt-report' && args[i - 1] !== '--gpt-report');
  for (const [label, argv, re] of [['no task', ['adopt'], ADOPT_USAGE], ['option as task', ['adopt', '-x', ...args.slice(2)], ADOPT_USAGE],
    ['missing --gpt-report', noReport, ADOPT_USAGE], ['--only both', adoptArgs(s, { only: 'both' }), ADOPT_USAGE]]) {
    assertAdoptRefused(s, () => s.runArgs(argv), [re], { usage: true, label });
  }
  // An unsafe task ID: the normal path's one-line message, with the adopt usage after it.
  const unsafe = s.runArgs(['adopt', '../i930', ...args.slice(2)]);
  assert.equal(unsafe.status, 2);
  assert.match(unsafe.stderr, /^dispatch-audit: invalid task '\.\.\/i930'; usage: dispatch-audit\.sh adopt /m);
  assert.equal(fs.existsSync(recordPath(s)), false);
  assert.deepEqual(s.gptS().events, []);
});

test('i1020 R8 (coverage) a malformed agent list refuses; a corrupt record is replaced, not trusted', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working', opus: 'working' });
  const path0 = s.env.PATH;
  for (const [label, body] of [['agents not a list', '{"result":{"agents":{}}}'], ['not JSON', 'agent list'], ['no result', '{"id":1}']]) {
    const bin = path.join(s.dir, `bin-${label.replace(/\W+/g, '-')}`);
    fs.mkdirSync(bin);
    const input = path.join(bin, 'agents.txt');
    fs.writeFileSync(input, `${body}\n`);
    fs.symlinkSync(listFake, path.join(bin, 'herdr'));
    s.env.PATH = `${bin}:${path0}`;
    s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
    assertAdoptRefused(s, () => adopt(s), [/herdr agent list did not return an agent list/], { label });
  }
  s.env.PATH = path0;
  delete s.env.MADO_FIXTURE_AGENT_LIST_FILE;
  fs.mkdirSync(s.records, { recursive: true });
  fs.writeFileSync(recordPath(s), '{ "task": "i930-r1", "auditors": {"gpt-auditor": {"acked": true');
  const r = adopt(s, { only: 'gpt' });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const rec = s.record();
  assert.equal(rec.head, s.head);
  assert.equal(rec.auditors['gpt-auditor'].manual, true);
  assert.deepEqual(rec.auditors['opus-auditor'], { head: s.head, acked: false, reason: 'not dispatched for this head' });
});

test('i1020 R9 (coverage) an empty or non-string status is no status; a report from the adopt second is fresh', t => {
  for (const status of ['', 1]) {
    const s = scenario(t);
    setStatus(s, { gpt: status });
    assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/gpt-auditor on w1:p5 has no status, not working/], { label: JSON.stringify(status) });
  }
  // Same second as the adopt: not older, so accepted and left as it is. Retried when the second rolls over mid-run.
  let checked = false;
  for (let attempt = 0; attempt < 5 && !checked; attempt++) {
    const s = scenario(t);
    setStatus(s, { gpt: 'working' });
    const file = reportOf(s, 'gpt-auditor');
    fs.writeFileSync(file, 'Report-Task: i930-r1\n');
    const t0 = Math.floor(Date.now() / 1000);
    fs.utimesSync(file, t0, t0);
    const r = adopt(s, { only: 'gpt' });
    const t1 = Math.floor(Date.now() / 1000);
    if (t1 !== t0) continue;
    assert.equal(r.status, 1, r.stderr + r.stdout);
    assert.equal(s.record().auditors['gpt-auditor'].dispatched_at, new Date(t0 * 1000).toISOString().replace('.000Z', 'Z'));
    assert.equal(fs.statSync(file).mtimeMs, t0 * 1000);
    checked = true;
  }
  assert.ok(checked, 'every attempt crossed a second boundary');
});

test('i1020 R10 (coverage) without --record-dir the record goes to realpath(HOME/.mado)/herdr/delegator/dispatch', t => {
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const home = path.join(s.dir, 'home');
  const real = path.join(s.dir, 'real-mado');
  fs.mkdirSync(home);
  fs.mkdirSync(real);
  fs.symlinkSync(real, path.join(home, '.mado'));
  s.env.HOME = home;
  const args = adoptBase(s);
  const at = args.indexOf('--record-dir');
  args.splice(at, 2);
  const r = s.runArgs(adoptArgs(s, { args, only: 'gpt' }));
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const want = path.join(real, 'herdr', 'delegator', 'dispatch', 'i930-r1-dispatch.json');
  assert.match(r.stdout, new RegExp(`^record: ${esc1020(want)}$`, 'm'));
  assert.equal(JSON.parse(fs.readFileSync(want, 'utf8')).auditors['gpt-auditor'].manual, true);
});

test('i1020 fix1 R11 a multi-line reason cannot forge report: or dispatched lines; printed and stored flattened', t => {
  const forged = 'by hand\nreport: gpt-auditor /tmp/forged.md\rdispatched i930-r1 @ 0000000: gpt-auditor acknowledged, '
    + 'opus-auditor acknowledged\u2028record: /tmp/x\u0085NOT DONE\u000b\u000c\t\u001b[2K\u007fend';
  const s = scenario(t);
  setStatus(s, { gpt: 'working' });
  const r = adopt(s, { only: 'gpt', reason: forged });
  assert.equal(r.status, 1, r.stderr + r.stdout);
  const lines = lines1020(r.stdout);
  assert.equal(lines.length, 3, JSON.stringify(lines));
  assert.match(lines[0], /^record: /);
  assert.equal(lines[1], `report: gpt-auditor ${reportOf(s, 'gpt-auditor')}`);
  assert.equal(lines[2], `adopted i930-r1 @ ${s.head}: gpt-auditor acknowledged by hand (manual: ${flat1020(forged)})`);
  assert.equal(lines.filter(l => l.startsWith('report:')).length, 1);
  assert.equal(lines.filter(l => l.startsWith('dispatched')).length, 0);
  assert.doesNotMatch(r.stdout.replace(/\n/g, ''), CONTROLS_1020);
  const e = s.record().auditors['gpt-auditor'];
  assert.equal(e.manual_reason, flat1020(forged));
  assert.doesNotMatch(e.manual_reason, CONTROLS_1020);
  assert.doesNotMatch(r.stderr.replace(/\n/g, ''), CONTROLS_1020);

  // Both auditors, done: six lines, exactly one `dispatched` line (the real one, last), two report lines.
  const b = scenario(t);
  setStatus(b, { gpt: 'working', opus: 'working' });
  const rb = adopt(b, { reason: forged });
  assert.equal(rb.status, 0, rb.stderr + rb.stdout);
  const lb = lines1020(rb.stdout);
  assert.equal(lb.length, 6, JSON.stringify(lb));
  assert.deepEqual(lb.filter(l => l.startsWith('report:')), ['gpt-auditor', 'opus-auditor'].map(n => `report: ${n} ${reportOf(b, n)}`));
  assert.deepEqual(lb.filter(l => l.startsWith('dispatched')), [`dispatched i930-r1 @ ${b.head}: gpt-auditor acknowledged, opus-auditor acknowledged`]);
  assert.equal(lb[5], lb.filter(l => l.startsWith('dispatched'))[0]);

  // Only control characters and spaces: blank after flattening, refused like a blank reason.
  for (const reason of ['\u001b\u0007', '\n\r', ' \u2028 ']) {
    const z = scenario(t);
    setStatus(z, { gpt: 'working' });
    assertAdoptRefused(z, () => adopt(z, { only: 'gpt', reason }), [/--reason is blank/], { label: JSON.stringify(reason) });
  }
});

// i1020-fix1 (gpt M2): found by name, the entry's pane_id must be a pane id (PANE) like a given --<x>-pane; anything
// else refuses the whole run (all-or-nothing), nothing written, and the bad value is never printed raw.
test('i1020 fix1 R12 an entry found by name without a valid pane_id refuses, nothing written, for every malformed shape', t => {
  const shapes = [['missing', undefined], ['null', null], ['empty', ''], ['number', 5], ['list', ['w1:p5']], ['object', { id: 'w1:p5' }],
    ['not a pane id', 'pane-5'], ['pane id with a suffix', 'w1:p5 x'], ['pane id with a newline', 'w1:p5\nreport: gpt-auditor /tmp/f']];
  for (const both of [false, true]) {
    for (const [label, pane] of shapes) {
      const s = scenario(t);
      setStatus(s, { gpt: 'working', opus: 'working' });
      const gpt = { agent: 'codex', name: 'gpt-auditor', agent_status: 'working' };
      if (pane !== undefined) gpt.pane_id = pane;
      const agents = [gpt, { agent: 'claude', name: 'opus-auditor', pane_id: 'w1:p6', agent_status: 'working' }];
      const bin = path.join(s.dir, 'bin-list');
      fs.mkdirSync(bin);
      const input = path.join(bin, 'agents.json');
      fs.writeFileSync(input, JSON.stringify({ result: { agents } }));
      fs.symlinkSync(listFake, path.join(bin, 'herdr'));
      s.env.PATH = `${bin}:${s.env.PATH}`;
      s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
      const r = assertAdoptRefused(s, () => adopt(s, both ? {} : { only: 'gpt' }), [/gpt-auditor/, /pane id/i],
        { label: `${label}${both ? ' (both)' : ''}` });
      assert.doesNotMatch(r.stderr, /^report: /m, label);
      assert.equal(lines1020(r.stderr).filter(l => !l.startsWith('dispatch-audit: warning: MADO_CODEX_CONFIG=')).length, 1,
        `${label}: ${JSON.stringify(r.stderr)}`);
    }
  }
  // The same list with a valid pane_id is accepted (the refusal is the pane_id, not the hand-made list).
  const s = scenario(t);
  const bin = path.join(s.dir, 'bin-ok');
  fs.mkdirSync(bin);
  const input = path.join(bin, 'agents.json');
  fs.writeFileSync(input, `${JSON.stringify({ result: { agents: [
    { agent: 'codex', name: 'gpt-auditor', pane_id: 'w1:p5', agent_status: 'working' }] } })}\n`);
  fs.symlinkSync(listFake, path.join(bin, 'herdr'));
  s.env.PATH = `${bin}:${s.env.PATH}`;
  s.env.MADO_FIXTURE_AGENT_LIST_FILE = input;
  const ok = adopt(s, { only: 'gpt' });
  assert.equal(ok.status, 1, ok.stderr + ok.stdout);
  assert.equal(s.record().auditors['gpt-auditor'].pane, 'w1:p5');
});

// i1020-fix1 (opus L2): the hint to pass --<x>-pane only when it was not given.
test('i1020 fix1 R13 no unique agent: the hint names --<x>-pane only when that flag was not given', t => {
  const s = scenario(t);
  editFake(s, 'gpt', st => { st.name = 'gpt-renamed'; st.status = 'working'; });
  const byName = assertAdoptRefused(s, () => adopt(s, { only: 'gpt' }), [/the name gpt-auditor/, /pass --gpt-pane/], { label: 'by name' });
  assert.match(byName.stderr, /\(0 found\)/);
  const byPane = assertAdoptRefused(s, () => adopt(s, { only: 'gpt', gptPane: 'w1:p9' }), [/pane w1:p9/, /\(0 found\)/], { label: 'by pane' });
  assert.doesNotMatch(byPane.stderr, /--gpt-pane/);
  const o = scenario(t);
  editFake(o, 'opus', st => { st.status = 'working'; });
  const op = assertAdoptRefused(o, () => adopt(o, { only: 'opus', opusPane: 'w1:p7' }), [/pane w1:p7/], { label: 'opus by pane' });
  assert.doesNotMatch(op.stderr, /--opus-pane/);
});

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('./gates-rows.mjs', import.meta.url));
const head = '3de39c6012345678901234567890123456789012';
const complete = `head=${head}\nswift=0\nlcov=0\nlines 10/10\nxcodegen=0\nxcodebuild=0\nnode=0\nledger=0\ndiffcheck=0\ndesign=0\nDONE\n`;

function runRows(t, summary, args = []) {
  const directory = mkdtempSync(join(tmpdir(), 'picsee-gates-rows-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const file = join(directory, 'summary.txt');
  writeFileSync(file, summary);
  return spawnSync(process.execPath, [script, file, ...args], { encoding: 'utf8' });
}

function runCIFixture(name, args = []) {
  const fixture = fileURLToPath(new URL(`./fixtures/ci-${name}.json`, import.meta.url));
  if (!['success', 'in-progress', 'absent', 'duplicate'].includes(name)) {
    return spawnSync(process.execPath, [script, '--ci', fixture, ...args], { encoding: 'utf8' });
  }
  const directory = mkdtempSync(join(tmpdir(), 'picsee-ci-fixture-'));
  try {
    // These older fixtures omitted status on jobs; supply the real gh field.
    const run = JSON.parse(readFileSync(fixture, 'utf8'));
    for (const job of run.jobs) job.status ??= run.status;
    const file = join(directory, 'run.json');
    writeFileSync(file, JSON.stringify(run));
    return spawnSync(process.execPath, [script, '--ci', file, ...args], { encoding: 'utf8' });
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

const ciCases = [
  {
    name: 'success accepts a case-insensitive head prefix',
    fixture: 'success',
    args: ['--head', head.slice(0, 12).toUpperCase()],
    row: `| app-tests | PASS | ${head} | https://github.com/anzchy/picsee/actions/runs/319000001 |`,
  },
  {
    name: 'stale head is NOT VERIFIED',
    fixture: 'stale',
    row: '| app-tests | NOT VERIFIED | bbbbbbbb12345678901234567890123456789012 | CI stale head bbbbbbb https://github.com/anzchy/picsee/actions/runs/319000002 |',
  },
  {
    name: 'incomplete run is NOT VERIFIED',
    fixture: 'in-progress',
    row: `| app-tests | NOT VERIFIED | ${head} | CI run in_progress https://github.com/anzchy/picsee/actions/runs/319000003 |`,
  },
  {
    name: 'skipped job without the classifier and Walking skeleton is NOT RUN without a decision',
    fixture: 'skipped',
    row: '| app-tests | NOT RUN | — | App tests skipped without a classifier decision https://github.com/anzchy/picsee/actions/runs/319000004 |',
  },
  {
    name: 'skipped job on a docs-only run is NOT RUN because no native input changed',
    fixture: 'skipped-docs-only',
    row: '| app-tests | NOT RUN | — | App tests skipped (no native input changed) https://github.com/anzchy/picsee/actions/runs/319000011 |',
  },
  {
    name: 'skipped job after a failed classifier is NOT RUN without a decision',
    fixture: 'skipped-no-decision',
    row: '| app-tests | NOT RUN | — | App tests skipped without a classifier decision https://github.com/anzchy/picsee/actions/runs/319000012 |',
  },
  {
    name: 'skipped job with a failed Walking skeleton is NOT RUN without a decision',
    fixture: 'skipped-skeleton-failed',
    row: '| app-tests | NOT RUN | — | App tests skipped without a classifier decision https://github.com/anzchy/picsee/actions/runs/319000013 |',
  },
  {
    name: 'failed job is FAIL',
    fixture: 'failure',
    row: `| app-tests | FAIL | ${head} | App tests failure https://github.com/anzchy/picsee/actions/runs/319000005 |`,
  },
  {
    name: 'cancelled job is FAIL',
    fixture: 'cancelled',
    row: `| app-tests | FAIL | ${head} | App tests cancelled https://github.com/anzchy/picsee/actions/runs/319000006 |`,
  },
  {
    name: 'absent job is NOT RUN',
    fixture: 'absent',
    row: '| app-tests | NOT RUN | — | App tests job absent from https://github.com/anzchy/picsee/actions/runs/319000007 |',
  },
  {
    name: 'duplicate jobs are NOT VERIFIED',
    fixture: 'duplicate',
    row: `| app-tests | NOT VERIFIED | ${head} | CI run ambiguous: 2 App tests jobs |`,
  },
];

for (const { name, fixture, args = ['--head', head], row } of ciCases) {
  test(`gates-rows CI ${name}`, () => {
    const result = runCIFixture(fixture, args);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `${row}\n`);
  });
}

test('gates-rows rejects malformed CI JSON without emitting PASS', () => {
  const result = runCIFixture('malformed');
  assert.equal(result.status, 2);
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
});

test('gates-rows rejects an unreadable CI run without emitting PASS', t => {
  const directory = mkdtempSync(join(tmpdir(), 'picsee-gates-rows-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const result = spawnSync(process.execPath, [script, '--ci', join(directory, 'missing.json')], { encoding: 'utf8' });
  assert.equal(result.status, 2);
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
});

for (const [name, run] of [
  ['headSha', { jobs: [] }],
  ['jobs', { headSha: head }],
]) {
  test(`gates-rows rejects CI JSON missing ${name}`, t => {
    const directory = mkdtempSync(join(tmpdir(), 'picsee-gates-rows-'));
    t.after(() => rmSync(directory, { recursive: true, force: true }));
    const file = join(directory, 'run.json');
    writeFileSync(file, JSON.stringify(run));
    const result = spawnSync(process.execPath, [script, '--ci', file], { encoding: 'utf8' });
    assert.equal(result.status, 2);
    assert.doesNotMatch(result.stdout, /\| PASS \|/);
  });
}

for (const [name, fixture, args] of [
  ['one-character headSha with a full expected head', 'short-head', ['--head', head]],
  ['non-hex headSha', 'nonhex-head', []],
  ['39-hex headSha', '39-head', []],
  ['missing URL', 'missing-url', []],
  ['null URL', 'null-url', []],
  ['non-HTTPS URL', 'http-url', []],
  ['URL row injection', 'injected-url', []],
  ['URL cell injection', 'pipe-url', []],
  ['newline in job conclusion', 'newline-conclusion', []],
  ['incomplete App tests job with success conclusion', 'job-in-progress', []],
]) {
  test(`gates-rows rejects ${name} without output`, () => {
    const result = runCIFixture(fixture, args);
    assert.equal(result.status, 2, result.stderr);
    assert.equal(result.stdout, '');
  });
}

test('valid summary with malformed CI emits no rows for checkGates', t => {
  const fixture = fileURLToPath(new URL('./fixtures/ci-missing-url.json', import.meta.url));
  const result = runRows(t, complete, ['--ci', fixture, '--head', head]);
  assert.equal(result.status, 2, result.stderr);
  assert.equal(result.stdout, '');
});

function runCI(t, run, { summary = false, expectedHead = head } = {}) {
  const directory = mkdtempSync(join(tmpdir(), 'picsee-ci-types-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const file = join(directory, 'run.json');
  writeFileSync(file, JSON.stringify(run));
  const args = ['--ci', file, ...(expectedHead === null ? [] : ['--head', expectedHead])];
  return summary ? runRows(t, typeof summary === 'string' ? summary : complete, args)
    : spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
}
const validRun = () => ({ event: 'pull_request', attempt: 1, headSha: head, url: 'https://github.com/anzchy/picsee/actions/runs/322',
  status: 'completed', jobs: [{ name: 'App tests', status: 'completed', conclusion: 'success',
    steps: [{ name: 'Run App tests', number: 8, status: 'completed', conclusion: 'success' }] }] });

const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
// Dependency-free: Agent tooling runs without npm ci. Scope keys to the job and its direct children.
function appJobDisplayName(source) {
  const lines = source.split(/\r?\n/);
  const start = lines.findIndex(line => /^\s*app-tests:\s*$/.test(line));
  if (start < 0) return undefined;
  const indent = lines[start].search(/\S/);
  const body = [];
  for (const line of lines.slice(start + 1)) {
    if (!line.trim() || line.trimStart().startsWith('#')) continue;
    if (line.search(/\S/) <= indent) break;
    body.push(line);
  }
  const depth = Math.min(...body.map(line => line.search(/\S/)));
  return body.find(line => line.search(/\S/) === depth && /^\s*name: /.test(line))?.trim().slice(6);
}
const appJobName = appJobDisplayName(workflow);

test('workflow App job name lookup survives indentation and name after needs, ignoring nested names', () => {
  for (const indent of [1, 2, 4, 6]) {
    const pad = ' '.repeat(indent);
    const source = `jobs:\n${pad}other:\n${pad}  name: Wrong before\n${pad}app-tests:\n${pad}  needs: changes\n${pad}  steps:\n${pad}    - uses: local/action\n${pad}      with:\n${pad}        name: Wrong nested\n${pad}  name: App tests\n${pad}after:\n${pad}  name: Wrong after\n`;
    assert.equal(appJobDisplayName(source), 'App tests');
    assert.equal(appJobDisplayName(source.replace(`${pad}  name: App tests\n`, '')), undefined);
  }
});
const permutations = values => values.length === 0 ? [[]] : values.flatMap((value, index) =>
  permutations(values.filter((_, other) => other !== index)).map(rest => [value, ...rest]));

for (const scenario of ['docs-only', 'native', 'dispatch-app-tests-false']) {
  test(`gates-rows finds the workflow-named App job on ${scenario} runs regardless of job order`, t => {
    assert.ok(appJobName, 'workflow App tests job has a display name');
    const skipped = scenario === 'docs-only';
    const run = validRun();
    const app = { name: appJobName, status: 'completed', conclusion: skipped ? 'skipped' : 'success',
      steps: [
        { name: 'Build unsigned app', number: 6, status: 'completed', conclusion: skipped ? 'skipped' : 'success' },
        { name: 'Build App tests', number: 7, status: 'completed', conclusion: scenario === 'native' ? 'success' : 'skipped' },
        { name: 'Run App tests', number: 8, status: 'completed', conclusion: scenario === 'native' ? 'success' : 'skipped' },
      ] };
    const jobs = [app, ...['Native inputs', 'Walking skeleton'].map(name =>
      ({ name, status: 'completed', conclusion: 'success' }))];
    const expected = skipped
      ? `| app-tests | NOT RUN | — | App tests skipped (no native input changed) ${run.url} |\n`
      : scenario === 'dispatch-app-tests-false'
        ? `| app-tests | NOT RUN | — | App tests skipped (build-only dispatch, app_tests=false) ${run.url} |\n`
        : `| app-tests | PASS | ${head} | ${run.url} |\n`;
    for (const order of permutations(jobs)) {
      run.jobs = order;
      const result = runCI(t, run);
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, expected, `${scenario}: ${order.map(job => job.name).join(', ')}`);
    }
  });
}

// Exported with gh run view 41790488799 --json headSha,url,status,conclusion,jobs.
// event/attempt supplemented from the same run via gh run view --json event,attempt,headSha,url.
// Real metadata: event=pull_request, attempt=1. Step fields are status/conclusion, not outcome.
const nativeExport = JSON.parse(readFileSync(new URL('./fixtures/ci-app-tests-native.json', import.meta.url), 'utf8'));
for (const [conclusion, jobConclusion, expected] of [
  ['success', 'success', 'PASS'], ['success', 'failure', 'FAIL'], ['success', 'cancelled', 'FAIL'],
  ['failure', 'success', 'FAIL'], ['failure', 'failure', 'FAIL'],
  ['skipped', 'success', 'NOT RUN'],
  ['skipped', 'failure', 'FAIL'], ['skipped', 'cancelled', 'FAIL'],
]) {
  test(`App test step ${conclusion} requires successful job evidence when job is ${jobConclusion}`, t => {
    const run = structuredClone(nativeExport);
    const job = run.jobs[0];
    job.conclusion = jobConclusion;
    const target = job.steps.find(step => step.name === 'Run App tests');
    target.conclusion = conclusion;
    const result = runCI(t, run, { expectedHead: run.headSha });
    assert.equal(result.status, 0, result.stderr);
    const reason = expected === 'PASS' ? run.url
      : expected === 'FAIL' ? (conclusion === 'skipped'
        ? `App tests ${jobConclusion} (test step skipped) ${run.url}`
        : conclusion === 'success' ? `App tests ${jobConclusion} ${run.url}` : `App tests step failure ${run.url}`)
        : `App tests skipped ${run.url}`;
    assert.equal(result.stdout, `| app-tests | ${expected} | ${expected === 'NOT RUN' ? '—' : run.headSha} | ${reason} |\n`);
  });
}

for (const failedBuild of ['Build App tests', 'Build unsigned app']) {
  test(`${failedBuild} failure with skipped tests remains FAIL`, t => {
    // Synthetic failure trace derived from the recorded native gh shape, not a claimed live failed run.
    const run = structuredClone(nativeExport);
    run.conclusion = 'failure';
    const job = run.jobs[0];
    job.conclusion = 'failure';
    job.steps.find(step => step.name === failedBuild).conclusion = 'failure';
    job.steps.find(step => step.name === 'Run App tests').conclusion = 'skipped';
    if (failedBuild === 'Build unsigned app') {
      job.steps.find(step => step.name === 'Build App tests').conclusion = 'skipped';
    }
    const result = runCI(t, run, { expectedHead: run.headSha });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | FAIL | ${run.headSha} | App tests failure (test step skipped) ${run.url} |\n`);
  });
}

for (const conclusion of ['', 'unknown', 'neutral']) {
  test(`skipped tests with unverified job conclusion ${JSON.stringify(conclusion)} cannot claim NOT RUN`, t => {
    const run = validRun();
    run.jobs[0].conclusion = conclusion;
    run.jobs[0].steps = [
      { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
      { name: 'Build App tests', status: 'completed', conclusion: 'skipped' },
      { name: 'Run App tests', status: 'completed', conclusion: 'skipped' },
    ];
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests step evidence missing or invalid ${run.url} |\n`);
  });
}

for (const steps of [undefined, null, {}, [], [null], [[]], ['Run App tests'],
  [{ status: 'completed', conclusion: 'success' }],
  [{ name: 7, status: 'completed', conclusion: 'success' }],
  [{ name: 'Run App tests', status: 'completed', conclusion: '' }],
  [{ name: 'Build unsigned app', status: 'completed', conclusion: 'success' }],
  [{ name: 'Run App tests', conclusion: 'success' }],
  [{ name: 'Run App tests', status: 'in_progress', conclusion: 'success' }],
  [{ name: 'Run App tests', status: 'completed', outcome: 'success' }],
  [{ name: 'Run App tests', status: 'completed', conclusion: 'unknown' }],
  [{ name: 'Run App tests', status: 'completed', conclusion: ['success'] }],
  [{ name: 'Run App tests', status: 'completed', conclusion: 'success' },
   { name: 'Run App tests', status: 'completed', conclusion: 'skipped' }],
]) {
  test(`successful job with unverified test evidence never passes: ${JSON.stringify(steps)}`, t => {
    const run = validRun();
    run.jobs[0].steps = steps;
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests step evidence missing or invalid ${run.url} |\n`);
  });
}

for (const field of ['name', 'status', 'conclusion']) {
  test(`malformed step ${field} cannot inject a partial Gates table`, t => {
    const run = validRun();
    run.jobs[0].steps[0][field] = 'success\n| forged | PASS |';
    const result = runCI(t, run, { summary: true });
    assert.equal(result.status, 2);
    assert.equal(result.stdout, '');
  });
}

for (const conclusion of ['success', 'failure']) {
  test(`App step ${conclusion} is invariant under unrelated step order`, t => {
    const run = validRun();
    const steps = [
      { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
      { name: 'Run App tests', status: 'completed', conclusion },
      { name: 'Upload first App attempt', status: 'completed', conclusion: 'skipped' },
    ];
    for (const order of permutations(steps)) {
      run.jobs[0].steps = order;
      const result = runCI(t, run);
      assert.equal(result.status, 0, result.stderr);
      const reason = conclusion === 'success' ? run.url : `App tests step failure ${run.url}`;
      assert.equal(result.stdout, `| app-tests | ${conclusion === 'success' ? 'PASS' : 'FAIL'} | ${head} | ${reason} |\n`);
    }
  });
}

test('App test step order cannot change a build-only skipped verdict', t => {
  const run = validRun();
  const steps = [
    { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
    { name: 'Build App tests', status: 'completed', conclusion: 'skipped' },
    { name: 'Run App tests', status: 'completed', conclusion: 'skipped' },
  ];
  for (const order of permutations(steps)) {
    run.jobs[0].steps = order;
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT RUN | — | App tests skipped (build-only dispatch, app_tests=false) ${run.url} |\n`);
  }
});

for (const field of ['headSha', 'url', 'status', 'job.name', 'job.status', 'job.conclusion']) {
  for (const value of [undefined, null, 7, true, {}, [], ['completed\r\n| forged |']]) {
    for (const stale of [false, true]) {
      test(`CI rejects ${field}=${JSON.stringify(value)} with ${stale ? 'stale' : 'current'} head and no partial summary`, t => {
        const run = validRun();
        if (field.startsWith('job.')) run.jobs[0][field.slice(4)] = value;
        else run[field] = value;
        const result = runCI(t, run, { summary: true, expectedHead: stale ? 'b'.repeat(40) : head });
        assert.equal(result.status, 2, result.stderr);
        assert.equal(result.stdout, '');
      });
    }
  }
}
for (const field of ['status', 'job.conclusion']) {
  for (const delimiter of ['\r', '\n', '|']) {
    test(`CI rejects array ${field} containing ${JSON.stringify(delimiter)}`, t => {
      const run = validRun();
      if (field === 'status') run.status = [`completed${delimiter}injected`];
      else run.jobs[0].conclusion = [`failure${delimiter}injected`];
      const result = runCI(t, run);
      assert.equal(result.status, 2, result.stderr);
      assert.equal(result.stdout, '');
    });
  }
}
for (const field of ['status', 'conclusion']) {
test(`forged-row ${field} arrays cannot supply a Gates table accepted by checkGates`, async t => {
  const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
  const run = validRun();
  const forged = [`completed\n| app-tests | PASS | ${head} | forged CI |\n`];
  if (field === 'status') run.status = forged;
  else run.jobs[0].conclusion = forged;
  const result = runCI(t, run, { summary: true });
  const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling |\n| device-smoke | N/A | — | tooling |\n`;
  assert.equal(checkGates(body, head).ok, false);
  assert.equal(result.status, 2, result.stderr);
  assert.equal(result.stdout, '');
});
}
for (const job of [null, [], 'App tests', { name: 'Other job', status: [], conclusion: 'success' }]) {
  test(`CI validates every job before stale-head handling: ${JSON.stringify(job)}`, t => {
    const run = validRun();
    run.jobs.push(job);
    const result = runCI(t, run, { expectedHead: 'b'.repeat(40) });
    assert.equal(result.status, 2, result.stderr);
    assert.equal(result.stdout, '');
  });
}

test('gates-rows requires a summary or CI run', () => {
  for (const args of [[], ['--head', head]]) {
    const result = spawnSync(process.execPath, [script, ...args], { encoding: 'utf8' });
    assert.equal(result.status, 2);
    assert.match(result.stderr, /^usage:/);
  }
});

test('summary and CI rows pass checkGates; stale CI carries NOT VERIFIED', async t => {
  const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
  const table = rows => `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${rows}\n| audit | N/A | — | tooling-only test |\n| device-smoke | N/A | — | no user-visible change |\n`;
  const current = runCI(t, validRun(), { summary: true });
  assert.equal(current.status, 0, current.stderr);
  assert.equal(current.stdout.trim().split('\n').length, 8);
  assert.deepEqual(checkGates(table(current.stdout.trim()), head), { ok: true });

  const stale = runRows(t, complete, ['--ci', fileURLToPath(new URL('./fixtures/ci-stale.json', import.meta.url)), '--head', head]);
  assert.equal(stale.status, 0, stale.stderr);
  const staleBody = table(stale.stdout.trim());
  assert.match(staleBody, /\| app-tests \| NOT VERIFIED \|/);
  assert.deepEqual(checkGates(staleBody, head), { ok: true });
});

function assertAmbiguous(t, summary) {
  const result = runRows(t, summary, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  const rows = result.stdout.trim().split('\n');
  assert.equal(rows.length, 7);
  for (const row of rows) assert.match(row, new RegExp(`\\| NOT VERIFIED \\| ${head} \\| owner-gates summary ambiguous \\|$`));
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
}

for (const [design, status, lint] of [['0', 'PASS', { ok: true }], ['7', 'FAIL', { ok: false, reason: 'design-check is a FAIL row' }], [undefined, 'NOT VERIFIED', { ok: true }]]) {
  test(`design=${design ?? 'missing'} survives summary, Gates rows and PR lint`, async t => {
    const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
    const summary = complete.replace('design=0\n', design === undefined ? '' : `design=${design}\n`);
    const result = runCI(t, validRun(), { summary });
    assert.equal(result.status, 0, result.stderr);
    const source = design === undefined ? 'owner-gates summary missing design' : `owner-gates design=${design}`;
    assert.ok(result.stdout.trim().split('\n').includes(`| design-check | ${status} | ${head} | ${source} |`), result.stdout);
    const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling-only test |\n| device-smoke | N/A | — | no user-visible change |\n`;
    assert.deepEqual(checkGates(body, head), lint);
  });
}

test('duplicate design evidence including whitespace is ambiguous', t => {
  assertAmbiguous(t, complete.replace('design=0\n', 'design=0\ndesign = 7\n'));
});

test('malformed design evidence makes every lane unverified', t => {
  const result = runRows(t, complete.replace('design=0', 'design=invalid'), ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  const rows = result.stdout.trim().split('\n');
  assert.equal(rows.length, 7);
  for (const row of rows) assert.match(row, new RegExp(`\\| NOT VERIFIED \\| ${head} \\| owner-gates summary malformed \\|$`));
});

test('gates-rows rejects duplicate lane keys as ambiguous', t => {
  assertAmbiguous(t, complete.replace('node=0\n', 'node=0\nnode=1\n'));
});

test('gates-rows normalises whitespace before detecting duplicate keys', t => {
  assertAmbiguous(t, complete.replace('node=0\n', 'node=0\nnode = 1\n'));
});

test('gates-rows rejects a malformed recognised lane value', t => {
  const result = runRows(t, complete.replace('node=0', 'node=abc'), ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  const rows = result.stdout.trim().split('\n');
  assert.equal(rows.length, 7);
  for (const row of rows) assert.match(row, new RegExp(`\\| NOT VERIFIED \\| ${head} \\| owner-gates summary malformed \\|$`));
  assert.doesNotMatch(result.stdout, /\| (?:PASS|FAIL) \|/);
});

test('gates-rows rejects two concatenated runs as ambiguous', t => {
  assertAmbiguous(t, complete + complete.replaceAll(head, 'b'.repeat(40)));
});

test('gates-rows rejects DONE followed by another record as ambiguous', t => {
  assertAmbiguous(t, complete + 'late=1\n');
});

test('gates-rows converts a complete owner-gates summary to seven PASS rows', t => {
  const result = runRows(t, complete, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.stdout.trim().split('\n'), [
    `| package-tests | PASS | ${head} | owner-gates swift=0 |`,
    `| package-coverage | PASS | ${head} | owner-gates lcov=0 |`,
    `| unsigned-build | PASS | ${head} | owner-gates xcodebuild=0 |`,
    `| node-tooling | PASS | ${head} | owner-gates node=0 |`,
    `| ledger | PASS | ${head} | owner-gates ledger=0 |`,
    `| diff-check | PASS | ${head} | owner-gates diffcheck=0 |`,
    `| design-check | PASS | ${head} | owner-gates design=0 |`,
  ]);
});

test('gates-rows marks every row NOT VERIFIED without final DONE', t => {
  const result = runRows(t, complete.replace('DONE\n', ''), ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  const rows = result.stdout.trim().split('\n');
  assert.equal(rows.length, 7);
  for (const row of rows) assert.match(row, new RegExp(`\\| NOT VERIFIED \\| ${head} \\| owner-gates summary incomplete \\|$`));
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
});

test('gates-rows marks every row NOT VERIFIED for a stale summary head', t => {
  const currentHead = 'b'.repeat(40);
  const result = runRows(t, complete, ['--head', currentHead]);
  assert.equal(result.status, 0, result.stderr);
  const rows = result.stdout.trim().split('\n');
  assert.equal(rows.length, 7);
  for (const row of rows) assert.match(row, new RegExp(`\\| NOT VERIFIED \\| ${head} \\| owner-gates stale head ${head.slice(0, 7)} \\|$`));
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
});

test('gates-rows converts a non-zero lane exit to FAIL', t => {
  const result = runRows(t, complete.replace('xcodebuild=0', 'xcodebuild=1'), ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, new RegExp(`^\\| unsigned-build \\| FAIL \\| ${head} \\| owner-gates xcodebuild=1 \\|$`, 'm'));
  assert.equal(result.stdout.match(/\| PASS \|/g).length, 6);
});

test('gates-rows marks a missing key NOT RUN with a reason', t => {
  const result = runRows(t, complete.replace('node=0\n', ''), ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /^\| node-tooling \| NOT RUN \| — \| owner-gates summary missing node \|\n/m);
  assert.equal(result.stdout.match(/\| PASS \|/g).length, 6);
});

test('gates-rows rejects a missing summary without emitting PASS', t => {
  const directory = mkdtempSync(join(tmpdir(), 'picsee-gates-rows-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const result = spawnSync(process.execPath, [script, join(directory, 'missing.txt'), '--head', head], { encoding: 'utf8' });
  assert.notEqual(result.status, 0);
  assert.doesNotMatch(result.stdout, /\| PASS \|/);
});

test('CI design-check job uses pinned actions and runs the design gate', async () => {
  const { readFileSync } = await import('node:fs');
  const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
  const job = workflow.match(/^  design-check:\n([\s\S]*?)(?=^  [a-z][a-z-]*:\n|$(?![\s\S]))/m)?.[1];
  assert.ok(job, 'missing design-check job');
  assert.match(job, /name: Design check/);
  assert.doesNotMatch(job, /^    if:/m, '#1149 (#1148 M1): no job condition; a dispatch runs the CI script tests');
  assert.match(job, /runs-on: ubuntu-latest/);
  assert.match(job, /timeout-minutes: 10/);
  assert.match(job, /actions\/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4\.4\.0/);
  assert.match(job, /actions\/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4\.4\.0/);
  assert.match(job, /run: npm ci --ignore-scripts/);
  // #788: the same install command, now inside the bounded install retry.
  assert.match(job, /^          scripts\/ci\/retry\.sh 3 \d+ npx playwright install --with-deps chromium$/m);
  assert.match(job, /run: npm run design:check/);
});

test('PR-body workflow isolates PR tests from the trusted body-gates runner', async () => {
  const { readFileSync } = await import('node:fs');
  const workflow = readFileSync(new URL('../../.github/workflows/pr-body.yml', import.meta.url), 'utf8');
  const gatesWorkflow = readFileSync(new URL('../../.github/workflows/pr-body-gates.yml', import.meta.url), 'utf8');
  const ci = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
  assert.match(workflow, /on:\n  pull_request:\n    types: \[opened, edited, synchronize, reopened\]/);
  assert.match(workflow, /permissions:\n  contents: read/);
  assert.match(workflow, /concurrency:\n  group: agent-tooling-\$\{\{ github\.event\.pull_request\.number \}\}-\$\{\{ github\.run_id \}\}\n  cancel-in-progress: false/);
  assert.match(gatesWorkflow, /concurrency:\n  group: pr-body-gates-\$\{\{ github\.event\.pull_request\.number \}\}-\$\{\{ github\.run_id \}\}\n  cancel-in-progress: false/);
  assert.doesNotMatch(ci, /^  pr-body-lint:/m);
  assert.match(workflow, /^    needs: tooling-decision$/m);
  assert.match(workflow, /^    needs: \[tooling-decision, agent-tests\]$/m);
  const agentJob = workflow.match(/^  agent-tests:\n([\s\S]*?)(?=^  [a-z][a-z-]*:\n|$(?![\s\S]))/m)?.[1];
  const gatesJob = gatesWorkflow.match(/^  pr-body-gates:\n([\s\S]*?)(?=^  [a-z][a-z-]*:\n|$(?![\s\S]))/m)?.[1];
  assert.ok(agentJob, 'missing agent-tests job');
  assert.ok(gatesJob, 'missing independent pr-body-gates job');
  assert.match(agentJob, /- name: Checkout PR head[\s\S]*?ref: \$\{\{ github\.event\.pull_request\.head\.sha \}\}[\s\S]*?path: pr-head/);
  assert.match(agentJob, /- name: Test agent tooling\n        working-directory: pr-head\n        run: node --test scripts\/agents\/\*\.test\.mjs/);
  assert.match(agentJob, /runs-on: ubuntu-latest/);
  assert.match(agentJob, /timeout-minutes: 10/);
  const command = agentJob.match(/run: (node --test .+)/)?.[1];
  assert.ok(command, 'missing tooling test command');
  for (const suite of ['agents', 'perf', 'ledger', 'tdd']) {
    assert.ok(command.split(/\s+/).includes(`scripts/${suite}/*.test.mjs`), `missing ${suite} suite`);
  }
  assert.match(gatesJob, /if: github\.event_name == 'pull_request'/);
  assert.match(gatesJob, /- name: Checkout trusted base[\s\S]*?ref: \$\{\{ github\.event\.pull_request\.base\.sha \}\}[\s\S]*?path: trusted/);
  assert.match(gatesJob, /- name: Checkout PR head[\s\S]*?ref: \$\{\{ github\.event\.pull_request\.head\.sha \}\}[\s\S]*?path: pr-head/);
  assert.match(gatesJob, /actions\/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4\.4\.0/);
  assert.doesNotMatch(gatesJob, /node --test/);
  for (const line of gatesJob.split('\n').filter(line => /\bnode\s+/.test(line))) {
    assert.match(line, /\bnode\s+(?:\.\.\/)?trusted\/|\bnode --input-type=module <<'NODE'/, line);
  }
  assert.match(gatesJob, /- name: Check PR body gates\n        working-directory: pr-head/);
  assert.match(gatesJob, /gh api "repos\/\$\{GITHUB_REPOSITORY\}\/pulls\/\$\{EXPECTED_PR\}"/);
  assert.doesNotMatch(gatesJob, /PR_BODY: \$\{\{ github\.event\.pull_request\.body \}\}/);
  assert.match(gatesJob, /grep -q '\^export function checkGates' \.\.\/trusted\/scripts\/agents\/ui-parity-pr-body-lint\.mjs/);
  assert.match(gatesJob, /trusted PR-body lint lacks checkGates/);
  assert.match(gatesJob, /writeFileSync\(`\$\{process\.env\.RUNNER_TEMP\}\/pr-body\.md`, pr\.body\)/);
  assert.match(gatesJob, /node \.\.\/trusted\/scripts\/agents\/ui-parity-pr-body-lint\.mjs --base "\$EXPECTED_BASE" --body-file "\$RUNNER_TEMP\/pr-body\.md"/);
  const shell = [...gatesJob.matchAll(/run: \|\n((?:        .*\n?)+)/g)].map(match => match[1]).join('\n');
  assert.doesNotMatch(shell, /\$\{\{\s*github\.event\.pull_request\.body/);
  assert.doesNotMatch(gatesJob, /xcode/i);
});

test('pre-Gates baseline lint fails the trusted guard', async t => {
  const { readFileSync, mkdtempSync, mkdirSync, writeFileSync, rmSync } = await import('node:fs');
  const { execFileSync } = await import('node:child_process');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const workflow = readFileSync(new URL('../../.github/workflows/pr-body-gates.yml', import.meta.url), 'utf8');
  const checkStep = workflow.match(/- name: Check PR body gates\n([\s\S]*)$/)?.[1];
  assert.ok(checkStep, 'missing Check PR body gates step');
  const indentedShell = checkStep.match(/run: \|\n((?:          .*\n?)+)/)?.[1];
  assert.ok(indentedShell, 'missing trusted lint shell');
  const shell = indentedShell.split('\n').filter(Boolean).map(line => line.slice(10)).join('\n');
  const root = fileURLToPath(new URL('../../', import.meta.url));
  // Captured verbatim from 3de39c60; test data must survive depth-one CI.
  const baseline = readFileSync(new URL('./fixtures/pre-gates-lint.mjs.txt', import.meta.url), 'utf8');
  assert.doesNotMatch(baseline, /^export function checkGates/m);
  const directory = mkdtempSync(join(tmpdir(), 'picsee-trusted-lint-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  mkdirSync(join(directory, 'trusted/scripts/agents'), { recursive: true });
  mkdirSync(join(directory, 'pr-head'));
  writeFileSync(join(directory, 'trusted/scripts/agents/ui-parity-pr-body-lint.mjs'), baseline);
  const result = spawnSync('bash', ['-eu', '-c', shell], {
    cwd: join(directory, 'pr-head'),
    env: { ...process.env, PR_BODY: '## Summary\n', RUNNER_TEMP: directory },
    encoding: 'utf8',
  });
  assert.equal(result.status, 1, result.stdout + result.stderr);
  assert.match(result.stderr, /trusted PR-body lint lacks checkGates/);
  assert.doesNotMatch(result.stdout, /UI-Parity PR body: PASS/);
});

test('GitHub Actions pins every remote uses line to a SHA with a version comment', async () => {
  const { readFileSync, readdirSync } = await import('node:fs');
  const directory = new URL('../../.github/workflows/', import.meta.url);
  for (const file of readdirSync(directory).filter(file => file.endsWith('.yml'))) {
    const lines = readFileSync(new URL(file, directory), 'utf8').split(/\r?\n/);
    for (const line of lines.filter(line => /^\s*uses:/.test(line))) {
      if (/^\s*uses: \.\//.test(line)) continue;
      assert.match(line, /^\s*uses: \S+@[0-9a-f]{40} # v\S+$/, `${file}: ${line.trim()}`);
    }
  }
});

// Specification change authorized by #613 §3: successful steps cannot override job failure.
for (const conclusion of ['failure', 'cancelled']) {
  test(`successful App step in ${conclusion} job fixture is FAIL`, () => {
    const result = runCIFixture(`step-success-job-${conclusion}`, ['--head', head]);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | FAIL | ${head} | App tests ${conclusion} https://github.com/anzchy/picsee/actions/runs/319000001 |\n`);
  });
}

for (const conclusion of ['', 'unknown', 'neutral', 'timed_out', 'action_required', 'stale', 'new-conclusion']) {
  test(`successful App step with job conclusion ${JSON.stringify(conclusion)} is unverified`, t => {
    const run = validRun();
    run.jobs[0].conclusion = conclusion;
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests step evidence missing or invalid ${run.url} |\n`);
  });
}

const diagnosticMarkers = ['Record repeat job start', 'Validate App repeat input', 'Upload App repeat logs'];
for (const name of diagnosticMarkers) {
  for (const [status, conclusion] of [['completed', 'success'], ['completed', 'failure'],
    ['completed', 'unknown'], ['in_progress', ''], ['in_progress', 'skipped']]) {
    test(`diagnostic marker ${name} ${status}/${conclusion} cannot provide full App PASS`, t => {
      const run = validRun();
      run.jobs[0].steps.push({ name, status, conclusion });
      const result = runCI(t, run);
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests diagnostic run does not prove full-suite scope ${run.url} |\n`);
    });
  }
}

for (const metadata of [{ event: 'workflow_dispatch' }, { attempt: 2 }, { event: 'workflow_dispatch', attempt: 2 }]) {
  test(`diagnostic run metadata ${JSON.stringify(metadata)} cannot provide full App PASS`, t => {
    const result = runCI(t, Object.assign(validRun(), metadata));
    assert.equal(result.status, 0, result.stderr);
    const run = validRun();
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests diagnostic run does not prove full-suite scope ${run.url} |\n`);
  });
}

test('skipped diagnostic markers and unrelated similar names preserve full App success', t => {
  const run = Object.assign(validRun(), { event: 'pull_request', attempt: 1 });
  run.jobs[0].steps.push(...diagnosticMarkers.map(name => ({ name, status: 'completed', conclusion: 'skipped' })),
    { name: 'Upload App repeat logs unrelated', status: 'completed', conclusion: 'success' });
  const result = runCI(t, run);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `| app-tests | PASS | ${head} | ${run.url} |\n`);
});

test('build-only diagnostic dispatch still reports app_tests=false NOT RUN', t => {
  const run = Object.assign(validRun(), { event: 'workflow_dispatch', attempt: 2 });
  run.jobs[0].steps = [
    { name: 'Validate App repeat input', status: 'completed', conclusion: 'success' },
    { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
    { name: 'Build App tests', status: 'completed', conclusion: 'skipped' },
    { name: 'Run App tests', status: 'completed', conclusion: 'skipped' },
  ];
  const result = runCI(t, run);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `| app-tests | NOT RUN | — | App tests skipped (build-only dispatch, app_tests=false) ${run.url} |\n`);
});

test('S6 finite-domain evidence weakening never creates App PASS', t => {
  const assertVerdict = (run, expected) => {
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout.includes('| app-tests | PASS |'), expected, JSON.stringify(run));
  };
  for (const status of ['completed', 'in_progress', 'unknown']) {
    for (const job of ['success', 'failure', 'cancelled', 'unknown']) {
      for (const step of ['success', 'failure', 'skipped', 'unknown']) {
        const run = validRun();
        run.status = status;
        run.jobs[0].conclusion = job;
        run.jobs[0].steps[0].conclusion = step;
        assertVerdict(run, status === 'completed' && job === 'success' && step === 'success');
      }
    }
  }
  for (const stale of [false, true]) {
    for (const jobs of [0, 1, 2]) {
      for (const steps of [0, 1, 2]) {
        for (const diagnostic of [false, true]) {
          const run = validRun();
          if (stale) run.headSha = 'b'.repeat(40);
          const job = run.jobs[0];
          job.steps = Array.from({ length: steps }, () => structuredClone(job.steps[0]));
          if (diagnostic) job.steps.push({ name: diagnosticMarkers[0], status: 'completed', conclusion: 'success' });
          run.jobs = Array.from({ length: jobs }, () => structuredClone(job));
          assertVerdict(run, !stale && jobs === 1 && steps === 1 && !diagnostic);
        }
      }
    }
  }
});

for (const conclusion of ['failure', 'cancelled']) {
  test(`one invocation preserves ${conclusion} App job for real checkGates rejection`, async t => {
    const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
    const run = validRun();
    run.jobs[0].conclusion = conclusion;
    const result = runCI(t, run, { summary: true });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout.trim().split('\n').length, 8);
    const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling only |\n| device-smoke | N/A | — | no UI change |\n`;
    assert.deepEqual(checkGates(body, head), { ok: false, reason: 'app-tests is a FAIL row' });
  });
}


// Fix1 specification: absent provenance is no longer accepted as current, ordinary attempt 1.
for (const missing of ['--head', 'event', 'attempt', 'event+attempt', '--head+event+attempt']) {
  test(`successful App evidence with missing ${missing} is exactly unverified`, t => {
    const run = validRun();
    if (missing.includes('event')) delete run.event;
    if (missing.includes('attempt')) delete run.attempt;
    const noHead = missing.includes('--head');
    const reason = noHead ? '--head not supplied' : missing.includes('event') ? 'event not exported' : 'attempt not exported';
    const result = runCI(t, run, { expectedHead: noHead ? null : head });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests ${reason} ${run.url} |\n`);
  });
}

for (const event of [null, '', ' ', 1, true, [], {}, 'PULL_REQUEST', 'pull-request', 'pull\rrequest', 'pull\nrequest', 'pull|request']) {
  test(`successful App evidence with invalid event ${JSON.stringify(event)} is exactly unverified`, t => {
    const run = Object.assign(validRun(), { event });
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests event invalid ${run.url} |\n`);
  });
}

for (const attempt of [null, '1', 0, -1, 1.5, true, [], {}]) {
  test(`successful App evidence with invalid attempt ${JSON.stringify(attempt)} is exactly unverified`, t => {
    const run = Object.assign(validRun(), { attempt });
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests attempt invalid ${run.url} |\n`);
  });
}

test('explicit push provenance permits full first-attempt App PASS', t => {
  const run = Object.assign(validRun(), { event: 'push' });
  const result = runCI(t, run);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `| app-tests | PASS | ${head} | ${run.url} |\n`);
});

test('S6 all metadata removals and diagnostic alternatives deny App PASS', t => {
  for (const suppliedHead of [false, true]) {
    for (const event of [undefined, 'pull_request', 'workflow_dispatch']) {
      for (const attempt of [undefined, 1, 2]) {
        const run = Object.assign(validRun(), { event, attempt });
        run.jobs[0].steps.push(...diagnosticMarkers.map(name => ({ name, status: 'completed', conclusion: 'skipped' })));
        const result = runCI(t, run, { expectedHead: suppliedHead ? head : null });
        assert.equal(result.status, 0, result.stderr);
        const missing = !suppliedHead ? '--head not supplied' : event === undefined ? 'event not exported'
          : attempt === undefined ? 'attempt not exported' : undefined;
        const diagnostic = event === 'workflow_dispatch' || attempt === 2;
        const expected = missing ? `| app-tests | NOT VERIFIED | ${head} | App tests ${missing} ${run.url} |\n`
          : diagnostic ? `| app-tests | NOT VERIFIED | ${head} | App tests diagnostic run does not prove full-suite scope ${run.url} |\n`
            : `| app-tests | PASS | ${head} | ${run.url} |\n`;
        assert.equal(result.stdout, expected, JSON.stringify({ suppliedHead, event, attempt }));
      }
    }
  }
});

test('missing provenance preserves known failures and intentional NOT RUN', t => {
  for (const scenario of ['failure', 'cancelled', 'step-failure', 'docs-only', 'build-only']) {
    for (const missing of ['--head', 'event', 'attempt']) {
      const run = validRun();
      const job = run.jobs[0];
      let expected;
      if (scenario === 'failure' || scenario === 'cancelled') {
        job.conclusion = scenario;
        expected = `| app-tests | FAIL | ${head} | App tests ${scenario} ${run.url} |\n`;
      } else if (scenario === 'step-failure') {
        job.steps[0].conclusion = 'failure';
        expected = `| app-tests | FAIL | ${head} | App tests step failure ${run.url} |\n`;
      } else if (scenario === 'docs-only') {
        job.conclusion = 'skipped';
        run.jobs.push(...['Native inputs', 'Walking skeleton'].map(name => ({ name, status: 'completed', conclusion: 'success' })));
        expected = `| app-tests | NOT RUN | — | App tests skipped (no native input changed) ${run.url} |\n`;
      } else {
        job.steps = [
          { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
          { name: 'Build App tests', status: 'completed', conclusion: 'skipped' },
          { name: 'Run App tests', status: 'completed', conclusion: 'skipped' },
        ];
        expected = `| app-tests | NOT RUN | — | App tests skipped (build-only dispatch, app_tests=false) ${run.url} |\n`;
      }
      if (missing === 'event') delete run.event;
      if (missing === 'attempt') delete run.attempt;
      const result = runCI(t, run, { expectedHead: missing === '--head' ? null : head });
      assert.equal(result.status, 0, result.stderr);
      assert.equal(result.stdout, expected, `${scenario}: ${missing}`);
    }
  }
});

for (const missing of ['--head', 'event', 'attempt']) {
  test(`combined rows preserve exact missing ${missing} evidence for real checkGates`, async t => {
    const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
    const run = validRun();
    if (missing === 'event') delete run.event;
    if (missing === 'attempt') delete run.attempt;
    const result = runCI(t, run, { summary: true, expectedHead: missing === '--head' ? null : head });
    assert.equal(result.status, 0, result.stderr);
    const rows = result.stdout.trim().split('\n');
    assert.equal(rows.length, 8);
    const reason = missing === '--head' ? '--head not supplied' : `${missing} not exported`;
    assert.equal(rows.at(-1), `| app-tests | NOT VERIFIED | ${head} | App tests ${reason} ${run.url} |`);
    const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling only |\n| device-smoke | N/A | — | no UI change |\n`;
    assert.deepEqual(checkGates(body, head), { ok: true });
  });
}

for (const event of ['workflow_dispatch\n', 'pull_request\r\n']) {
  test(`event with trailing line ending ${JSON.stringify(event)} is invalid`, t => {
    const run = Object.assign(validRun(), { event });
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests event invalid ${run.url} |\n`);
  });
}

// Owner 2026-11-14: owner-gates gained a local apptests lane; its row comes from apptests=, never from xcodebuild=.
const withApp = value => complete.replace('xcodebuild=0\n', `xcodebuild=0\napptests=${value}\napptests: Tests run: 412, Failures: 0, Errors: 0, Skipped: 0\n`);
test('new owner summary maps skipped native lanes to lint-valid N/A rows', async t => {
  const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
  const summary = complete.replace('swift=0\nlcov=0\n', 'swift=skipped (no native inputs)\nlcov=skipped (no native inputs)\n')
    .replace('xcodebuild=0\n', 'xcodebuild=0\napptests-retained=skipped (no App-facing change)\napptests-hosted=skipped (no App-facing change)\napptests=skip (no App-facing change)\n')
    .replace('node=0\n', 'node-agents=skipped (no subject in diff)\nnode-tdd=skipped (no subject in diff)\nnode=0\n');
  const result = runRows(t, summary, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /^\| package-tests \| N\/A \| — \| owner-gates swift=skipped \(no native inputs\) \|$/m);
  assert.match(result.stdout, /^\| package-coverage \| N\/A \| — \| owner-gates lcov=skipped \(no native inputs\) \|$/m);
  const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling |\n| device-smoke | N/A | — | tooling |\n`;
  assert.deepEqual(checkGates(body, head), { ok: true });
});

test('new owner summary sources local App row from retained and ignores fact lines', async t => {
  const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
  const summary = complete.replace('xcodebuild=0\n', 'xcodebuild=0\napptests-retained=1 2/1\napptests-retained: tests=2 failed=1\napptests-hosted=skipped (OWNER_GATES_HOSTED=0; hosted CI binding)\napptests=0\n');
  const result = runRows(t, summary, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, new RegExp(`^\\| app-tests \\| FAIL \\| ${head} \\| owner-gates apptests-retained=1 2/1; hosted CI binding \\|$`, 'm'));
  assert.doesNotMatch(result.stdout, /summary malformed/);
  const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling |\n| device-smoke | N/A | — | tooling |\n`;
  assert.deepEqual(checkGates(body, head), { ok: false, reason: 'app-tests is a FAIL row' });
});

test('new retained PASS says hosted CI binding, while supplied CI remains the only App row', t => {
  const summary = complete.replace('xcodebuild=0\n', 'xcodebuild=0\napptests-retained=0 2/0\napptests-hosted=skipped (OWNER_GATES_HOSTED=0; hosted CI binding)\napptests=0\n');
  const local = runRows(t, summary, ['--head', head]);
  assert.equal(local.status, 0, local.stderr);
  assert.match(local.stdout, new RegExp(`^\\| app-tests \\| PASS \\| ${head} \\| owner-gates apptests-retained=0 2/0; hosted CI binding \\|$`, 'm'));
  const ci = runCI(t, validRun(), { summary });
  assert.equal(ci.status, 0, ci.stderr);
  assert.deepEqual(ci.stdout.trim().split('\n').filter(line => line.startsWith('| app-tests |')),
    [`| app-tests | PASS | ${head} | ${validRun().url} |`]);
});
test('1044 retained permission skips are named in local Gates source and hosted CI stays binding', t => {
  const summary = complete.replace('xcodebuild=0\n', 'xcodebuild=0\napptests-retained=0 1023/0 skipped-permission=2\napptests-hosted=skipped (OWNER_GATES_HOSTED=0; hosted CI binding)\napptests=0 skipped-permission=2\n');
  const local = runRows(t, summary, ['--head', head]);
  assert.equal(local.status, 0, local.stderr);
  assert.match(local.stdout, /app-tests \| PASS .*skipped-permission=2; hosted CI binding/);
  const ci = runCI(t, validRun(), { summary });
  assert.doesNotMatch(ci.stdout, /skipped-permission=2/);
});
test('1044 malformed or conflicting retained permission counts fail closed', t => {
  for (const value of ['0 1023/0 skipped-permission=3', '70 1023/0 skipped-permission=2', '0 0/0 skipped-permission=2']) {
    const summary = complete.replace('xcodebuild=0\n', `xcodebuild=0\napptests-retained=${value}\napptests=0 skipped-permission=2\n`);
    assert.match(runRows(t, summary, ['--head', head]).stdout, /summary malformed/);
  }
});

test('opted-in hosted failure makes local App row FAIL', async t => {
  const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
  const summary = complete.replace('xcodebuild=0\n', 'xcodebuild=0\napptests-retained=0 2/0\napptests-hosted=70\napptests-hosted: hung\napptests=70\n');
  const result = runRows(t, summary, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, new RegExp(`^\\| app-tests \\| FAIL \\| ${head} \\| owner-gates apptests-retained=0 2/0; hosted=70 \\|$`, 'm'));
  const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling |\n| device-smoke | N/A | — | tooling |\n`;
  assert.deepEqual(checkGates(body, head), {ok:false, reason:'app-tests is a FAIL row'});
});

test('node-tooling Source names any skipped suites', t => {
  const summary = complete.replace('node=0\n', 'node-agents=skipped (reviewed native-only diff)\nnode-tdd=skipped (reviewed native-only diff)\nnode=0\n');
  const result = runRows(t, summary, ['--head', head]);
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, new RegExp(`^\\| node-tooling \\| PASS \\| ${head} \\| owner-gates node=0; node-agents=skipped \\(reviewed native-only diff\\); node-tdd=skipped \\(reviewed native-only diff\\) \\|$`, 'm'));
});
for (const [value, row] of [
  ['0', `| app-tests | PASS | ${head} | owner-gates apptests=0 |`],
  ['65', `| app-tests | FAIL | ${head} | owner-gates apptests=65 |`],
  ['skip (no App-facing change)', '| app-tests | NOT RUN | — | owner-gates apptests=skip (no App-facing change) |'],
]) {
  test(`summary apptests=${value} yields one app-tests row after unsigned-build and passes the lint shape`, async t => {
    const { checkGates } = await import('./ui-parity-pr-body-lint.mjs');
    const result = runRows(t, withApp(value), ['--head', head]);
    assert.equal(result.status, 0, result.stderr);
    const rows = result.stdout.trim().split('\n');
    assert.equal(rows.length, 8);
    assert.equal(rows.filter(line => line.startsWith('| app-tests |')).length, 1);
    assert.equal(rows[3], row);
    assert.equal(rows[2], `| unsigned-build | PASS | ${head} | owner-gates xcodebuild=0 |`);
    const body = `## Gates\n\n| Lane | Status | SHA | Source |\n|---|---|---|---|\n${result.stdout}| audit | N/A | — | tooling |\n| device-smoke | N/A | — | tooling |\n`;
    assert.deepEqual(checkGates(body, head), value === '65' ? { ok: false, reason: 'app-tests is a FAIL row' } : { ok: true });
  });
}

test('xcodebuild=0 alone never produces an app-tests row', t => {
  const result = runRows(t, complete, ['--head', head]);
  assert.doesNotMatch(result.stdout, /app-tests/);
  const failedBuild = runRows(t, withApp('0').replace('xcodebuild=0', 'xcodebuild=1'), ['--head', head]);
  assert.match(failedBuild.stdout, /^\| unsigned-build \| FAIL \| [0-9a-f]+ \| owner-gates xcodebuild=1 \|$/m);
  assert.match(failedBuild.stdout, /^\| app-tests \| PASS \| [0-9a-f]+ \| owner-gates apptests=0 \|$/m);
});

test('with --ci the CI app-tests row stays the only app-tests row', t => {
  const result = runCI(t, validRun(), { summary: withApp('65') });
  assert.equal(result.status, 0, result.stderr);
  const appRows = result.stdout.trim().split('\n').filter(line => line.startsWith('| app-tests |'));
  assert.deepEqual(appRows, [`| app-tests | PASS | ${head} | ${validRun().url} |`]);
});

test('duplicate or malformed apptests makes every row NOT VERIFIED', t => {
  const duplicate = runRows(t, withApp('0').replace('apptests=0\n', 'apptests=0\napptests = 1\n'), ['--head', head]);
  const dupRows = duplicate.stdout.trim().split('\n');
  assert.equal(dupRows.length, 8);
  for (const row of dupRows) assert.match(row, /\| NOT VERIFIED \| [0-9a-f]+ \| owner-gates summary ambiguous \|$/);
  const malformed = runRows(t, withApp('maybe'), ['--head', head]);
  const badRows = malformed.stdout.trim().split('\n');
  assert.equal(badRows.length, 8);
  for (const row of badRows) assert.match(row, /\| NOT VERIFIED \| [0-9a-f]+ \| owner-gates summary malformed \|$/);
});

// #1140: the App tests job is now an aggregator. The build steps live in the single App build job and the
// dispatch/repeat markers in App build and the App group N jobs, so the row reads them there with the same verdicts.
const twoGroupRun = ({ event = 'pull_request', attempt = 1, build = [], group = [], aggregator = 'success' } = {}) => ({
  event, attempt, headSha: head, url: 'https://github.com/anzchy/picsee/actions/runs/1140', status: 'completed',
  jobs: [
    { name: 'Native inputs', status: 'completed', conclusion: 'success', steps: [] },
    { name: 'App build', status: 'completed', conclusion: 'success', steps: [
      { name: 'Validate App repeat input', status: 'completed', conclusion: event === 'workflow_dispatch' ? 'success' : 'skipped' },
      { name: 'Build unsigned app', status: 'completed', conclusion: 'success' },
      { name: 'Build App tests', status: 'completed', conclusion: 'success' },
      { name: 'Plan App groups', status: 'completed', conclusion: 'success' }, ...build] },
    ...[1, 2].map(n => ({ name: `App group ${n}`, status: 'completed', conclusion: 'success', steps: [
      { name: 'Record repeat job start', status: 'completed', conclusion: 'skipped' },
      { name: 'Run App tests', status: 'completed', conclusion: 'success' },
      { name: 'Upload App repeat logs', status: 'completed', conclusion: 'skipped' },
      ...(n === 1 ? group : [])] })),
    { name: 'App tests', status: 'completed', conclusion: 'success', steps: [
      { name: 'Require App build', status: 'completed', conclusion: 'success' },
      { name: 'Run App tests', status: 'completed', conclusion: aggregator }] },
  ],
});
const withStep = (steps, name, conclusion) => steps.map(step => step.name === name ? { ...step, conclusion } : step);

test('two-group layout: a first-attempt PR run with the aggregator passing is PASS', t => {
  const result = runCI(t, twoGroupRun());
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `| app-tests | PASS | ${head} | https://github.com/anzchy/picsee/actions/runs/1140 |\n`);
});

test('two-group layout: a build-only dispatch (build steps in App build) still reports app_tests=false NOT RUN', t => {
  const run = twoGroupRun({ event: 'workflow_dispatch', aggregator: 'skipped' });
  const build = run.jobs.find(job => job.name === 'App build');
  build.steps = withStep(withStep(build.steps, 'Build App tests', 'skipped'), 'Plan App groups', 'skipped');
  run.jobs = run.jobs.filter(job => !job.name.startsWith('App group'));
  const result = runCI(t, run);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stdout, `| app-tests | NOT RUN | — | App tests skipped (build-only dispatch, app_tests=false) ${run.url} |\n`);
  // A failed unsigned build in App build cannot claim the build-only reason.
  build.steps = withStep(build.steps, 'Build unsigned app', 'failure');
  assert.equal(runCI(t, run).stdout, `| app-tests | NOT RUN | — | App tests skipped ${run.url} |\n`);
});

for (const [where, name] of [['App group 1', 'Record repeat job start'], ['App group 1', 'Upload App repeat logs'],
  ['App build', 'Validate App repeat input']]) {
  test(`two-group layout: an executed ${name} in ${where} cannot provide full App PASS`, t => {
    const run = twoGroupRun();
    const job = run.jobs.find(job => job.name === where);
    job.steps = withStep(job.steps, name, 'success');
    const result = runCI(t, run);
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.stdout, `| app-tests | NOT VERIFIED | ${head} | App tests diagnostic run does not prove full-suite scope ${run.url} |\n`);
  });
}

test('two-group layout: a failed aggregator is FAIL; a failed App build makes the aggregator fail with its step skipped', t => {
  const failed = twoGroupRun({ aggregator: 'failure' });
  failed.jobs.at(-1).conclusion = 'failure';
  assert.equal(runCI(t, failed).stdout, `| app-tests | FAIL | ${head} | App tests step failure ${failed.url} |\n`);
  const noBuild = twoGroupRun({ aggregator: 'skipped' });
  noBuild.jobs.at(-1).conclusion = 'failure';
  noBuild.jobs.at(-1).steps = withStep(noBuild.jobs.at(-1).steps, 'Require App build', 'failure');
  assert.equal(runCI(t, noBuild).stdout, `| app-tests | FAIL | ${head} | App tests failure (test step skipped) ${noBuild.url} |\n`);
});

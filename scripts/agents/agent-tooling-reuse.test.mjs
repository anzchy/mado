import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseWorkflow } from '../../.agents/skills/ci-linux-preflight/scripts/workflow.mjs';
import * as reuse from './agent-tooling-reuse.mjs';
const { decide, runTitle, selectPrior, verifyJobs, EXPECTED_JOBS } = reuse;

const head = 'a'.repeat(40), base = 'b'.repeat(40), repo = 'anzchy/mado';
const pr = { number: 7, state: 'open', head: { sha: head, ref: 'feature/nested', repo: { full_name: repo } },
  base: { sha: base, ref: 'release/next', repo: { full_name: repo } } };
const workflow = { id: 22, path: '.github/workflows/pr-body.yml', state: 'active' };
const run = (id, run_number, changes = {}) => ({ id, run_number, display_title: runTitle(pr), workflow_id: 22,
  path: '.github/workflows/pr-body.yml', event: 'pull_request', head_sha: head, head_branch: pr.head.ref,
  repository: { full_name: repo }, head_repository: { full_name: repo }, status: 'completed', conclusion: 'success',
  run_attempt: 1, ...changes });
const current = run(100, 800, { status: 'in_progress', conclusion: null });
const prior = run(99, 799);
const other = Array.from({ length: 98 }, (_, i) => run(98 - i, 798 - i, { display_title: 'unrelated' }));
const event = { action: 'edited', changes: { body: { from: 'previous body' } }, pull_request: pr };
const inputs = { event, current: pr, workflow, runs: { total_count: 780, workflow_runs: [current, prior, ...other] },
  runId: 100, runNumber: 800, repo };
const expectFull = (change, reason) => assert.match(selectPrior({ ...inputs, ...change }).reason, reason);
// A runner's event belongs to the suite, not to the synthetic event exercised by a child CLI.
const cliEnv = overrides => ({
  ...Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GITHUB_'))),
  GH_TOKEN: '',
  ...overrides,
});

test('a complete latest page containing current and a matching normal prior accepts global total_count > 100', () => {
  assert.equal(selectPrior(inputs).candidate?.id, 99);
  assert.equal(runTitle(pr), `tooling:7:${head}:${base}:feature/nested:release/next`);
});

test('event and PR identity changes all run the tools', () => {
  for (const changed of [
    { event: { ...event, action: 'opened' } }, { event: { ...event, action: 'reopened' } },
    { event: { ...event, changes: { title: { from: 'old' } } } },
    { event: { ...event, changes: { body: { from: 'old' }, base: {} } } },
    { current: { ...pr, head: { ...pr.head, sha: 'c'.repeat(40) } } },
    { current: { ...pr, base: { ...pr.base, sha: 'c'.repeat(40) } } },
    { current: { ...pr, base: { ...pr.base, ref: 'main' } } },
  ]) expectFull(changed, /not a body-only edit|current PR differs/);
});

test('missing current, incomplete or out-of-order page, and intervening unknown run fail closed', () => {
  expectFull({ runs: { ...inputs.runs, workflow_runs: [prior, ...other] } }, /incomplete/);
  expectFull({ runs: { ...inputs.runs, workflow_runs: [current, ...other, prior] } }, /malformed/);
  expectFull({ runs: { ...inputs.runs, workflow_runs: [current, run(99, 799, { display_title: 'unknown' }),
    run(98, 798), ...other.slice(1)] } }, /intervening/);
  expectFull({ runs: { ...inputs.runs, total_count: 99 } }, /incomplete/);
  expectFull({ runs: { ...inputs.runs, workflow_runs: [run(100, 800, { display_title: 'wrong' }), prior, ...other] } }, /stale/);
});

test('latest prior failure, cancellation, reuse, changed target or workflow all run the tools', () => {
  for (const patch of [
    { conclusion: 'failure' }, { conclusion: 'cancelled' }, { status: 'in_progress', conclusion: null },
    { display_title: 'tooling:7:other' }, { workflow_id: 42 }, { path: 'other.yml' },
    { run_attempt: 2 }, { head_sha: 'c'.repeat(40) },
  ]) expectFull({ runs: { ...inputs.runs, workflow_runs: [current, { ...prior, ...patch }, ...other] } },
    /latest PR run/);
});

const steps = ['Set up job', 'Checkout PR head', 'Set up Node', 'Install portable device test tools',
  'Test portable device tools', 'Test agent tooling', 'Complete job']
  .map(name => ({ name, status: 'completed', conclusion: 'success' }));
const job = { run_id: 99, run_attempt: 1, name: 'Agent tooling tests', status: 'completed', conclusion: 'success', steps };
const successJob = name => ({ run_id: 99, run_attempt: 1, name, status: 'completed', conclusion: 'success',
  steps: (name === 'Agent tooling' ? ['Report Agent tooling outcome'] :
    ['Checkout trusted base', 'Set up Node', 'Check prior tooling evidence'])
    .map(step => ({ name: step, status: 'completed', conclusion: 'success' })) });
const jobs = { total_count: 3, jobs: [successJob('Agent tooling decision'), job, successJob('Agent tooling')] };

test('only an actually completed full test job is reusable', () => {
  assert.deepEqual(verifyJobs(prior, jobs), { run: false, proof: true, reason: 'reused actual test steps from run 99' });
  for (const name of ['Test portable device tools', 'Test agent tooling']) {
    const altered = steps.map(step => step.name === name ? { ...step, conclusion: 'skipped' } : step);
    assert.equal(verifyJobs(prior, { ...jobs, jobs: [jobs.jobs[0], { ...job, steps: altered }, jobs.jobs[2]] }).run, true);
  }
  assert.equal(verifyJobs(prior, { ...jobs, jobs: [jobs.jobs[0], { ...job, steps: steps.filter(step => step.name !== 'Test agent tooling') }, jobs.jobs[2]] }).run, true);
  assert.equal(verifyJobs(prior, { ...jobs, jobs: [jobs.jobs[0], { ...job, conclusion: 'failure' }, jobs.jobs[2]] }).run, true);
  assert.equal(verifyJobs(prior, { total_count: 2, jobs: [job, job] }).run, true);
});

test('reuse requires every job and every declared step', () => {
  const missingJob = { total_count: 2, jobs: [jobs.jobs[1], jobs.jobs[2]] };
  assert.equal(verifyJobs(prior, missingJob).run, true);
  assert.equal(verifyJobs(prior, { ...jobs, total_count: 4 }).run, true);
  const missingDecisionStep = { ...jobs.jobs[0], steps: [] };
  assert.equal(verifyJobs(prior, { ...jobs, jobs: [missingDecisionStep, job, jobs.jobs[2]] }).run, true);
  const missingTestStep = { ...job, steps: steps.filter(step => step.name !== 'Install portable device test tools') };
  assert.equal(verifyJobs(prior, { ...jobs, jobs: [jobs.jobs[0], missingTestStep, jobs.jobs[2]] }).run, true);
  assert.equal(verifyJobs(prior, jobs).run, false);
});

test('pinned reuse inventory matches every workflow job and explicit step', () => {
  const source = readFileSync(new URL('../../.github/workflows/pr-body.yml', import.meta.url), 'utf8');
  const inventory = text => {
    const result = {};
    let jobId, name, jobCount = 0, inJobs = false;
    for (const line of text.split('\n')) {
      if (line === 'jobs:') { inJobs = true; continue; }
      if (!inJobs) continue;
      const id = /^  ([\w-]+):$/.exec(line);
      if (id) { jobId = id[1]; name = undefined; jobCount++; continue; }
      if (!jobId) continue;
      const jobName = /^    name: (.+)$/.exec(line);
      if (jobName) { name = jobName[1]; result[name] = []; continue; }
      const stepName = /^      - name: (.+)$/.exec(line);
      if (stepName && name) result[name].push(stepName[1]);
    }
    return { jobCount, jobs: result };
  };
  const expected = { jobCount: Object.keys(EXPECTED_JOBS).length, jobs: EXPECTED_JOBS };
  assert.deepEqual(inventory(source), expected);
  assert.notDeepEqual(inventory(source + '\n  new-job:\n    name: New task\n    steps:\n      - name: Run new test\n'), expected);
  assert.notDeepEqual(inventory(source + '\n  unnamed-job:\n    steps:\n      - name: Run new test\n'), expected);
});

test('push event always chooses full without API access', async () => {
  const result = await decide({ GITHUB_EVENT_NAME: 'push', GITHUB_EVENT_PATH: '/push' }, {
    readFile: () => JSON.stringify({ ref: 'refs/heads/main' }),
    fetchImpl: () => { throw new Error('push must not query prior runs'); },
  });
  assert.equal(result.run, true);
  assert.equal(result.proof, undefined);
  assert.match(result.reason, /push/);
});

test('workflow push runs the main SHA with a separate concurrency group', () => {
  const source = readFileSync(new URL('../../.github/workflows/pr-body.yml', import.meta.url), 'utf8');
  assert.match(source, /^  push:\n    branches: \[main\]$/m);
  assert.match(source, /run-name: tooling:\$\{\{ github\.event_name == 'push' && format\('push:\{0\}', github\.sha\)/);
  assert.match(source, /group: agent-tooling-\$\{\{ github\.event\.pull_request\.number \}\}-\$\{\{ github\.run_id \}\}/);
  assert.match(source, /cancel-in-progress: false/);
  assert.equal((source.match(/ref: \$\{\{ github\.event_name == 'push' && github\.sha \|\| github\.event\.pull_request\.base\.sha \}\}/g) ?? []).length, 1);
  assert.match(source, /ref: \$\{\{ github\.event\.pull_request\.head\.sha \}\}/);
  assert.equal(parseWorkflow(source).steps.length, 5);
  assert.match(source, /if \[ "\$GITHUB_EVENT_NAME" = push \]; then\n            echo 'agent-tooling-reuse: push runs all tests'/);
  assert.match(source, /Agent tooling is supplemental and does not count toward #1142 required checks/);
});

test('API errors never authorize reuse', async () => {
  const env = { GITHUB_EVENT_PATH: '/synthetic-event', GITHUB_REPOSITORY: repo, GITHUB_RUN_ID: '100',
    GITHUB_RUN_NUMBER: '800', GH_TOKEN: 'fixture' };
  const readFile = () => JSON.stringify(event);
  const result = await decide(env, { readFile, fetchImpl: async () => { throw new Error('offline'); } });
  assert.equal(result.run, true);
  assert.match(result.reason, /API or evidence error/);
});

test('read-only API flow checks current PR, workflow, latest run and all three jobs', async () => {
  const env={GITHUB_EVENT_PATH:'/fixture-event',GITHUB_REPOSITORY:repo,GITHUB_RUN_ID:'100',
    GITHUB_RUN_NUMBER:'800',GH_TOKEN:'fixture'};
  const calls=[];
  const fetchImpl=async url=>{
    calls.push(url);
    const body=url.endsWith('/pulls/7')?pr:url.endsWith('/actions/workflows/pr-body.yml')?workflow:
      url.includes('/runs?')?inputs.runs:url.includes('/runs/99/jobs?')?jobs:null;
    return {ok:body!==null,status:body===null?404:200,json:async()=>body};
  };
  const result=await decide(env,{readFile:()=>JSON.stringify(event),fetchImpl});
  assert.equal(result.run,false,result.reason);
  assert.equal(result.proof,true);
  assert.deepEqual(calls.map(url=>url.slice(url.indexOf('/repos/'))),[
    '/repos/anzchy/mado/pulls/7',
    '/repos/anzchy/mado/actions/workflows/pr-body.yml',
    '/repos/anzchy/mado/actions/workflows/pr-body.yml/runs?event=pull_request&per_page=100&page=1',
    '/repos/anzchy/mado/actions/runs/99/jobs?per_page=100&page=1&filter=latest',
  ]);
  const failed=await decide(env,{readFile:()=>JSON.stringify(event),fetchImpl:async url=>
    url.includes('/runs/99/jobs?')?{ok:false,status:503}:{ok:true,json:async()=>
      url.endsWith('/pulls/7')?pr:url.endsWith('/actions/workflows/pr-body.yml')?workflow:inputs.runs}});
  assert.equal(failed.run,true);
});

test('CLI emits a full-run decision without a token for new PRs', t => {
  const dir=mkdtempSync(join(tmpdir(),'agent-tooling-reuse-cli-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const eventPath=join(dir,'event.json'), output=join(dir,'output');
  writeFileSync(eventPath,JSON.stringify({...event,action:'opened',changes:{}}));
  const result=spawnSync(process.execPath,[fileURLToPath(new URL('./agent-tooling-reuse.mjs',import.meta.url))],
    {encoding:'utf8',env:cliEnv({GITHUB_EVENT_NAME:'pull_request',GITHUB_EVENT_PATH:eventPath,GITHUB_OUTPUT:output})});
  assert.equal(result.status,0,result.stdout+result.stderr);
  assert.match(result.stdout,/run=true \(not a body-only edit\)/);
  assert.equal(readFileSync(output,'utf8'),'run=true\nproof=false\n');
});

test('CLI emits a full-run decision without proof for a main push', t => {
  const dir = mkdtempSync(join(tmpdir(), 'agent-tooling-reuse-push-cli-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const eventPath = join(dir, 'event.json'), output = join(dir, 'output');
  writeFileSync(eventPath, JSON.stringify({ ref: 'refs/heads/main', after: head }));
  const result = spawnSync(process.execPath,
    [fileURLToPath(new URL('./agent-tooling-reuse.mjs', import.meta.url))], {
      encoding: 'utf8',
      env: cliEnv({ GITHUB_EVENT_NAME: 'push', GITHUB_EVENT_PATH: eventPath,
        GITHUB_REF: 'refs/heads/main', GITHUB_SHA: head, GITHUB_OUTPUT: output }),
    });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /run=true \(push always runs all tests\)/);
  assert.equal(readFileSync(output, 'utf8'), 'run=true\nproof=false\n');
});

test('required Agent tooling summary rejects failed or skipped tests without verified reuse', () => {
  const workflowText=readFileSync(new URL('../../.github/workflows/pr-body.yml',import.meta.url),'utf8');
  const summary=workflowText.split('  agent-tooling:\n')[1];
  assert.ok(summary);
  const shell=summary.match(/        run: \|\n((?:          .*\n)+)/)?.[1]
    .split('\n').filter(Boolean).map(line=>line.slice(10)).join('\n');
  assert.ok(shell);
  const run=env=>spawnSync('bash',['-eu','-c',shell],{encoding:'utf8',env:{...process.env,...env}});
  assert.equal(run({DECISION:'success',RUN:'true',PROOF:'false',TESTS:'success'}).status,0);
  assert.equal(run({DECISION:'success',RUN:'false',PROOF:'true',TESTS:'skipped'}).status,0);
  for (const env of [
    {DECISION:'success',RUN:'true',PROOF:'false',TESTS:'failure'},
    {DECISION:'success',RUN:'true',PROOF:'false',TESTS:'skipped'},
    {DECISION:'success',RUN:'false',PROOF:'false',TESTS:'skipped'},
    {DECISION:'success',RUN:'false',PROOF:'true',TESTS:'success'},
    {DECISION:'failure',RUN:'false',PROOF:'true',TESTS:'skipped'},
  ]) assert.equal(run(env).status,1,JSON.stringify(env));
});

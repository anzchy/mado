#!/usr/bin/env node
// Trusted-base, read-only decision for Agent tooling. Every unknown input runs the tests.
import { appendFileSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const WORKFLOW = '.github/workflows/pr-body.yml';
// Keep this inventory in sync with every job and explicit step in pr-body.yml.
// agent-tooling-reuse.test.mjs checks the workflow against it, so new work cannot silently reuse an older run.
export const EXPECTED_JOBS = {
  'Agent tooling decision': ['Checkout trusted base', 'Set up Node', 'Check prior tooling evidence'],
  'Agent tooling tests': ['Checkout PR head', 'Set up Node', 'Install portable device test tools',
    'Test portable device tools', 'Test agent tooling'],
  'Agent tooling': ['Report Agent tooling outcome'],
};
const sha = value => typeof value === 'string' && /^[0-9a-f]{40}$/i.test(value);
const positive = value => Number.isSafeInteger(value) && value > 0;
const full = reason => ({ run: true, reason });

export function runTitle(pr) {
  return `tooling:${pr.number}:${pr.head.sha}:${pr.base.sha}:${pr.head.ref}:${pr.base.ref}`;
}

export function selectPrior({ event, current, workflow, runs, runId, runNumber, repo }) {
  if (event?.action !== 'edited' || !event.changes || Object.keys(event.changes).length !== 1 ||
      typeof event.changes.body?.from !== 'string') return full('not a body-only edit');
  const old = event.pull_request;
  if (!positive(old?.number) || !positive(current?.number) || old.number !== current.number ||
      current.state !== 'open' || !sha(current.head?.sha) || !sha(current.base?.sha) ||
      current.head.sha !== old.head?.sha || current.base.sha !== old.base?.sha ||
      current.head.ref !== old.head?.ref || current.base.ref !== old.base?.ref ||
      current.head.repo?.full_name !== old.head?.repo?.full_name ||
      current.base.repo?.full_name !== old.base?.repo?.full_name ||
      current.base.repo?.full_name !== repo || typeof current.head.ref !== 'string' ||
      typeof current.base.ref !== 'string') return full('current PR differs from event');
  if (!positive(workflow?.id) || workflow.path !== WORKFLOW || workflow.state !== 'active')
    return full('workflow identity unavailable');
  if (!positive(runId) || !positive(runNumber) || !Array.isArray(runs?.workflow_runs) ||
      !Number.isSafeInteger(runs.total_count) || runs.total_count < 1 ||
      runs.workflow_runs.length !== Math.min(runs.total_count, 100)) return full('run list incomplete');
  const ids = new Set(), numbers = new Set();
  let lastNumber = Infinity;
  for (const run of runs.workflow_runs) {
    if (!positive(run?.id) || !positive(run.run_number) || ids.has(run.id) ||
        numbers.has(run.run_number) || run.run_number >= lastNumber)
      return full('run list malformed');
    ids.add(run.id); numbers.add(run.run_number);
    lastNumber = run.run_number;
  }
  const prefix = `tooling:${current.number}:`;
  const index = runs.workflow_runs.findIndex(run => run.id === runId);
  const active = runs.workflow_runs[index];
  if (index < 0 || active.run_number !== runNumber || active.display_title !== runTitle(current) ||
      active.workflow_id !== workflow.id || active.path !== WORKFLOW || active.event !== 'pull_request' ||
      active.head_sha !== current.head.sha || active.head_branch !== current.head.ref ||
      active.repository?.full_name !== repo || active.head_repository?.full_name !== current.head.repo.full_name ||
      runs.workflow_runs.slice(0, index).some(run => run.display_title?.startsWith(prefix)))
    return full('current run absent, stale or overtaken');
  const after = runs.workflow_runs.slice(index + 1);
  const prior = after.find(run => typeof run.display_title === 'string' && run.display_title.startsWith(prefix));
  if (!prior) return full('no prior run for this PR');
  if (after.slice(0, after.indexOf(prior)).some(run => run.head_sha === current.head.sha &&
      run.head_branch === current.head.ref && run.repository?.full_name === repo))
    return full('intervening run identity is unknown');
  if (prior.run_number >= runNumber || prior.display_title !== runTitle(current) ||
      prior.workflow_id !== workflow.id || prior.path !== WORKFLOW ||
      prior.event !== 'pull_request' || prior.head_sha !== current.head.sha ||
      prior.head_branch !== current.head.ref || prior.repository?.full_name !== repo ||
      prior.head_repository?.full_name !== current.head.repo.full_name ||
      prior.status !== 'completed' || prior.conclusion !== 'success' || prior.run_attempt !== 1)
    return full('latest PR run is not a matching normal success');
  return { run: false, candidate: prior, reason: 'matching prior run; checking its actual steps' };
}

export function verifyJobs(candidate, jobs) {
  const names = Object.keys(EXPECTED_JOBS);
  if (!candidate || !Number.isSafeInteger(jobs?.total_count) || jobs.total_count !== names.length ||
      !Array.isArray(jobs.jobs) || jobs.jobs.length !== names.length) return full('job list incomplete');
  const byName = new Map(jobs.jobs.map(job => [job.name, job]));
  if (byName.size !== names.length || !names.every(name => byName.has(name)))
    return full('prior job identities changed');
  if (!jobs.jobs.every(job => job.run_id === candidate.id && job.run_attempt === 1 &&
      job.status === 'completed' && job.conclusion === 'success'))
    return full('prior jobs did not complete normally');
  for (const [name, expected] of Object.entries(EXPECTED_JOBS)) {
    const steps = byName.get(name).steps;
    if (!Array.isArray(steps)) return full('prior step list incomplete');
    const actual = steps.map(step => step.name);
    if (new Set(actual).size !== actual.length || !expected.every(step => actual.includes(step)) ||
        !steps.every(step => step.status === 'completed' && step.conclusion === 'success'))
      return full('prior steps were missing, skipped or failed');
  }
  return { run: false, proof: true, reason: `reused actual test steps from run ${candidate.id}` };
}

async function getJSON(url, token, fetchImpl) {
  const response = await fetchImpl(url, { headers: { accept: 'application/vnd.github+json',
    authorization: `Bearer ${token}`, 'x-github-api-version': '2022-11-28' } });
  if (!response.ok) throw new Error(`API status ${response.status}`);
  return response.json();
}

export async function decide(env = process.env, { fetchImpl = fetch, readFile = readFileSync } = {}) {
  try {
    if (env.GITHUB_EVENT_NAME === 'push') return full('push always runs all tests');
    const event = JSON.parse(readFile(env.GITHUB_EVENT_PATH, 'utf8'));
    if (event.action !== 'edited' || Object.keys(event.changes ?? {}).length !== 1 ||
        typeof event.changes?.body?.from !== 'string') return full('not a body-only edit');
    if (!env.GH_TOKEN || !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(env.GITHUB_REPOSITORY ?? ''))
      return full('API identity unavailable');
    const api = (env.GITHUB_API_URL || 'https://api.github.com').replace(/\/$/, '');
    const base = `${api}/repos/${env.GITHUB_REPOSITORY}`;
    const pr = await getJSON(`${base}/pulls/${event.pull_request?.number}`, env.GH_TOKEN, fetchImpl);
    const workflow = await getJSON(`${base}/actions/workflows/pr-body.yml`, env.GH_TOKEN, fetchImpl);
    const runs = await getJSON(`${base}/actions/workflows/pr-body.yml/runs?event=pull_request&per_page=100&page=1`, env.GH_TOKEN, fetchImpl);
    const selected = selectPrior({ event, current: pr, workflow, runs,
      runId: Number(env.GITHUB_RUN_ID), runNumber: Number(env.GITHUB_RUN_NUMBER), repo: env.GITHUB_REPOSITORY });
    if (selected.run) return selected;
    const jobs = await getJSON(`${base}/actions/runs/${selected.candidate.id}/jobs?per_page=100&page=1&filter=latest`,
      env.GH_TOKEN, fetchImpl);
    return verifyJobs(selected.candidate, jobs);
  } catch (error) {
    return full(`API or evidence error: ${error.message}`);
  }
}

export async function main(env = process.env, options = {}) {
  const result = await decide(env, options);
  console.log(`agent-tooling-reuse: run=${result.run} (${result.reason})`);
  if (env.GITHUB_OUTPUT) appendFileSync(env.GITHUB_OUTPUT,
    `run=${result.run}\nproof=${result.proof === true}\n`);
  return result;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) await main();

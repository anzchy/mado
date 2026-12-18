#!/usr/bin/env node
// #1140: App tests in isolated groups. One build-for-testing per run; this file turns the built bundle's own enumerated
// test IDs into a deterministic group plan with the checked-in whole-file rule (scripts/ci/app-groups.json).
//
//   app-groups.mjs plan --out <plan.json> --sha <40-hex> --mode two-group|single [--bundle <MadoAppTests.xctest>]
//                       [--root <checkout>] [--inventory <rows.json>]   (--inventory replays a recorded discovery)
//   app-groups.mjs outputs --plan <plan.json>          (prints groups=, mode=, plan_sha256= for $GITHUB_OUTPUT)
//   app-groups.mjs check --plan <plan.json> --sha <40-hex> --group <n>
//   app-groups.mjs filter --plan <plan.json> --group <n>   (prints the group's exact-ID filter for app-lane.mjs)
//
// Membership never comes from result logs: only from the enumerated inventory, the static hosted list
// (scripts/tdd/hosted-app-lane.mjs, the same list the hosted lane verifies) and the rule. A test whose source file the
// rule does not list joins the group of the listed files with the same Issue<n> prefix, else the rule's defaultGroup;
// it is reported in `defaulted`, never dropped. Every hosted test runs in the rule's hostedGroup.
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync, writeFileSync, mkdirSync, statSync, realpathSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const RULE_PATH = fileURLToPath(new URL('./app-groups.json', import.meta.url));
export const QUARANTINE_PATH = fileURLToPath(new URL('../tdd/app-quarantine.json', import.meta.url));
export const PLAN_KIND = 'mado-app-groups-plan';
export const MODES = Object.freeze(['two-group', 'single']);
const SHA = /^[0-9a-f]{40}$/;
const SWIFT_ID = /^[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)+(?:\/[A-Za-z_]\w*)*\((?:[A-Za-z_]\w*:)*\)$/;
const XCT_ID = /^[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*\/[A-Za-z_]\w*$/;
const HOSTED_PREFIX = 'MadoHostedFocusTests.';
const sha256 = text => createHash('sha256').update(text).digest('hex');
const fail = message => { throw new Error(`app-groups: ${message}`); };

/** The label a run log prints for an ID (app-lane's own label rule): Swift `func(a:)`, XCTest `Class/method`. */
export function labelOf(id) {
  if (id.startsWith(HOSTED_PREFIX)) return id.slice(HOSTED_PREFIX.length);
  if (SWIFT_ID.test(id)) return id.includes('/') ? id.slice(id.lastIndexOf('/') + 1) : id.slice(id.indexOf('.') + 1);
  if (XCT_ID.test(id)) return id.slice(id.lastIndexOf('.') + 1);
  return fail(`unsupported test ID ${JSON.stringify(id)}`);
}

/** Function or method name and the innermost enclosing type (null for a free Swift Testing function). */
function declarationOf(id) {
  if (SWIFT_ID.test(id)) {
    const parts = id.slice(id.indexOf('.') + 1).split('/');
    const last = parts.at(-1);
    return { name: last.slice(0, last.indexOf('(')), type: parts.length > 1 ? parts.at(-2) : null };
  }
  if (XCT_ID.test(id)) {
    const [type, name] = id.split('/');
    return { name, type: type.slice(type.lastIndexOf('.') + 1) };
  }
  return fail(`unsupported test ID ${JSON.stringify(id)}`);
}

export function validateRule(rule) {
  if (!rule || typeof rule !== 'object' || Array.isArray(rule) || rule.version !== 1) fail('rule needs version 1');
  const { groups, hostedGroup, defaultGroup, files } = rule;
  if (!Number.isSafeInteger(groups) || groups < 2) fail('rule groups must be an integer of at least 2');
  const inRange = value => Number.isSafeInteger(value) && value >= 1 && value <= groups;
  if (!inRange(hostedGroup) || !inRange(defaultGroup)) fail('rule hostedGroup and defaultGroup must name a group');
  if (!files || typeof files !== 'object' || Array.isArray(files) || !Object.keys(files).length) fail('rule files must be a non-empty map');
  for (const [file, group] of Object.entries(files)) {
    if (!/^AppTests\/(?:[^/\0]+\/)*[^/\0]+\.swift$/.test(file) || file.split('/').some(part => part === '..' || part === '.'))
      fail(`rule file ${JSON.stringify(file)} is not an AppTests Swift path`);
    if (!inRange(group)) fail(`rule file ${file} names group ${JSON.stringify(group)}`);
  }
  for (let group = 1; group <= groups; group++)
    if (!Object.values(files).includes(group) && group !== hostedGroup) fail(`rule leaves group ${group} without files`);
  return rule;
}

export const loadRule = (file = RULE_PATH) => validateRule(JSON.parse(readFileSync(file, 'utf8')));

/** Every Swift file under <root>/AppTests, keyed by its repository-relative path. */
export function readSources(root) {
  const out = {};
  const walk = dir => {
    for (const entry of readdirSync(path.join(root, dir)).sort()) {
      const rel = `${dir}/${entry}`;
      const stat = statSync(path.join(root, rel));
      if (stat.isDirectory()) walk(rel);
      else if (entry.endsWith('.swift')) out[rel] = readFileSync(path.join(root, rel), 'utf8');
    }
  };
  walk('AppTests');
  return out;
}

const escapeRegExp = text => text.replace(/[.*+?^${}()|[\]\\/]/g, '\\$&');

/** The one source file that declares the test, or null with the reason. */
export function sourceFileFor(id, sources) {
  const { name, type } = declarationOf(id);
  const declares = new RegExp(`\\bfunc\\s+${escapeRegExp(name)}\\s*[(<]`);
  let hits = Object.keys(sources).filter(file => declares.test(sources[file])).sort();
  if (hits.length > 1 && type) {
    const owner = new RegExp(`\\b(?:struct|class|enum|actor|extension)\\s+${escapeRegExp(type)}\\b`);
    hits = hits.filter(file => owner.test(sources[file]));
  }
  if (hits.length === 1) return { file: hits[0], reason: null };
  return { file: null, reason: hits.length ? `declared in ${hits.length} files` : 'declaration not found' };
}

const issueOf = file => /^Issue(\d+)(?!\d)/.exec(path.posix.basename(file))?.[1] ?? null;

/** Group for one regular test file: listed file, else Issue<n> affinity, else the default group. */
export function groupForFile(file, rule) {
  if (file && Object.hasOwn(rule.files, file)) return { group: rule.files[file], via: 'file' };
  const issue = file ? issueOf(file) : null;
  if (issue) {
    const groups = new Set(Object.entries(rule.files).filter(([listed]) => issueOf(listed) === issue).map(([, group]) => group));
    if (groups.size === 1) return { group: [...groups][0], via: `issue ${issue}` };
  }
  return { group: rule.defaultGroup, via: 'default' };
}

/**
 * Pure planner. `inventory` holds the enumerated regular IDs (discovery order), `hosted` the hosted IDs, `quarantined`
 * the IDs app-lane excludes (they stay in the membership; the lane prints their skip).
 */
export function buildPlan({ sha, mode = 'two-group', inventory, hosted, rule, sources, quarantined = [] }) {
  if (!SHA.test(String(sha ?? ''))) fail('plan needs a 40-hex --sha');
  if (!MODES.includes(mode)) fail(`mode must be one of ${MODES.join(', ')}`);
  validateRule(rule);
  if (!Array.isArray(inventory) || !inventory.length) fail('the built bundle enumerated no regular tests');
  if (!Array.isArray(hosted) || !hosted.length || hosted.some(id => !id.startsWith(HOSTED_PREFIX))) fail('hosted IDs missing or malformed');
  const all = [...inventory, ...hosted];
  if (new Set(all).size !== all.length) fail('duplicate test ID in the inventory');
  const labels = all.map(labelOf);
  if (new Set(labels).size !== labels.length) fail('two test IDs share one log label');
  if (inventory.some(id => id.startsWith(HOSTED_PREFIX))) fail('a hosted ID appeared in the regular inventory');
  const unknownQuarantine = quarantined.filter(id => !inventory.includes(id));
  if (unknownQuarantine.length) fail(`quarantined IDs missing from the inventory: ${unknownQuarantine.join(', ')}`);
  const count = mode === 'single' ? 1 : rule.groups;
  const groups = Array.from({ length: count }, (_, index) => ({ group: index + 1, regular: [], hosted: [] }));
  const assignments = [], defaulted = [];
  for (const id of inventory) {
    const { file, reason } = sourceFileFor(id, sources);
    const { group, via } = groupForFile(file, rule);
    const target = mode === 'single' ? 1 : group;
    groups[target - 1].regular.push(id);
    assignments.push({ id, file, group: target, via });
    if (via === 'default') defaulted.push({ id, file, reason: reason ?? 'file not listed in the rule' });
  }
  for (const id of hosted) {
    const target = mode === 'single' ? 1 : rule.hostedGroup;
    groups[target - 1].hosted.push(id);
    assignments.push({ id, file: null, group: target, via: 'hosted' });
  }
  for (const entry of groups) if (!entry.regular.length && !entry.hosted.length) fail(`group ${entry.group} would be empty`);
  return { version: 1, kind: PLAN_KIND, sha, mode, ruleSha256: sha256(JSON.stringify(rule)),
    rule: { groups: rule.groups, hostedGroup: rule.hostedGroup, defaultGroup: rule.defaultGroup },
    inventory: [...inventory], hosted: [...hosted], quarantined: [...quarantined], groups, assignments, defaulted };
}

/** Structural check: the groups partition inventory ∪ hosted exactly once, hosted all in one group. */
export function validatePlan(plan, { sha } = {}) {
  if (!plan || plan.version !== 1 || plan.kind !== PLAN_KIND) fail('not a version 1 App groups plan');
  if (!SHA.test(String(plan.sha ?? ''))) fail('plan sha is not 40-hex');
  if (sha !== undefined && plan.sha !== sha) fail(`plan is for ${plan.sha}, not ${sha}`);
  if (!MODES.includes(plan.mode)) fail('plan mode invalid');
  if (!Array.isArray(plan.inventory) || !plan.inventory.length || !Array.isArray(plan.hosted) || !plan.hosted.length) fail('plan inventory missing');
  if (!Array.isArray(plan.quarantined) || plan.quarantined.some(id => !plan.inventory.includes(id))) fail('plan quarantine invalid');
  const expectedCount = plan.mode === 'single' ? 1 : plan.rule?.groups;
  if (!Array.isArray(plan.groups) || plan.groups.length !== expectedCount ||
      plan.groups.some((entry, index) => entry?.group !== index + 1 || !Array.isArray(entry.regular) || !Array.isArray(entry.hosted) ||
        !(entry.regular.length + entry.hosted.length))) fail('plan groups malformed');
  const regular = plan.groups.flatMap(entry => entry.regular), hosted = plan.groups.flatMap(entry => entry.hosted);
  const same = (a, b) => a.length === b.length && new Set(a).size === a.length && a.every(id => b.includes(id));
  if (!same(regular, plan.inventory) || new Set(plan.inventory).size !== plan.inventory.length) fail('plan groups do not partition the inventory exactly');
  if (!same(hosted, plan.hosted)) fail('plan groups do not hold every hosted test exactly once');
  if (plan.groups.filter(entry => entry.hosted.length).length !== 1) fail('hosted tests must all run in one group');
  if (plan.mode === 'two-group' && !plan.groups[plan.rule.hostedGroup - 1]?.hosted.length) fail('hosted tests are not in the rule hostedGroup');
  for (const id of [...regular, ...hosted]) labelOf(id);
  return plan;
}

export function groupOf(plan, group) {
  const entry = plan.groups.find(item => String(item.group) === String(group));
  if (!entry) fail(`plan has no group ${group}`);
  return entry;
}

/** Exact, anchored alternation of the group's IDs; app-lane.mjs selects with RegExp.test on each full ID. */
export const exactFilter = ids => `^(?:${ids.map(escapeRegExp).join('|')})$`;
export const groupFilter = (plan, group) => {
  const entry = groupOf(plan, group);
  return exactFilter([...entry.regular, ...entry.hosted]);
};

function option(args, name, required = true) {
  const index = args.indexOf(name);
  if (index < 0 || index + 1 >= args.length) { if (required) fail(`missing ${name}`); return undefined; }
  return args[index + 1];
}

export async function main(argv = process.argv.slice(2), { stdout = text => process.stdout.write(text), env = process.env } = {}) {
  const [command, ...args] = argv;
  if (command === 'plan') {
    const root = path.resolve(option(args, '--root', false) ?? '.');
    const recorded = option(args, '--inventory', false);
    let rows;
    if (recorded) {
      // A recorded discovery: the bare row list, or `{ source, rows }` as in fixtures/app-groups/.
      const parsed = JSON.parse(readFileSync(recorded, 'utf8'));
      rows = Array.isArray(parsed) ? parsed : parsed?.rows;
      if (!Array.isArray(rows)) fail(`${recorded} holds no inventory rows`);
    }
    else {
      const { discoverInventory } = await import('../tdd/app-lane.mjs');
      const bundle = option(args, '--bundle', false) ?? path.join(root, '.build/dd-ci/Build/Products/Debug/MadoAppTests.xctest');
      const { spawnSync } = await import('node:child_process');
      rows = discoverInventory(spawnSync, env, bundle);
    }
    const { hostedTestIDs } = await import('../tdd/hosted-app-lane.mjs');
    const plan = buildPlan({ sha: option(args, '--sha'), mode: option(args, '--mode'), rule: loadRule(option(args, '--rule', false) ?? RULE_PATH),
      inventory: rows.map(row => (typeof row === 'string' ? row : row?.id)), hosted: hostedTestIDs, sources: readSources(root),
      quarantined: JSON.parse(readFileSync(QUARANTINE_PATH, 'utf8')).map(entry => entry.id) });
    const out = option(args, '--out');
    mkdirSync(path.dirname(out), { recursive: true });
    writeFileSync(out, JSON.stringify(plan, null, 1) + '\n');
    stdout(`app-groups: ${plan.mode} plan at ${plan.sha}: ${plan.inventory.length} regular + ${plan.hosted.length} hosted\n`);
    for (const entry of plan.groups) stdout(`app-groups: group ${entry.group}: ${entry.regular.length} regular, ${entry.hosted.length} hosted\n`);
    for (const row of plan.defaulted) stdout(`app-groups: default group for ${row.id} (${row.file ?? 'no file'}: ${row.reason})\n`);
    return 0;
  }
  const planFile = option(args, '--plan');
  const text = readFileSync(planFile, 'utf8');
  const plan = validatePlan(JSON.parse(text), { sha: option(args, '--sha', false) });
  if (command === 'outputs') {
    stdout(`groups=${JSON.stringify(plan.groups.map(entry => entry.group))}\nmode=${plan.mode}\nplan_sha256=${sha256(text)}\n`);
    return 0;
  }
  if (command === 'check') { groupOf(plan, option(args, '--group')); stdout(`app-groups: plan ok for group ${option(args, '--group')}\n`); return 0; }
  if (command === 'filter') {
    if (plan.mode !== 'two-group') fail('a single-group plan runs the unfiltered lane');
    stdout(groupFilter(plan, option(args, '--group')));
    return 0;
  }
  return fail('usage: app-groups.mjs plan|outputs|check|filter …');
}

// Real paths on both sides: run through a symlinked checkout, the CLI must still run rather than exit 0 silently.
const invokedDirectly = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (process.argv[1] && invokedDirectly()) {
  main().then(code => { process.exitCode = code; }, error => { process.stderr.write(`${error.message}\n`); process.exitCode = 1; });
}
